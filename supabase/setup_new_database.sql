-- ============================================================================
-- WORSHIPFLOW V4 - COMPLETE DATABASE SETUP SCRIPT
-- ============================================================================
-- This script creates all tables, functions, policies, and seed data needed
-- for a fresh Supabase database. Run this in the Supabase SQL editor after
-- creating a new Supabase project.
--
-- Usage:
-- 1. Go to your Supabase project SQL editor (https://supabase.com/dashboard)
-- 2. Copy and paste this entire script
-- 3. Run it to set up the database
-- 4. Your app will be ready to use!
--
-- NOTE: This script is designed to be run multiple times safely.
-- All tables and policies use IF NOT EXISTS / ON CONFLICT DO NOTHING
-- ============================================================================

-- ----------------------------------------------------------------------------
-- PHASE 1: EXTENSIONS & ENABLE ROW LEVEL SECURITY
-- ----------------------------------------------------------------------------
-- Ensure pgcrypto extension is available for UUID generation
create extension if not exists "uuid-ossp";

-- ----------------------------------------------------------------------------
-- PHASE 2: TABLE DEFINITIONS (in dependency order)
-- ----------------------------------------------------------------------------

-- ========================================
-- 2.1 POSITIONS TABLE (no dependencies)
-- Worship team positions (Drummer, Guitar, etc.)
-- ========================================
create table if not exists public.positions (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

-- ========================================
-- 2.2 MUSICIANS TABLE (no dependencies yet)
-- Musicians in the worship team
-- ========================================
create table if not exists public.musicians (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ========================================
-- 2.3 MUSICIAN_POSITIONS TABLE
-- Junction table linking musicians to their positions
-- ========================================
create table if not exists public.musician_positions (
  musician_id uuid not null references public.musicians(id) on delete cascade,
  position_id uuid not null references public.positions(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (musician_id, position_id)
);

-- ========================================
-- 2.4 SCHEDULES TABLE
-- Worship service schedules (Sundays, Thursdays)
-- ========================================
create table if not exists public.schedules (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  service_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ========================================
-- 2.5 SCHEDULE_ASSIGNMENTS TABLE
-- Links musicians to specific positions in specific schedules
-- ========================================
create table if not exists public.schedule_assignments (
  id uuid primary key default gen_random_uuid(),
  schedule_id uuid not null references public.schedules(id) on delete cascade,
  position_id uuid not null references public.positions(id) on delete cascade,
  musician_id uuid not null references public.musicians(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique(schedule_id, position_id)
);

-- ========================================
-- 2.6 MUSICIAN_AVAILABILITY TABLE
-- Musicians can mark their availability for service dates
-- ========================================
create table if not exists public.musician_availability (
  musician_id uuid not null references public.musicians(id) on delete cascade,
  service_date date not null,
  status text not null default 'available' check (status in ('available','not_available')),
  created_at timestamptz not null default now(),
  primary key (musician_id, service_date),
  check (extract(dow from service_date) in (0, 4))  -- Sunday (0) or Thursday (4) only
);

-- ========================================
-- 2.7 SCHEDULE_EMAIL_REMINDERS TABLE
-- Tracks which reminder emails have been sent
-- ========================================
create table if not exists public.schedule_email_reminders (
  schedule_id uuid not null references public.schedules(id) on delete cascade,
  musician_id uuid not null references public.musicians(id) on delete cascade,
  recipient_email text not null,
  service_date date not null,
  created_at timestamptz not null default now(),
  primary key (schedule_id, musician_id, recipient_email, service_date)
);

-- ========================================
-- 2.8 PROFILES TABLE (references musicians)
-- User profiles linked to auth.users.id
-- ========================================
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '',
  email text not null default '',
  role text not null default 'user' check (role in ('admin','user')),
  musician_id uuid references public.musicians(id) on delete set null,
  status text not null default 'active' check (status in ('active','inactive')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ============================================================================
-- PHASE 3: INDEXES
-- ============================================================================

-- Index for finding profiles by musician_id
create index if not exists idx_profiles_musician_id on public.profiles(musician_id);

-- Index for finding schedule assignments by musician
create index if not exists idx_assignments_musician_id on public.schedule_assignments(musician_id);

-- Index for finding schedule assignments by schedule
create index if not exists idx_assignments_schedule_id on public.schedule_assignments(schedule_id);

-- Index for filtering availability by date
create index if not exists idx_musician_availability_service_date on public.musician_availability(service_date);

-- Unique index for profile names (case-insensitive, trimmed)
create unique index if not exists profiles_name_unique_ci
on public.profiles (lower(btrim(name)))
where btrim(name) <> '';

-- ============================================================================
-- PHASE 4: FUNCTIONS
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 4.1 SIGNUP_NAME_EXISTS FUNCTION
-- Checks if a name is already taken during signup
-- ----------------------------------------------------------------------------
create or replace function public.signup_name_exists(p_name text)
returns boolean
language sql
stable
security definer
set search_path = public, auth
as $$
  select case
    when nullif(btrim(p_name), '') is null then false
    else
      exists (
        select 1
        from public.profiles
        where lower(btrim(name)) = lower(btrim(p_name))
      )
      or exists (
        select 1
        from auth.users
        where lower(btrim(raw_user_meta_data->>'full_name')) = lower(btrim(p_name))
      )
    end;
$$;

revoke all on function public.signup_name_exists(text) from public;
grant execute on function public.signup_name_exists(text) to anon, authenticated;

-- ----------------------------------------------------------------------------
-- 4.2 BOOTSTRAP_MY_ACCOUNT FUNCTION
-- Creates profile and musician records for new users
-- Called automatically after login/signup
-- ----------------------------------------------------------------------------
create or replace function public.bootstrap_my_account()
returns public.profiles
language plpgsql
security definer
set search_path = public
as $$
declare
  u auth.users%rowtype;
  p public.profiles%rowtype;
  m_id uuid;
  requested_name text;
  requested_positions jsonb;
  position_value text;
  p_id uuid;
begin
  select * into u from auth.users where id = auth.uid();

  if u.id is null then
    raise exception 'Not authenticated';
  end if;

  requested_name := trim(coalesce(u.raw_user_meta_data->>'full_name', ''));
  if requested_name = '' then
    requested_name := split_part(coalesce(u.email, 'User'), '@', 1);
  end if;

  select * into p from public.profiles where id = u.id;

  -- If profile already exists with a musician_id, just return it
  if p.id is not null and p.musician_id is not null then
    return p;
  end if;

  -- Create a musician record
  insert into public.musicians(name, active)
  values(requested_name, true)
  returning id into m_id;

  -- Create or update the profile
  insert into public.profiles(id, name, email, role, musician_id, status)
  values(u.id, requested_name, coalesce(u.email,''), 'user', m_id, 'active')
  on conflict (id) do update set
    name = excluded.name,
    email = excluded.email,
    musician_id = excluded.musician_id,
    updated_at = now();

  -- Link musician to positions from user metadata (if any)
  requested_positions := case
    when jsonb_typeof(u.raw_user_meta_data->'position_ids') = 'array'
      then u.raw_user_meta_data->'position_ids'
    else '[]'::jsonb
  end;

  for position_value in
    select value from jsonb_array_elements_text(requested_positions)
  loop
    begin
      p_id := position_value::uuid;
      if exists(select 1 from public.positions where id = p_id) then
        insert into public.musician_positions(musician_id, position_id)
        values(m_id, p_id)
        on conflict do nothing;
      end if;
    exception when invalid_text_representation then
      null;
    end;
  end loop;

  select * into p from public.profiles where id = u.id;
  return p;
end;
$$;

grant execute on function public.bootstrap_my_account() to authenticated;

-- ----------------------------------------------------------------------------
-- 4.3 UPDATE_MY_PROFILE FUNCTION
-- Allows users to update their profile name
-- ----------------------------------------------------------------------------
create or replace function public.update_my_profile(p_name text)
returns public.profiles
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  updated_profile public.profiles%rowtype;
  current_email text;
begin
  if auth.uid() is null then
    raise exception 'Not authenticated';
  end if;

  if trim(coalesce(p_name, '')) = '' then
    raise exception 'Name is required';
  end if;

  select email into current_email
  from auth.users
  where id = auth.uid();

  update public.profiles
  set name = trim(p_name),
      email = coalesce(current_email, email),
      updated_at = now()
  where id = auth.uid()
  returning * into updated_profile;

  if updated_profile.id is null then
    raise exception 'Profile not found';
  end if;

  if updated_profile.musician_id is not null then
    update public.musicians
    set name = trim(p_name)
    where id = updated_profile.musician_id;
  end if;

  return updated_profile;
end;
$$;

revoke all on function public.update_my_profile(text) from public;
grant execute on function public.update_my_profile(text) to authenticated;

-- ----------------------------------------------------------------------------
-- 4.4 IS_ADMIN FUNCTION
-- Admin helper to check if current user is an active admin
-- ----------------------------------------------------------------------------
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists(
    select 1 from public.profiles
    where id = auth.uid()
      and role = 'admin'
      and status = 'active'
  );
$$;

grant execute on function public.is_admin() to authenticated;

-- ============================================================================
-- PHASE 5: ROW LEVEL SECURITY (RLS) POLICIES
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 5.1 POSITIONS POLICY
-- All authenticated users can read positions
-- Only admins can write
-- ----------------------------------------------------------------------------
alter table public.positions enable row level security;
drop policy if exists "positions authenticated read" on public.positions;
create policy "positions authenticated read" on public.positions
for select to anon, authenticated using (true);

-- ----------------------------------------------------------------------------
-- 5.2 PROFILES POLICIES
-- Users can read their own profile (or admin can read any)
-- Only admins can update other users' profiles
-- Profile creation is ONLY via bootstrap_my_account() function
-- ----------------------------------------------------------------------------
alter table public.profiles enable row level security;
drop policy if exists "profiles own read" on public.profiles;
drop policy if exists "profiles admin read" on public.profiles;
drop policy if exists "profiles admin update" on public.profiles;
drop policy if exists "profiles own update" on public.profiles;
create policy "profiles own read" on public.profiles
for select to authenticated using (id = auth.uid() or public.is_admin());
create policy "profiles admin update" on public.profiles
for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- 5.3 MUSICIANS POLICIES
-- All authenticated users can read musicians
-- Only admins can write
-- ----------------------------------------------------------------------------
alter table public.musicians enable row level security;
drop policy if exists "musicians authenticated read" on public.musicians;
drop policy if exists "musicians admin write" on public.musicians;
create policy "musicians authenticated read" on public.musicians
for select to authenticated using (true);
create policy "musicians admin write" on public.musicians
for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- 5.4 MUSICIAN_POSITIONS POLICIES
-- All authenticated users can read
-- Only admins can write
-- Owners can insert/update their own musician's positions
-- ----------------------------------------------------------------------------
alter table public.musician_positions enable row level security;
drop policy if exists "musician_positions authenticated read" on public.musician_positions;
drop policy if exists "musician_positions admin write" on public.musician_positions;
create policy "musician_positions authenticated read" on public.musician_positions
for select to authenticated using (true);
create policy "musician_positions admin write" on public.musician_positions
for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "musician_positions owner insert" on public.musician_positions;
drop policy if exists "musician_positions owner update" on public.musician_positions;
drop policy if exists "musician_positions owner delete" on public.musician_positions;
create policy "musician_positions owner insert" on public.musician_positions
for insert to authenticated with check (
  exists (
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_positions.musician_id
  )
);
create policy "musician_positions owner update" on public.musician_positions
for update to authenticated using (
  exists (
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_positions.musician_id
  )
) with check (
  exists (
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_positions.musician_id
  )
);
create policy "musician_positions owner delete" on public.musician_positions
for delete to authenticated using (
  exists (
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_positions.musician_id
  )
);

-- ----------------------------------------------------------------------------
-- 5.5 SCHEDULES POLICIES
-- All authenticated users can read schedules
-- Only admins can create/update/delete
-- ----------------------------------------------------------------------------
alter table public.schedules enable row level security;
drop policy if exists "schedules authenticated read" on public.schedules;
drop policy if exists "schedules admin write" on public.schedules;
create policy "schedules authenticated read" on public.schedules
for select to authenticated using (true);
create policy "schedules admin write" on public.schedules
for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- 5.6 SCHEDULE_ASSIGNMENTS POLICIES
-- All authenticated users can read
-- Only admins can write
-- ----------------------------------------------------------------------------
alter table public.schedule_assignments enable row level security;
drop policy if exists "assignments authenticated read" on public.schedule_assignments;
drop policy if exists "assignments admin write" on public.schedule_assignments;
create policy "assignments authenticated read" on public.schedule_assignments
for select to authenticated using (true);
create policy "assignments admin write" on public.schedule_assignments
for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- 5.7 MUSICIAN_AVAILABILITY POLICIES
-- Musicians can read/write their own availability
-- Admins can do anything
-- Availability can only be set/updated for future Sunday/Thursday dates
-- ----------------------------------------------------------------------------
alter table public.musician_availability enable row level security;
drop policy if exists "availability owner or admin read" on public.musician_availability;
drop policy if exists "availability owner insert" on public.musician_availability;
drop policy if exists "availability owner update" on public.musician_availability;
drop policy if exists "availability owner delete" on public.musician_availability;
create policy "availability owner or admin read" on public.musician_availability
for select to authenticated using (
  public.is_admin()
  or exists(
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_availability.musician_id
  )
);
create policy "availability owner insert" on public.musician_availability
for insert to authenticated with check (
  exists(
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_availability.musician_id
  )
  and musician_availability.service_date >= current_date
);
create policy "availability owner update" on public.musician_availability
for update to authenticated using (
  exists(
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_availability.musician_id
  )
  and musician_availability.service_date >= current_date
) with check (
  exists(
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_availability.musician_id
  )
  and musician_availability.service_date >= current_date
);
create policy "availability owner delete" on public.musician_availability
for delete to authenticated using (
  exists(
    select 1 from public.profiles
    where profiles.id = auth.uid()
      and profiles.musician_id = musician_availability.musician_id
  )
);

-- ============================================================================
-- PHASE 6: SEED DATA - WORSHIP POSITIONS
-- ============================================================================
-- Add your worship team positions below
-- Adjust names and sort_order as needed for your team
-- ON CONFLICT DO NOTHING prevents duplicate inserts
-- ============================================================================

-- Use INSERT ... ON CONFLICT pattern that works with multiple inserts
-- Position names are unique, so conflicts are detected on the name field
with new_positions as (
  select * from (
    values
      ('Worship Leader', 1),
      ('Co-Worship Leader', 2),
      ('Pianist', 3),
      ('Keyboard', 4),
      ('Lead Guitar', 5),
      ('Rhythm Guitar', 6),
      ('Bass', 7),
      ('Drums', 8),
      ('Drum Set', 9),
      ('Percussion', 10),
      ('Backup Vocalist', 11),
      ('Sound Tech', 12),
      ('Media/Graphics', 13)
  ) as t(name, sort_order)
)
insert into public.positions (id, name, sort_order)
select gen_random_uuid(), np.name, np.sort_order
from new_positions np
on conflict (name) do nothing;

-- ============================================================================
-- PHASE 7: ADMIN USER SETUP (OPTIONAL)
-- ============================================================================
-- To create an admin user, uncomment the following and replace 'admin@yourchurch.org'
-- with your admin email, then run the script.
--
-- Step 1: Create the auth user first in Supabase Auth
-- Step 2: Get the user ID from the auth.users table
-- Step 3: Uncomment and update the below values
--
-- INSERT INTO public.profiles (id, name, email, role, status)
-- VALUES (
--   '<USER_ID_FROM_AUTH_TABLE>',
--   'Admin Name',
--   'admin@yourchurch.org',
--   'admin',
--   'active'
-- );
-- ============================================================================

-- ============================================================================
-- COMPLETION
-- ============================================================================
-- Your database is now fully set up!
--
-- NEXT STEPS:
-- 1. Update your js/config.js with your new Supabase URL and anon key
-- 2. Deploy any Edge Functions if you're using them:
--    - /functions/v1/schedule-email (for email notifications)
--    - /functions/v1/delete-musician
--    - /functions/v1/delete-user
-- 3. Test account creation and login
-- 4. Your app should now work fully!
-- ============================================================================