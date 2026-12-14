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
create policy owners_all on houses for all to authenticated using ((select is_owner())) with check ((select is_owner()));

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
create policy owners_all on mailed for all to authenticated using ((select is_owner())) with check ((select is_owner()));

-- Fast load for the map: one compact text blob instead of 160,000 rows.
create or replace function houses_compact() returns text
language sql stable security invoker set search_path = public as $$
  select string_agg(concat_ws('|', parcel_id, round(lat::numeric,5), round(lon::numeric,5),
         round(flood::numeric,2), round(s_size::numeric,2), round(s_value::numeric,2), coalesce(gutters,'')), E'\n')
  from houses where (select is_owner());
$$;

-- Neighborhood name for the ranked list (added 2026-12-14): subdivision from the legal description,
-- with phase/unit/lot cut off. Big Palm Bay / Port St John plats keep their unit number.
alter table houses add column if not exists area text;
with a1 as (
  select parcel_id, city, upper(coalesce(subdiv,'')) u,
         regexp_replace(regexp_replace(upper(coalesce(subdiv,'')),'[^A-Z0-9 ]',' ','g'),'\s+',' ','g') c from houses),
a2 as (select parcel_id, city, u, regexp_replace(c,'\m(PHASE|PH|UNIT|UNITS|SEC|SECTION|REPLAT|REPL|RESUB|ADDN|ADD|ADDITION|BLK|BLOCK|LOT|LOTS|PLAT|PART|PT|TRACT|TRAC|TR|NO|FIRST|SECOND|THIRD|FOURTH|FIFTH|AMENDED|AMD|REVISED|REV|P U D|PUD|SUBD|STAGE|PB|PG)\M.*$','') c from a1),
a3 as (select parcel_id, city, u, trim(regexp_replace(regexp_replace(c,'[0-9]',' ','g'),'\s+',' ','g')) c from a2),
a4 as (select parcel_id, city, u, regexp_replace(regexp_replace(c,'\s+(ONE|TWO|THREE|FOUR|FIVE|SIX|I|II|III|IV|V|VI|VII|A|B|C|O|ON|S|OF|AT|THE|PU|P)$',''),'\s+(ONE|TWO|THREE|FOUR|FIVE|SIX|I|II|III|IV|V|VI|VII|A|B|C|O|ON|S|OF|AT|THE|PU|P)$','') c from a3)
update houses h set area = initcap(case
    when a4.c in ('PORT MALABAR','PORT ST JOHN') and a4.u ~ 'UNIT [0-9]+' then a4.c || ' UNIT ' || substring(a4.u from 'UNIT ([0-9]+)')
    when length(a4.c) < 3 then coalesce(h.city,'') || ' (other)'
    else a4.c end)
from a4 where a4.parcel_id = h.parcel_id;

create or replace function houses_compact() returns text
language sql stable security invoker set search_path = public as $$
  select string_agg(concat_ws('|', parcel_id, round(lat::numeric,5), round(lon::numeric,5),
         round(flood::numeric,2), round(s_size::numeric,2), round(s_value::numeric,2), coalesce(gutters,''), coalesce(area,'')), E'\n')
  from houses where (select is_owner());
$$;

-- Size and value scores (Tim, 2026-12-14): bigger and pricier always score higher, no cap.
-- Score = share of Brevard owner-lived homes that are smaller / cheaper (0 to 1). Re-run after loading new house records.
with r as (select parcel_id, percent_rank() over (order by coalesce(sqft,0)) ps, percent_rank() over (order by coalesce(value,0)) pv from houses)
update houses h set s_size = round(r.ps::numeric,3), s_value = round(r.pv::numeric,3) from r where r.parcel_id = h.parcel_id;

-- Value score = value per sq ft (Tim, 2026-12-14), replacing total value above. Re-run after the block above.
with r as (select parcel_id, percent_rank() over (order by case when coalesce(sqft,0)>0 then value::numeric/sqft else 0 end) pv from houses)
update houses h set s_value = round(r.pv::numeric,3) from r where r.parcel_id = h.parcel_id;
