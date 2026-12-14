-- A-Grade Targeting (mailer heat map): database setup. Added 2026-12-14.
-- Run once in Supabase: SQL Editor -> New query -> paste all of this -> Run. Safe to run again.
-- Needs is_owner() from supabase-setup.sql.

-- Every owner-occupied (homestead) single-family home in Brevard, from the Florida DOR 2026 roll.
create table if not exists houses (
  parcel_id text primary key,
  addr text, city text, zip text, owner text,
  own_addr text, own_city text, own_state text, own_zip text,
  lat double precision, lon double precision,
  yr_built int, sqft int, value int, sale_ym text, subdiv text,
  f_zip real, f_pin real, near text,          -- flood parts: FEMA registrations in the ZIP, distance to a reported flood spot
  flood real, s_size real, s_value real,       -- 0 to 1 scores; the page applies the weights
  gutters text,                                -- later: 'none', 'has', 'unknown' (from the gutter check)
  updated_at timestamptz default now()
);
alter table houses enable row level security;
drop policy if exists owners_all on houses;
create policy owners_all on houses for all to authenticated using (is_owner()) with check (is_owner());

-- One mailing.
create table if not exists drops (
  id uuid primary key default gen_random_uuid(), created_at timestamptz default now(), archived boolean default false,
  name text, keyword text, mailed_on date, cost_per_card numeric(8,3) default 0.85,
  weights jsonb, n int, status text default 'draft',          -- draft, mailed
  leads_manual int, jobs_manual int, revenue_manual numeric(12,2), notes text
);
alter table drops enable row level security;
drop policy if exists owners_all on drops;
create policy owners_all on drops for all to authenticated using (is_owner()) with check (is_owner());

-- One card in a mailing. grp: 'best' (80%, top scores) or 'test' (20%, random, to keep learning).
create table if not exists mailed (
  drop_id uuid references drops(id) on delete cascade, parcel_id text references houses(parcel_id),
  grp text, score real, responded boolean default false, job boolean default false, revenue numeric(12,2),
  primary key (drop_id, parcel_id)
);
alter table mailed enable row level security;
drop policy if exists owners_all on mailed;
create policy owners_all on mailed for all to authenticated using (is_owner()) with check (is_owner());

-- Fast load for the map: one compact text blob instead of 160,000 rows.
create or replace function houses_compact() returns text
language sql stable security invoker set search_path = public as $$
  select string_agg(concat_ws('|', parcel_id, round(lat::numeric,5), round(lon::numeric,5),
         round(flood::numeric,2), round(s_size::numeric,2), round(s_value::numeric,2), coalesce(gutters,'')), E'\n')
  from houses where is_owner();
$$;
