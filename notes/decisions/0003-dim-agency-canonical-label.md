# ADR-0003: dim_agency canonical label — majority-vote per agency code

## Status
Accepted

## Context
Data exploration found that `agency` codes do not map 1:1 to `agency_name`
labels in the raw source: 21 distinct `agency` codes but 22 distinct
`(agency, agency_name)` pairs. The mismatch was traced to a single
exception — `DHS` appears with two different `agency_name` values:
"Department of Homeless Services" (298,353 rows) and "Operations Unit -
Department of Homeless Services" (28 rows). All other 20 codes map
cleanly to exactly one label (see `notes/data_exploration.md`).

A dimension table's core promise is "one code = one row = one
consistent label." Without a rule for resolving this kind of
inconsistency, `dim_agency` would either duplicate DHS into two rows
(breaking that promise) or require someone to manually notice and fix
every future case like it.

## Decision
`dim_agency` will be keyed by the `agency` code, with exactly one row per
code. Where a code has more than one observed `agency_name` label, the
label used by the largest number of source rows for that code becomes
the dimension's canonical `agency_name` — the less common label(s) are
dropped from the dimension but the underlying fact rows are not lost;
they are simply linked to the winning label's dimension row.

For `DHS`, "Department of Homeless Services" wins (298,353 vs. 28 rows)
and becomes the sole canonical name.

## Consequences
- `dim_agency` stays a clean, one-row-per-code lookup table, which is
  what makes grouping/reporting by agency reliable (e.g. "all DHS
  requests" reliably means one thing).
- The rule is automatic and requires no manual maintenance: if a future
  data refresh introduces a new code with multiple labels, the same
  majority-vote logic resolves it without anyone having to notice and
  hand-fix it.
- Trade-off: the pipeline trusts frequency as the deciding signal, not
  which label "looks more official." In this case that happens to agree
  with intuition (the plain agency name beats an internal sub-unit
  label), but that won't always be guaranteed for future exceptions.
- No source data is discarded — every fact row (including the 28
  "Operations Unit" rows) is still loaded and still linked to `dim_agency`,
  just under the canonical label rather than its own original wording.
- This decision is specific to `agency`/`agency_name`, but the same
  majority-vote pattern is a reasonable default for other dimensions that
  turn out to have similar code-to-label inconsistencies, should any be
  found later.

## Update (2026-12-19): concrete mechanics, as built

The abstract majority-vote design above was made concrete in Step 5 and
captured as `sql/007_create_dim_agency.sql`:

- **Scope discrepancy from the original exploration**: the original
  counts above (21 codes, DHS at 298,353 vs. 28 rows) came from a
  broader data exploration pass. In the actual `staging` table, scoped
  to `created_date >= 2025-10-01` per this project's established floor,
  only 16 distinct `agency` codes exist, and DHS's minority label
  ("Operations Unit - Department of Homeless Services") does not appear
  at all — every code currently maps 1:1 to a single label. The
  majority-vote logic is therefore a no-op on today's data, but it
  remains the correct, necessary design for any future code that does
  show label ambiguity.
- **Table structure**: `agency` (PK, natural key — the code itself, no
  surrogate key) and `agency_name` (`NOT NULL`), both `text`, matching
  `staging`'s own column types.
- **Resolution query**: three layers, chained as CTEs — (1) collapse
  `staging` to one row per complaint via
  `DISTINCT ON (unique_key) ORDER BY unique_key, updated_at DESC`,
  wrapping `agency`/`agency_name` in `trim()` here (before any
  grouping, not after — trimming after grouping would let a whitespace
  variant split a label's vote count across two groups instead of
  merging them); (2) `GROUP BY agency, agency_name` with `COUNT(*)` to
  get a real per-complaint vote count for each code/label combination;
  (3) `DISTINCT ON (agency) ORDER BY agency, count(*) DESC` to keep only
  the highest-count label per code.
- **Placeholder rows**: two, not one (unlike `dim_date`'s single `-1`) —
  `__MISSING__` for a literal `NULL` source `agency`, and `__UNKNOWN__`
  for a non-null code that doesn't yet exist in `dim_agency` (the
  `dim_agency` equivalent of `dim_date`'s range-ceiling staleness risk:
  a new agency code could appear in staging after `dim_agency` was last
  built, before it's rebuilt). Both keys are uppercase, double-underscore
  wrapped, to match the real codes' casing convention while making
  collision with a real code structurally impossible.
- **Conflict handling**: the population insert uses
  `ON CONFLICT (agency) DO UPDATE SET agency_name =
  excluded.agency_name` — Type 1 SCD behavior, so a code's canonical
  label is recomputed and overwritten on every rerun rather than frozen
  at first insert. The two placeholder rows use `DO NOTHING` instead,
  since those labels are fixed by design and should never change.

> [!IMPORTANT]
> **Why `DO UPDATE` instead of `DO NOTHING` for the real codes.**
> `agency_name` essentially never changes in the real world — NYC
> departments don't rename themselves between pipeline runs. So if the
> majority vote for a code ever *does* flip from one run to the next,
> it's far more likely to be data-volume noise (a close vote tipping
> back and forth as more incremental data lands) than a genuine rename.
> `DO UPDATE` always reflects the current majority, which is the
> standard, expected Type 1 behavior — but it also means a BI dashboard
> grouped or filtered by `agency_name` instead of `agency` could see an
> unannounced label change with no warning. This risk is currently
> unexercised (today's 16 codes have never shown any ambiguity), but
> it's a conscious trade-off, not an oversight, and worth revisiting
> here if a flip is ever actually observed in production.

> [!NOTE]
> **Data-quality checks run before building `dim_agency`** (all passed).
>
> - **Nulls**: `agency IS NULL` on `staging.staging_311_requests` → 0 rows.
> - **Blanks**: post-trim empty-string check (`TRIM(agency) = ''` /
>   `TRIM(agency_name) = ''`) → 0 rows.
> - **Code-to-name alignment**: `COUNT(DISTINCT agency)` vs.
>   `COUNT(DISTINCT agency_name)` → 16 / 16, confirming a clean 1:1
>   mapping between codes and labels in the current scoped staging data;
>   `DHS` specifically re-checked against both the deduplicated
>   current-state view and raw staging, since it was the ambiguous case
>   in the original (larger) dataset the ADR was first written against —
>   only one label exists for it in the current data.
> - **Whitespace**: `COUNT(DISTINCT agency)` vs.
>   `COUNT(DISTINCT TRIM(agency))` → 16 / 16; the same comparison on
>   `agency_name` → 16 / 16. No leading/trailing whitespace variants
>   hiding behind what looks like the same value.
> - **Case consistency**: `COUNT(DISTINCT agency)` vs.
>   `COUNT(DISTINCT UPPER(agency))` → 16 / 16. No mixed-case duplicates
>   of the same code.
> - **Dedup logic itself, verified**: the `current_state` CTE's
>   `DISTINCT ON (unique_key) ORDER BY unique_key, updated_at DESC`
>   collapsed 5,123,301 raw (append-only) staging rows down to
>   4,277,690 — one row per distinct complaint, confirming the
>   majority-vote counts in the next layer are computed per complaint,
>   not per historical update record.
> - **Post-build sanity check**: `COUNT(*) = COUNT(DISTINCT agency) = 18`
>   on `mart.dim_agency` (16 real codes + 2 placeholders), confirming no
>   duplicates slipped through despite the primary key constraint.

- **Lookup mechanism (for the eventual fact table build)**: unlike
  `dim_date`'s single `COALESCE(dim_date.date_key, -1)`, `dim_agency`
  needs a `CASE` expression, since it must distinguish *why* the join
  failed, not just that it failed:
  `CASE WHEN s.agency IS NULL THEN '__MISSING__' WHEN da.agency IS NULL
  THEN '__UNKNOWN__' ELSE da.agency END`.
