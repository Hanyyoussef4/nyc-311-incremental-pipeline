# ADR-0006: dim_date — single role-playing dimension, bounded range with an invalid-date placeholder

## Status
Accepted

## Context
The dataset carries several distinct date/timestamp fields that matter for
different reasons: `created_date` (when a request was filed, set once),
`closed_date` (when it reached Closed status, populated only once closed),
and `resolution_action_updated_date` (a more general "last resolution
activity" timestamp that can change even before a request is closed).
The `:updated_at` system field is different in kind from these three — it
is pipeline metadata (the incremental watermark from ADR-0002), not a
business-meaningful date for reporting, and is intentionally excluded from
this dimension.

Separately, initial data profiling (see the original project plan) found
implausible dates in the raw data — a max `closed_date` of 2033 and a max
`resolution_action_updated_date` in December 2026 — flagged at the time as
"good cleaning material" but not yet acted on.

This fact table's grain is one row per `unique_key`, holding only the
current state (ADR-0001) — this ADR is not about reconstructing status
history; it is about how to let people query the three business date
fields that already exist on that current-state row.

## Decision
Build a single `dim_date` table, one row per calendar day, covering a
deliberately bounded, plausible range (e.g. roughly a decade back through
a couple of years into the future) rather than every date value that
happens to appear in the raw data. The fact table will reference this one
table three times, through three separate foreign key columns —
`created_date_key`, `closed_date_key`, and
`resolution_action_updated_date_key` — a "role-playing dimension," the
standard technique for using one calendar table in more than one role.

Any fact row carrying a date outside `dim_date`'s bounded range (such as
the 2033 `closed_date`) will not match a real calendar day. Instead it
will link to an explicit "Invalid / Out-of-range Date" placeholder row in
`dim_date`, using the same technique as the borough placeholders in
ADR-0005, rather than a null foreign key or a silently-accepted bad date.

## Consequences
- One shared calendar table serves all three business date fields — "how
  many requests were filed in March" and "how many were closed in March"
  both become simple joins through different foreign key columns on the
  same underlying `dim_date` rows, with no duplicated calendar data.
- Known bad dates (like the 2033 `closed_date`) become a visible, countable
  data quality signal — they land on the placeholder row instead of
  silently polluting a real calendar month, and instead of crashing the
  pipeline over one bad field on one row. This feeds directly into the
  step 6 data quality checks planned later.
- `:updated_at` is deliberately not modeled through `dim_date` — it remains
  purely pipeline control metadata (ADR-0002's watermark), not a
  reporting dimension.
- The exact bounded date range, and the concrete mechanics of building and
  joining `dim_date`, are deferred to step 5 (star schema implementation),
  where they will be walked through hands-on with real `CREATE TABLE`
  statements and sample data rather than reasoned about in the abstract.
## Update (2026-12-06): concrete mechanics, as built

The abstract design above was made concrete in Step 5 and captured as
`sql/006_create_dim_date.sql`:

- **Range**: computed relative to `current_date` at build time — 10 years
  back through 5 years forward — rather than a fixed, hardcoded range of
  calendar years. A hardcoded ceiling would eventually misclassify
  genuinely valid future dates as invalid once real time passed it (the
  same failure shape as the `SCOPE_CREATED_DATE_END` mistake caught
  during the incremental loader's build). The known trade-off: this
  table is not self-extending — it needs periodic manual re-extension as
  time moves forward. Automating that (an idempotent, re-runnable
  population script plus a scheduled Airflow task) is deferred to step 7.
- **Columns**: `date_key` (PK), `full_date`, `year`, `quarter`, `month`,
  `month_name`, `day`, `week_day`, `is_weekend`. A `day_name` column
  (duplicating `week_day`'s information) was built, then dropped as
  redundant.
- **Placeholder row**: `date_key = -1`, with every other column
  (`full_date` included) left `NULL`. `-1` was chosen deliberately over a
  date-shaped sentinel (e.g. `19000101`) because it can never be mistaken
  for a real date at a glance — the same philosophy as ADR-0005's
  placeholder rows. A named constraint,
  `placeholder_date_consistency CHECK ((date_key = -1) = (full_date IS NULL))`,
  enforces that only this row may have a null date.
- **Lookup mechanism**: building the fact table will `LEFT JOIN` each
  staging business date (`created_date`, `closed_date`,
  `resolution_action_updated_date`) to `dim_date.full_date`, then
  `COALESCE(dim_date.date_key, -1)` for the foreign key. No separate
  "is this date valid" check is needed — the absence of a join match
  *is* the detection.
- **No redundant raw-date column on the fact table**: for a normal row,
  the FK join back to `dim_date.full_date` already reconstructs the
  exact original value. For a placeholder row, the original raw value
  isn't lost either — it's permanently recoverable from `staging`
  (append-only, per ADR-0007) via `unique_key`.
- **Verified**: 5,479 real calendar dates generated via `generate_series`,
  plus the 1 placeholder row — 5,480 total rows confirmed via
  `SELECT COUNT(*)`.
