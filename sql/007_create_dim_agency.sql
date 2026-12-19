
create table if not exists mart. dim_agency (
agency text primary key,
agency_name text not null 
);

with current_state as (select distinct on (unique_key)unique_key, updated_at, trim(agency) as agency, trim(agency_name) as agency_name
from staging.staging_311_requests
order by unique_key, updated_at desc
),
resolved as (select distinct on(agency) agency, agency_name, count(*) from current_state
group by agency, agency_name
order by agency, count (*) desc)


insert into mart.dim_agency(agency, agency_name)
	select agency, agency_name
	from resolved
	on conflict (agency) do update set agency_name=excluded.agency_name;


insert into mart.dim_agency (agency, agency_name)
values
  ('__MISSING__', 'Missing / Not Provided'),
  ('__UNKNOWN__', 'Unknown / Unresolved Agency')
on conflict (agency) do nothing;



