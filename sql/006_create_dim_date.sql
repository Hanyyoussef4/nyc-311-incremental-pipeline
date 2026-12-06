create table if not exists mart.dim_date(
date_key integer primary key,
full_date date unique,
year integer,
quarter integer, 
month integer,
month_name text, 
day integer,
week_day text, --changing the name from day_of_week to week_day. 
is_weekend boolean

--check rule to check any date_key with -1 is blank on full_date field, works as safety net
constraint placeholder_date_consistency check ((date_key = -1) = (full_date is null))
);


--load dates into dim_date table
insert into mart.dim_date ( 
	date_key, full_date, year,quarter, month, month_name, day, week_day, is_weekend
	)
select 
	to_char(full_date,'yyyymmdd')::integer as date_key,
	full_date,
	extract (year from full_date):: integer as year,
	extract (quarter from full_date):: integer as quarter,
	extract (month from full_date):: integer as month,
	to_char (full_date, 'FMMonth') as month_name,
	extract (day from full_date):: integer as day,
	to_char (full_date, 'FMDay')as week_day,
 	extract (isodow from full_date) in (6,7) as is_weekend
 --from generate series (dynamic)
 from (															
	select generate_series(
		(current_date - interval '10 years')::date,
		(current_date + interval '5 years')::date,
		interval '1 day')::date as full_date
	) as dates
	on conflict (date_key) do nothing;

--insert the placeholder date_key=-1 
insert into mart.dim_date (
    date_key, full_date, year, quarter, month, month_name, day, week_day, is_weekend
)
values (-1, null, null, null, null, null, null, null, null)
on conflict (date_key) do nothing;