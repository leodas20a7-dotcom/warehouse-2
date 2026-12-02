-- =====================================================================
-- FULL DATABASE SETUP (all 41 migrations in order)
-- =====================================================================

-- >>> 20261117122332_core_schema.sql
-- =====================================================================
-- Phase 1 core schema: enums, tables, generic triggers, indexes.
-- Conventions:
--   * every business table has created_at, updated_at, deleted_at (soft delete)
--   * timestamps are timestamptz (stored UTC, displayed Asia/Kolkata in the UI)
--   * money (later phases) is bigint paise; no money columns exist in Phase 1
--   * no sizes / temperatures / rates are hard-coded: they live in rows
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- Enums ----------
create type public.app_role as enum ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF', 'CLIENT');
create type public.storage_type as enum ('DRY', 'CHILLED', 'FROZEN', 'DEEP_FREEZE', 'BONDED', 'HAZMAT');
create type public.slot_status as enum ('FREE', 'OCCUPIED', 'BLOCKED');
create type public.vacancy_status as enum ('OPEN', 'ON_HOLD', 'CLOSED');
create type public.applicant_status as enum ('APPLIED', 'INTERVIEW', 'OFFERED', 'JOINED', 'REJECTED');
create type public.audit_action as enum ('INSERT', 'UPDATE', 'DELETE');

-- ---------- Generic updated_at trigger ----------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- ---------- warehouses ----------
create sequence public.warehouse_code_seq;

create table public.warehouses (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique
                     default ('W' || nextval('public.warehouse_code_seq'))
                     check (code ~ '^[A-Z0-9]{1,10}$'),
  name             text not null check (length(trim(name)) > 0),
  address_line1    text,
  address_line2    text,
  city             text,
  district         text,
  state            text not null default 'Tamil Nadu',
  pincode          text check (pincode is null or pincode ~ '^[1-9][0-9]{5}$'),
  latitude         numeric(9,6) check (latitude between -90 and 90),
  longitude        numeric(9,6) check (longitude between -180 and 180),
  total_area_sqft  numeric(12,2) check (total_area_sqft is null or total_area_sqft >= 0),
  contact_name     text,
  contact_phone    text,
  contact_email    text,
  opens_at         time,
  closes_at        time,
  is_24x7          boolean not null default false,
  operating_notes  text,
  is_active        boolean not null default true,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
alter sequence public.warehouse_code_seq owned by public.warehouses.code;

-- ---------- profiles (1:1 with auth.users) ----------
create table public.profiles (
  id                    uuid primary key references auth.users(id) on delete cascade,
  email                 text not null,
  full_name             text not null default '',
  phone                 text,
  role                  public.app_role not null default 'CLIENT',
  -- STAFF belong to exactly one warehouse; managers use warehouse_managers
  warehouse_id          uuid references public.warehouses(id),
  preferred_language    text not null default 'en' check (preferred_language in ('en', 'ta')),
  is_active             boolean not null default true,
  must_change_password  boolean not null default false,
  created_by            uuid references auth.users(id) on delete set null,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  deleted_at            timestamptz,
  constraint staff_has_warehouse check (role <> 'STAFF' or warehouse_id is not null)
);

-- ---------- warehouse_managers (manager <-> warehouse, many-to-many) ----------
create table public.warehouse_managers (
  id            uuid primary key default gen_random_uuid(),
  warehouse_id  uuid not null references public.warehouses(id),
  user_id       uuid not null references public.profiles(id) on delete cascade,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
create unique index warehouse_managers_active_uq
  on public.warehouse_managers (warehouse_id, user_id) where deleted_at is null;

-- ---------- zones ----------
create table public.zones (
  id            uuid primary key default gen_random_uuid(),
  warehouse_id  uuid not null references public.warehouses(id),
  code          text not null default '' check (code ~ '^[A-Z0-9]{1,10}$'),  -- '' => auto Z<n>
  name          text not null check (length(trim(name)) > 0),
  storage_type  public.storage_type not null,
  temp_min      numeric(5,2),
  temp_max      numeric(5,2),
  notes         text,
  is_active     boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  -- DRY zones have no temperature band; temperature-controlled zones must have one.
  constraint zone_temperature_band check (
    case storage_type
      when 'DRY' then temp_min is null and temp_max is null
      when 'CHILLED' then temp_min is not null and temp_max is not null
      when 'FROZEN' then temp_min is not null and temp_max is not null
      when 'DEEP_FREEZE' then temp_min is not null and temp_max is not null
      else (temp_min is null) = (temp_max is null)       -- BONDED / HAZMAT: optional band
    end
    and (temp_min is null or temp_min <= temp_max)
  ),
  constraint zones_code_per_warehouse unique (warehouse_id, code)
);

-- ---------- brigade_types (admin-customisable storage unit) ----------
create table public.brigade_types (
  id             uuid primary key default gen_random_uuid(),
  name           text not null unique check (length(trim(name)) > 0),
  description    text,
  length_m       numeric(6,3) not null check (length_m > 0),
  width_m        numeric(6,3) not null check (width_m > 0),
  height_m       numeric(6,3) not null check (height_m > 0),
  max_weight_kg  numeric(10,2) not null check (max_weight_kg > 0),
  volume_m3      numeric(12,3) generated always as (round(length_m * width_m * height_m, 3)) stored,
  is_default     boolean not null default false,
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create unique index brigade_types_single_default
  on public.brigade_types (is_default) where is_default and deleted_at is null;

-- ---------- brigade_slots ----------
create table public.brigade_slots (
  id               uuid primary key default gen_random_uuid(),
  warehouse_id     uuid not null references public.warehouses(id),
  zone_id          uuid not null references public.zones(id),
  brigade_type_id  uuid not null references public.brigade_types(id),
  aisle            integer not null check (aisle > 0),
  rack             integer not null check (rack > 0),
  level            integer not null check (level > 0),
  position         integer not null check (position > 0),
  code             text not null unique,
  status           public.slot_status not null default 'FREE',
  notes            text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz,
  constraint brigade_slots_location_uq unique (zone_id, aisle, rack, level, position)
);
-- EXTENSION POINT (Phase 2+): stock / inward receipts will reference brigade_slots.id
-- and move status FREE -> OCCUPIED. Nothing in Phase 1 sets OCCUPIED automatically.

-- ---------- vacancies / applicants (basic hiring) ----------
create table public.vacancies (
  id             uuid primary key default gen_random_uuid(),
  warehouse_id   uuid references public.warehouses(id),   -- null = head office (admin only)
  title          text not null check (length(trim(title)) > 0),
  role_to_hire   public.app_role not null default 'STAFF'
                   check (role_to_hire in ('WAREHOUSE_MANAGER', 'STAFF')),
  description    text,
  openings       integer not null default 1 check (openings > 0),
  status         public.vacancy_status not null default 'OPEN',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);

create table public.applicants (
  id                 uuid primary key default gen_random_uuid(),
  vacancy_id         uuid not null references public.vacancies(id),
  warehouse_id       uuid references public.warehouses(id),  -- copied from vacancy by trigger
  full_name          text not null check (length(trim(full_name)) > 0),
  email              text,
  phone              text,
  status             public.applicant_status not null default 'APPLIED',
  status_changed_at  timestamptz not null default now(),
  notes              text,
  user_id            uuid references public.profiles(id) on delete set null,  -- set when account created
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  deleted_at         timestamptz
);

-- ---------- audit_logs (append-only, written only by trigger) ----------
create table public.audit_logs (
  id            bigint generated always as identity primary key,
  table_name    text not null,
  record_id     uuid,
  warehouse_id  uuid,
  action        public.audit_action not null,
  old_data      jsonb,
  new_data      jsonb,
  changed_by    uuid,           -- auth.uid(); null = system / service role
  changed_at    timestamptz not null default now()
);

-- ---------- Indexes ----------
create index profiles_role_idx            on public.profiles (role);
create index profiles_warehouse_idx       on public.profiles (warehouse_id);
create index warehouse_managers_user_idx  on public.warehouse_managers (user_id);
create index warehouse_managers_wh_idx    on public.warehouse_managers (warehouse_id);
create index zones_warehouse_idx          on public.zones (warehouse_id);
create index brigade_slots_warehouse_idx  on public.brigade_slots (warehouse_id);
create index brigade_slots_zone_idx       on public.brigade_slots (zone_id);
create index brigade_slots_status_idx     on public.brigade_slots (status);
create index brigade_slots_type_idx       on public.brigade_slots (brigade_type_id);
create index vacancies_warehouse_idx      on public.vacancies (warehouse_id);
create index vacancies_status_idx         on public.vacancies (status);
create index applicants_vacancy_idx       on public.applicants (vacancy_id);
create index applicants_warehouse_idx     on public.applicants (warehouse_id);
create index applicants_status_idx        on public.applicants (status);
create index audit_logs_record_idx        on public.audit_logs (table_name, record_id);
create index audit_logs_changed_at_idx    on public.audit_logs (changed_at desc);
create index audit_logs_warehouse_idx     on public.audit_logs (warehouse_id);

-- ---------- updated_at triggers ----------
do $$
declare t text;
begin
  foreach t in array array['warehouses','profiles','warehouse_managers','zones',
                           'brigade_types','brigade_slots','vacancies','applicants']
  loop
    execute format(
      'create trigger set_updated_at before update on public.%I
         for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ---------- Denormalisation guards ----------
-- brigade_slots.warehouse_id always follows its zone (so RLS on warehouse_id can't be spoofed)
create or replace function public.slot_sync_warehouse()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  select z.warehouse_id into new.warehouse_id from public.zones z where z.id = new.zone_id;
  if new.warehouse_id is null then
    raise exception 'Zone % not found', new.zone_id using errcode = '23503';
  end if;
  return new;
end;
$$;
create trigger slot_sync_warehouse before insert or update of zone_id, warehouse_id
  on public.brigade_slots for each row execute function public.slot_sync_warehouse();

-- applicants.warehouse_id always follows its vacancy
create or replace function public.applicant_sync_warehouse()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  select v.warehouse_id into new.warehouse_id from public.vacancies v where v.id = new.vacancy_id;
  if tg_op = 'UPDATE' and new.status is distinct from old.status then
    new.status_changed_at := now();
  end if;
  return new;
end;
$$;
create trigger applicant_sync_warehouse before insert or update
  on public.applicants for each row execute function public.applicant_sync_warehouse();

-- zone code defaults to Z<n> within its warehouse when not supplied
create or replace function public.zone_default_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.code is null or new.code = '' then
    select 'Z' || (count(*) + 1) into new.code from public.zones z where z.warehouse_id = new.warehouse_id;
  end if;
  new.code := upper(new.code);
  return new;
end;
$$;
create trigger zone_default_code before insert on public.zones
  for each row execute function public.zone_default_code();

-- ---------- Profile creation from auth.users ----------
-- Role comes ONLY from raw_app_meta_data (settable only with the service key),
-- never from user-editable user_metadata. Default is CLIENT (no Phase 1 access).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, full_name, phone, role, warehouse_id, must_change_password, created_by)
  values (
    new.id,
    coalesce(new.email, ''),
    coalesce(new.raw_user_meta_data ->> 'full_name', split_part(coalesce(new.email, ''), '@', 1)),
    new.raw_user_meta_data ->> 'phone',
    coalesce((new.raw_app_meta_data ->> 'role')::public.app_role, 'CLIENT'),
    nullif(new.raw_app_meta_data ->> 'warehouse_id', '')::uuid,
    coalesce((new.raw_app_meta_data ->> 'must_change_password')::boolean, false),
    nullif(new.raw_app_meta_data ->> 'created_by', '')::uuid
  );
  return new;
end;
$$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- GoTrue's admin createUser writes app_metadata in a follow-up UPDATE, so sync the
-- provisioning keys when they change. Only the service key can change app_metadata.
-- Untouched keys are left alone, so later admin edits in profiles are not overwritten.
create or replace function public.handle_user_app_metadata()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  n jsonb := coalesce(new.raw_app_meta_data, '{}'::jsonb);
  o jsonb := coalesce(old.raw_app_meta_data, '{}'::jsonb);
begin
  if (n -> 'role') is distinct from (o -> 'role')
     or (n -> 'warehouse_id') is distinct from (o -> 'warehouse_id')
     or (n -> 'must_change_password') is distinct from (o -> 'must_change_password')
     or (n -> 'created_by') is distinct from (o -> 'created_by') then
    update public.profiles p set
      role = case when (n -> 'role') is distinct from (o -> 'role') and n ? 'role'
                  then (n ->> 'role')::public.app_role else p.role end,
      warehouse_id = case when (n -> 'warehouse_id') is distinct from (o -> 'warehouse_id')
                          then nullif(n ->> 'warehouse_id', '')::uuid else p.warehouse_id end,
      must_change_password = case when (n -> 'must_change_password') is distinct from (o -> 'must_change_password')
                                  then coalesce((n ->> 'must_change_password')::boolean, false)
                                  else p.must_change_password end,
      created_by = case when (n -> 'created_by') is distinct from (o -> 'created_by')
                        then nullif(n ->> 'created_by', '')::uuid else p.created_by end
    where p.id = new.id;
  end if;
  return new;
end;
$$;
create trigger on_auth_user_app_metadata after update of raw_app_meta_data on auth.users
  for each row execute function public.handle_user_app_metadata();

-- >>> 20261117122403_rls.sql
-- =====================================================================
-- Row Level Security for every Phase 1 table.
--   SUPER_ADMIN        : full access
--   WAREHOUSE_MANAGER  : read/write rows of warehouses listed in warehouse_managers
--   STAFF              : read-only for their own warehouse (profiles.warehouse_id)
--   CLIENT             : no access to Phase 1 tables (own profile row only)
--   anon               : nothing (no grants at all)
-- Role checks live in SECURITY DEFINER helper functions so policies stay short
-- and do not recurse into profiles' own RLS.
-- =====================================================================

-- ---------- Helper functions ----------
create or replace function public.current_app_role()
returns public.app_role
language sql
stable
security definer
set search_path = ''
as $$
  select p.role
  from public.profiles p
  where p.id = auth.uid() and p.is_active and p.deleted_at is null
$$;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.current_app_role() = 'SUPER_ADMIN', false)
$$;

create or replace function public.manages_warehouse(p_warehouse_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_warehouse_id is not null
     and public.current_app_role() = 'WAREHOUSE_MANAGER'
     and exists (
       select 1 from public.warehouse_managers wm
       where wm.user_id = auth.uid()
         and wm.warehouse_id = p_warehouse_id
         and wm.deleted_at is null
     )
$$;

create or replace function public.is_staff_of(p_warehouse_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_warehouse_id is not null and exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'STAFF' and p.is_active
      and p.deleted_at is null and p.warehouse_id = p_warehouse_id
  )
$$;

-- admin, a manager of the warehouse, or staff of the warehouse
create or replace function public.can_read_warehouse(p_warehouse_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_admin() or public.manages_warehouse(p_warehouse_id) or public.is_staff_of(p_warehouse_id)
$$;

-- admin or a manager of the warehouse
create or replace function public.can_write_warehouse(p_warehouse_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_admin() or public.manages_warehouse(p_warehouse_id)
$$;

-- ---------- Enable RLS on every table ----------
alter table public.profiles            enable row level security;
alter table public.warehouses          enable row level security;
alter table public.warehouse_managers  enable row level security;
alter table public.zones               enable row level security;
alter table public.brigade_types       enable row level security;
alter table public.brigade_slots       enable row level security;
alter table public.vacancies           enable row level security;
alter table public.applicants          enable row level security;
alter table public.audit_logs          enable row level security;

-- ---------- profiles ----------
create policy profiles_select on public.profiles for select to authenticated
  using (
    id = auth.uid()
    or public.is_admin()
    or (role = 'STAFF' and public.manages_warehouse(warehouse_id))
  );
create policy profiles_update on public.profiles for update to authenticated
  using (
    id = auth.uid()
    or public.is_admin()
    or (role = 'STAFF' and public.manages_warehouse(warehouse_id))
  )
  with check (
    id = auth.uid()
    or public.is_admin()
    or (role = 'STAFF' and public.manages_warehouse(warehouse_id))
  );
-- no insert policy: profiles are created by the auth.users trigger only
create policy profiles_delete on public.profiles for delete to authenticated
  using (public.is_admin());

-- Column-level privilege guard: non-admins may not escalate role, move warehouses,
-- or (re)activate accounts except managers toggling their own STAFF.
create or replace function public.profiles_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- service role / migrations / triggers without a user: trusted
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;

  if new.id is distinct from old.id
     or new.role is distinct from old.role
     or new.email is distinct from old.email
     or new.warehouse_id is distinct from old.warehouse_id
     or new.created_by is distinct from old.created_by
     or new.deleted_at is distinct from old.deleted_at then
    raise exception 'Not allowed to change protected profile fields' using errcode = '42501';
  end if;

  if new.is_active is distinct from old.is_active then
    if not (old.role = 'STAFF' and old.id <> auth.uid() and public.manages_warehouse(old.warehouse_id)) then
      raise exception 'Not allowed to change account status' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;
create trigger profiles_guard before update on public.profiles
  for each row execute function public.profiles_guard();

-- ---------- warehouses ----------
create policy warehouses_select on public.warehouses for select to authenticated
  using (public.can_read_warehouse(id));
create policy warehouses_insert on public.warehouses for insert to authenticated
  with check (public.is_admin());
create policy warehouses_update on public.warehouses for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy warehouses_delete on public.warehouses for delete to authenticated
  using (public.is_admin());

-- ---------- warehouse_managers ----------
create policy warehouse_managers_select on public.warehouse_managers for select to authenticated
  using (public.is_admin() or user_id = auth.uid());
create policy warehouse_managers_insert on public.warehouse_managers for insert to authenticated
  with check (public.is_admin());
create policy warehouse_managers_update on public.warehouse_managers for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy warehouse_managers_delete on public.warehouse_managers for delete to authenticated
  using (public.is_admin());

-- ---------- zones ----------
create policy zones_select on public.zones for select to authenticated
  using (public.can_read_warehouse(warehouse_id));
create policy zones_insert on public.zones for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id));
create policy zones_update on public.zones for update to authenticated
  using (public.can_write_warehouse(warehouse_id))
  with check (public.can_write_warehouse(warehouse_id));
create policy zones_delete on public.zones for delete to authenticated
  using (public.can_write_warehouse(warehouse_id));

-- ---------- brigade_types (global catalogue: admin writes, internal roles read) ----------
create policy brigade_types_select on public.brigade_types for select to authenticated
  using (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF'));
create policy brigade_types_insert on public.brigade_types for insert to authenticated
  with check (public.is_admin());
create policy brigade_types_update on public.brigade_types for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy brigade_types_delete on public.brigade_types for delete to authenticated
  using (public.is_admin());

-- ---------- brigade_slots ----------
create policy brigade_slots_select on public.brigade_slots for select to authenticated
  using (public.can_read_warehouse(warehouse_id));
create policy brigade_slots_insert on public.brigade_slots for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id));
create policy brigade_slots_update on public.brigade_slots for update to authenticated
  using (public.can_write_warehouse(warehouse_id))
  with check (public.can_write_warehouse(warehouse_id));
create policy brigade_slots_delete on public.brigade_slots for delete to authenticated
  using (public.can_write_warehouse(warehouse_id));

-- ---------- vacancies / applicants (admin + managers of the warehouse; not staff) ----------
create policy vacancies_select on public.vacancies for select to authenticated
  using (public.can_write_warehouse(warehouse_id));
create policy vacancies_insert on public.vacancies for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id));
create policy vacancies_update on public.vacancies for update to authenticated
  using (public.can_write_warehouse(warehouse_id))
  with check (public.can_write_warehouse(warehouse_id));
create policy vacancies_delete on public.vacancies for delete to authenticated
  using (public.is_admin());

create policy applicants_select on public.applicants for select to authenticated
  using (public.can_write_warehouse(warehouse_id));
create policy applicants_insert on public.applicants for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id));
create policy applicants_update on public.applicants for update to authenticated
  using (public.can_write_warehouse(warehouse_id))
  with check (public.can_write_warehouse(warehouse_id));
create policy applicants_delete on public.applicants for delete to authenticated
  using (public.is_admin());

-- ---------- audit_logs: admin read-only; nobody writes except the trigger ----------
create policy audit_logs_select on public.audit_logs for select to authenticated
  using (public.is_admin());

-- ---------- Grants (defence in depth on top of RLS) ----------
revoke all on all tables    in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke all on public.audit_logs from authenticated;
grant select on public.audit_logs to authenticated;
-- updated_at/created_at are server-managed but harmless; id/role guarded by trigger.

alter default privileges in schema public revoke all on tables    from anon;
alter default privileges in schema public revoke all on sequences from anon;
alter default privileges in schema public revoke execute on functions from anon, public;

-- helper functions: callable by signed-in users only
revoke execute on all functions in schema public from anon, public;
grant execute on function public.current_app_role()            to authenticated;
grant execute on function public.is_admin()                    to authenticated;
grant execute on function public.manages_warehouse(uuid)       to authenticated;
grant execute on function public.is_staff_of(uuid)             to authenticated;
grant execute on function public.can_read_warehouse(uuid)      to authenticated;
grant execute on function public.can_write_warehouse(uuid)     to authenticated;

-- >>> 20261117122427_audit_slots_dashboard.sql
-- =====================================================================
-- Audit trigger, bulk slot builder, dashboard view.
-- =====================================================================

-- ---------- Generic audit trigger ----------
create or replace function public.audit_row_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb;
  v_new jsonb;
  v_id  uuid;
  v_wh  uuid;
begin
  if tg_op in ('UPDATE', 'DELETE') then v_old := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_new := to_jsonb(new); end if;

  -- ignore no-op updates (only updated_at bumped)
  if tg_op = 'UPDATE' and (v_old - 'updated_at') = (v_new - 'updated_at') then
    return null;
  end if;

  v_id := coalesce(v_new ->> 'id', v_old ->> 'id')::uuid;
  if tg_table_name = 'warehouses' then
    v_wh := v_id;
  else
    v_wh := nullif(coalesce(v_new ->> 'warehouse_id', v_old ->> 'warehouse_id'), '')::uuid;
  end if;

  insert into public.audit_logs (table_name, record_id, warehouse_id, action, old_data, new_data, changed_by)
  values (tg_table_name, v_id, v_wh, tg_op::public.audit_action, v_old, v_new, auth.uid());

  return null;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['warehouses','profiles','warehouse_managers','zones',
                           'brigade_types','brigade_slots','vacancies','applicants']
  loop
    execute format(
      'create trigger audit_row_change after insert or update or delete on public.%I
         for each row execute function public.audit_row_change()', t);
  end loop;
end $$;

-- ---------- Bulk slot builder ----------
-- Creates aisles x racks x levels x slots_per_level brigade slots in a zone.
-- Codes look like W1-Z2-A3-R4-L2-B07. Existing positions are skipped, so the
-- function is safe to re-run or to extend a layout (use p_aisle_start).
-- SECURITY INVOKER: RLS still applies to the inserts; the explicit check just
-- gives a clear error message.
create or replace function public.create_brigade_slots(
  p_zone_id          uuid,
  p_brigade_type_id  uuid,
  p_aisles           integer,
  p_racks            integer,
  p_levels           integer,
  p_slots_per_level  integer default 1,
  p_aisle_start      integer default 1
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_warehouse_id uuid;
  v_wh_code      text;
  v_zone_code    text;
  v_total        bigint;
  v_count        integer;
begin
  select z.warehouse_id, w.code, z.code
    into v_warehouse_id, v_wh_code, v_zone_code
  from public.zones z
  join public.warehouses w on w.id = z.warehouse_id
  where z.id = p_zone_id and z.deleted_at is null;

  if v_warehouse_id is null then
    raise exception 'Zone not found' using errcode = 'P0002';
  end if;

  if not public.can_write_warehouse(v_warehouse_id) then
    raise exception 'Not allowed to create slots in this warehouse' using errcode = '42501';
  end if;

  if coalesce(p_aisles, 0) < 1 or coalesce(p_racks, 0) < 1 or coalesce(p_levels, 0) < 1
     or coalesce(p_slots_per_level, 0) < 1 or coalesce(p_aisle_start, 0) < 1 then
    raise exception 'Aisles, racks, levels and slots per level must be at least 1' using errcode = '22023';
  end if;

  v_total := p_aisles::bigint * p_racks * p_levels * p_slots_per_level;
  if v_total > 20000 then
    raise exception 'Too many slots in one request (% > 20000)', v_total using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.brigade_types bt
    where bt.id = p_brigade_type_id and bt.is_active and bt.deleted_at is null
  ) then
    raise exception 'Brigade type not found or inactive' using errcode = 'P0002';
  end if;

  insert into public.brigade_slots (warehouse_id, zone_id, brigade_type_id, aisle, rack, level, position, code)
  select v_warehouse_id, p_zone_id, p_brigade_type_id, a, r, l, s,
         format('%s-%s-A%s-R%s-L%s-B%s', v_wh_code, v_zone_code, a, r, l, lpad(s::text, 2, '0'))
  from generate_series(p_aisle_start, p_aisle_start + p_aisles - 1) as a,
       generate_series(1, p_racks)           as r,
       generate_series(1, p_levels)          as l,
       generate_series(1, p_slots_per_level) as s
  on conflict do nothing;

  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke execute on function public.create_brigade_slots(uuid, uuid, integer, integer, integer, integer, integer) from anon, public;
grant execute on function public.create_brigade_slots(uuid, uuid, integer, integer, integer, integer, integer) to authenticated;

-- ---------- Dashboard view ----------
-- security_invoker => RLS of the caller applies: admin sees all, manager only theirs,
-- staff only theirs, client nothing.
create view public.v_zone_slot_summary
with (security_invoker = true)
as
select
  w.id            as warehouse_id,
  w.code          as warehouse_code,
  w.name          as warehouse_name,
  z.id            as zone_id,
  z.code          as zone_code,
  z.name          as zone_name,
  z.storage_type  as storage_type,
  z.temp_min,
  z.temp_max,
  count(s.id)::integer                                       as total_slots,
  (count(s.id) filter (where s.status = 'FREE'))::integer     as free_slots,
  (count(s.id) filter (where s.status = 'OCCUPIED'))::integer as occupied_slots,
  (count(s.id) filter (where s.status = 'BLOCKED'))::integer  as blocked_slots
from public.warehouses w
join public.zones z
  on z.warehouse_id = w.id and z.deleted_at is null
left join public.brigade_slots s
  on s.zone_id = z.id and s.deleted_at is null
where w.deleted_at is null
group by w.id, w.code, w.name, z.id, z.code, z.name, z.storage_type, z.temp_min, z.temp_max;

revoke all on public.v_zone_slot_summary from anon;
grant select on public.v_zone_slot_summary to authenticated;

-- >>> 20261117122431_reference_data.sql
-- Reference data needed in every environment (local and hosted).
-- Dimensions are data, not code: admins can edit them from the Brigade Types page.
insert into public.brigade_types (name, description, length_m, width_m, height_m, max_weight_kg, is_default)
values ('Standard Brigade', 'Default storage unit, 1.2 m cube', 1.2, 1.2, 1.2, 1000, true)
on conflict (name) do nothing;

-- >>> 20261117122704_lock_trigger_functions.sql
-- Trigger functions are never meant to be called through the API (/rest/v1/rpc/...).
-- Postgres refuses to run them outside a trigger anyway; this removes the exposure
-- flagged by the Supabase security advisor. Triggers keep firing: EXECUTE is only
-- checked when a trigger is created, not when it fires.
do $$
declare f text;
begin
  foreach f in array array[
    'set_updated_at()', 'slot_sync_warehouse()', 'applicant_sync_warehouse()', 'zone_default_code()',
    'handle_new_user()', 'handle_user_app_metadata()', 'profiles_guard()', 'audit_row_change()'
  ] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
  end loop;
end $$;

-- >>> 20261117171857_phase2_enums.sql
-- =====================================================================
-- Phase 2 enums. Kept in their own migration: a value added to an existing
-- enum (slot_status RESERVED) cannot be used in the transaction that adds it.
-- =====================================================================
alter type public.slot_status add value if not exists 'RESERVED' before 'OCCUPIED';

create type public.client_status    as enum ('ACTIVE', 'ON_HOLD', 'INACTIVE');
create type public.pick_rule        as enum ('FEFO', 'FIFO');
create type public.contract_status  as enum ('DRAFT', 'ACTIVE', 'EXPIRED', 'TERMINATED');
create type public.company_kind     as enum ('SENDER', 'RECEIVER', 'BOTH');
create type public.booking_status   as enum ('REQUESTED', 'APPROVED', 'REJECTED', 'CANCELLED', 'COMPLETED');
create type public.gate_direction   as enum ('INWARD', 'OUTWARD');
create type public.gate_status      as enum ('AT_GATE', 'UNLOADING', 'RECEIVED', 'LOADING', 'DISPATCHED', 'CANCELLED');
create type public.line_condition   as enum ('GOOD', 'DAMAGED', 'SHORT');
create type public.stock_condition  as enum ('GOOD', 'DAMAGED');
create type public.document_status  as enum ('CONFIRMED', 'CANCELLED');
create type public.movement_type    as enum ('IN', 'OUT', 'TRANSFER', 'ADJUSTMENT');
create type public.labour_activity  as enum ('UNLOADING', 'SORTING', 'STACKING', 'LABELLING', 'LOADING');
create type public.dispatch_status  as enum ('REQUESTED', 'APPROVED', 'REJECTED', 'PICKING', 'DISPATCHED', 'CANCELLED');

-- >>> 20261117171940_phase2_masters.sql
-- =====================================================================
-- Phase 2 masters: GST states, settings, document numbering, clients,
-- client logins, contracts, sender/receiver companies, client-aware RLS helpers.
-- =====================================================================

-- ---------- Reference data ----------
create table public.gst_states (
  code  text primary key check (code ~ '^[0-9]{2}$'),
  name  text not null
);
insert into public.gst_states (code, name) values
  ('01','Jammu and Kashmir'),('02','Himachal Pradesh'),('03','Punjab'),('04','Chandigarh'),
  ('05','Uttarakhand'),('06','Haryana'),('07','Delhi'),('08','Rajasthan'),('09','Uttar Pradesh'),
  ('10','Bihar'),('11','Sikkim'),('12','Arunachal Pradesh'),('13','Nagaland'),('14','Manipur'),
  ('15','Mizoram'),('16','Tripura'),('17','Meghalaya'),('18','Assam'),('19','West Bengal'),
  ('20','Jharkhand'),('21','Odisha'),('22','Chhattisgarh'),('23','Madhya Pradesh'),('24','Gujarat'),
  ('25','Daman and Diu'),('26','Dadra and Nagar Haveli and Daman and Diu'),('27','Maharashtra'),
  ('28','Andhra Pradesh (before division)'),('29','Karnataka'),('30','Goa'),('31','Lakshadweep'),
  ('32','Kerala'),('33','Tamil Nadu'),('34','Puducherry'),('35','Andaman and Nicobar Islands'),
  ('36','Telangana'),('37','Andhra Pradesh'),('38','Ladakh'),('97','Other Territory'),
  ('99','Centre Jurisdiction');

-- Tunables live in a table, not in code.
create table public.app_settings (
  key          text primary key,
  value        jsonb not null,
  description  text,
  updated_at   timestamptz not null default now()
);
insert into public.app_settings (key, value, description) values
  ('expiry_alert_days', '30', 'Default look-ahead in days for stock expiry alerts');

-- Document types and their number prefixes (editable by admin).
-- A number is  <prefix>/<warehouse code>/<financial year>/<4-digit serial>  and must fit in 16
-- characters, so with 2-letter prefixes warehouse codes of up to 3 characters (W1 ... W99) work.
create table public.doc_types (
  code    text primary key,
  prefix  text not null check (prefix ~ '^[A-Z]{1,4}$'),
  name    text not null
);
insert into public.doc_types (code, prefix, name) values
  ('GRN', 'GR',  'Inward receipt (goods received note)'),
  ('DC',  'DC',  'Delivery challan'),
  ('GP',  'GP',  'Gate pass'),
  ('DR',  'DR',  'Dispatch request'),
  ('BK',  'BK',  'Space booking');

-- ---------- Small pure helpers ----------
create or replace function public.today_ist()
returns date language sql stable set search_path = ''
as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

-- Indian financial year (April-March) as 4 digits, e.g. 2026-11-17 -> '2627'
create or replace function public.financial_year_label(p_date date)
returns text language sql immutable set search_path = ''
as $$
  select lpad((y % 100)::text, 2, '0') || lpad(((y + 1) % 100)::text, 2, '0')
  from (select case when extract(month from p_date) >= 4 then extract(year from p_date)::int
                    else extract(year from p_date)::int - 1 end as y) t
$$;

-- GSTIN: 2-digit state + 10-char PAN + entity + 'Z' + mod-36 check character.
create or replace function public.is_valid_gstin(p text)
returns boolean language plpgsql immutable set search_path = ''
as $$
declare
  chars constant text := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  s int := 0; v int; prod int; i int;
begin
  if p is null or p !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' then
    return false;
  end if;
  for i in 1..14 loop
    v := strpos(chars, substr(p, i, 1)) - 1;
    prod := v * (case when i % 2 = 1 then 1 else 2 end);
    s := s + (prod / 36) + (prod % 36);
  end loop;
  return substr(chars, ((36 - (s % 36)) % 36) + 1, 1) = substr(p, 15, 1);
end;
$$;

-- ---------- Document numbering ----------
-- One locked counter row per warehouse / document type / financial year.
-- The counter is incremented inside the caller's transaction, so a rolled-back
-- document never consumes a number and concurrent callers queue on the row lock.
create table public.doc_counters (
  warehouse_id  uuid not null references public.warehouses(id),
  doc_type      text not null references public.doc_types(code),
  fin_year      text not null check (fin_year ~ '^[0-9]{4}$'),
  last_no       integer not null default 0 check (last_no >= 0),
  updated_at    timestamptz not null default now(),
  primary key (warehouse_id, doc_type, fin_year)
);

create or replace function public.next_doc_number(p_warehouse_id uuid, p_doc_type text, p_date date default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_fy     text := public.financial_year_label(coalesce(p_date, public.today_ist()));
  v_prefix text;
  v_wh     text;
  v_no     integer;
  v_out    text;
begin
  select prefix into v_prefix from public.doc_types where code = p_doc_type;
  if v_prefix is null then
    raise exception 'Unknown document type %', p_doc_type using errcode = 'P0002';
  end if;
  select code into v_wh from public.warehouses where id = p_warehouse_id;
  if v_wh is null then
    raise exception 'Warehouse not found' using errcode = 'P0002';
  end if;

  insert into public.doc_counters (warehouse_id, doc_type, fin_year, last_no)
  values (p_warehouse_id, p_doc_type, v_fy, 1)
  on conflict (warehouse_id, doc_type, fin_year)
  do update set last_no = public.doc_counters.last_no + 1, updated_at = now()
  returning last_no into v_no;

  v_out := v_prefix || '/' || v_wh || '/' || v_fy || '/' || lpad(v_no::text, 4, '0');
  if length(v_out) > 16 then
    raise exception 'Document number % is longer than 16 characters; shorten the warehouse code or prefix', v_out
      using errcode = 'WMS10';
  end if;
  return v_out;
end;
$$;

-- Generic BEFORE INSERT trigger: fills the number column named in TG_ARGV[1]
-- with the next number of document type TG_ARGV[0].
create or replace function public.assign_doc_number()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare v_col text := tg_argv[1];
begin
  if (to_jsonb(new) ->> v_col) is null then
    new := jsonb_populate_record(new, jsonb_build_object(v_col, public.next_doc_number(new.warehouse_id, tg_argv[0])));
  end if;
  return new;
end;
$$;

-- ---------- clients ----------
create sequence public.client_code_seq;

create table public.clients (
  id                 uuid primary key default gen_random_uuid(),
  code               text not null unique
                       default ('C' || lpad(nextval('public.client_code_seq')::text, 3, '0'))
                       check (code ~ '^[A-Z0-9]{1,10}$'),
  company_name       text not null check (length(trim(company_name)) > 0),
  gstin              text check (gstin is null or public.is_valid_gstin(gstin)),
  pan                text check (pan is null or pan ~ '^[A-Z]{5}[0-9]{4}[A-Z]$'),
  address_line1      text,
  address_line2      text,
  city               text,
  district           text,
  state              text,
  state_code         text references public.gst_states(code),
  pincode            text check (pincode is null or pincode ~ '^[1-9][0-9]{5}$'),
  contact_name       text,
  phone              text,
  email              text,
  credit_limit_paise bigint not null default 0 check (credit_limit_paise >= 0),
  pick_rule          public.pick_rule not null default 'FEFO',
  status             public.client_status not null default 'ACTIVE',
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  deleted_at         timestamptz,
  constraint clients_gstin_pan check (gstin is null or pan is null or substr(gstin, 3, 10) = pan),
  constraint clients_gstin_state check (gstin is null or state_code = substr(gstin, 1, 2))
);
alter sequence public.client_code_seq owned by public.clients.code;
create unique index clients_gstin_uq on public.clients (gstin) where gstin is not null and deleted_at is null;

-- Upper-cases GSTIN/PAN and derives state code, state name and PAN from the GSTIN.
create or replace function public.normalise_gst_party()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.gstin := nullif(upper(trim(new.gstin)), '');
  new.pan := nullif(upper(trim(new.pan)), '');
  if new.gstin is not null then
    new.state_code := substr(new.gstin, 1, 2);
    new.pan := coalesce(new.pan, substr(new.gstin, 3, 10));
  end if;
  if new.state_code is not null and coalesce(trim(new.state), '') = '' then
    select g.name into new.state from public.gst_states g where g.code = new.state_code;
  end if;
  return new;
end;
$$;
create trigger normalise_gst_party before insert or update on public.clients
  for each row execute function public.normalise_gst_party();

-- ---------- client logins: profiles.client_id ----------
alter table public.profiles add column client_id uuid references public.clients(id);
alter table public.profiles add constraint profiles_client_only_for_client_role
  check (client_id is null or role = 'CLIENT');
create index profiles_client_idx on public.profiles (client_id);

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, full_name, phone, role, warehouse_id, client_id, must_change_password, created_by)
  values (
    new.id,
    coalesce(new.email, ''),
    coalesce(new.raw_user_meta_data ->> 'full_name', split_part(coalesce(new.email, ''), '@', 1)),
    new.raw_user_meta_data ->> 'phone',
    coalesce((new.raw_app_meta_data ->> 'role')::public.app_role, 'CLIENT'),
    nullif(new.raw_app_meta_data ->> 'warehouse_id', '')::uuid,
    nullif(new.raw_app_meta_data ->> 'client_id', '')::uuid,
    coalesce((new.raw_app_meta_data ->> 'must_change_password')::boolean, false),
    nullif(new.raw_app_meta_data ->> 'created_by', '')::uuid
  );
  return new;
end;
$$;

create or replace function public.handle_user_app_metadata()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  n jsonb := coalesce(new.raw_app_meta_data, '{}'::jsonb);
  o jsonb := coalesce(old.raw_app_meta_data, '{}'::jsonb);
begin
  if (n -> 'role') is distinct from (o -> 'role')
     or (n -> 'warehouse_id') is distinct from (o -> 'warehouse_id')
     or (n -> 'client_id') is distinct from (o -> 'client_id')
     or (n -> 'must_change_password') is distinct from (o -> 'must_change_password')
     or (n -> 'created_by') is distinct from (o -> 'created_by') then
    update public.profiles p set
      role = case when (n -> 'role') is distinct from (o -> 'role') and n ? 'role'
                  then (n ->> 'role')::public.app_role else p.role end,
      warehouse_id = case when (n -> 'warehouse_id') is distinct from (o -> 'warehouse_id')
                          then nullif(n ->> 'warehouse_id', '')::uuid else p.warehouse_id end,
      client_id = case when (n -> 'client_id') is distinct from (o -> 'client_id')
                       then nullif(n ->> 'client_id', '')::uuid else p.client_id end,
      must_change_password = case when (n -> 'must_change_password') is distinct from (o -> 'must_change_password')
                                  then coalesce((n ->> 'must_change_password')::boolean, false)
                                  else p.must_change_password end,
      created_by = case when (n -> 'created_by') is distinct from (o -> 'created_by')
                        then nullif(n ->> 'created_by', '')::uuid else p.created_by end
    where p.id = new.id;
  end if;
  return new;
end;
$$;

create or replace function public.profiles_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;

  if new.id is distinct from old.id
     or new.role is distinct from old.role
     or new.email is distinct from old.email
     or new.warehouse_id is distinct from old.warehouse_id
     or new.client_id is distinct from old.client_id
     or new.created_by is distinct from old.created_by
     or new.deleted_at is distinct from old.deleted_at then
    raise exception 'Not allowed to change protected profile fields' using errcode = '42501';
  end if;

  if new.is_active is distinct from old.is_active then
    if not (old.role = 'STAFF' and old.id <> auth.uid() and public.manages_warehouse(old.warehouse_id)) then
      raise exception 'Not allowed to change account status' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

-- ---------- contracts ----------
create table public.contracts (
  id                      uuid primary key default gen_random_uuid(),
  contract_no             text,
  client_id               uuid not null references public.clients(id),
  warehouse_id            uuid not null references public.warehouses(id),
  start_date              date not null,
  end_date                date,
  min_days                integer not null default 0 check (min_days >= 0),
  committed_brigades      integer not null default 0 check (committed_brigades >= 0),
  security_deposit_paise  bigint not null default 0 check (security_deposit_paise >= 0),
  notice_period_days      integer not null default 30 check (notice_period_days >= 0),
  status                  public.contract_status not null default 'DRAFT',
  -- EXTENSION POINT (Phase 3): rate cards. No FK yet because the table does not exist.
  rate_card_id            uuid,
  notes                   text,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  deleted_at              timestamptz,
  constraint contracts_dates check (end_date is null or end_date >= start_date)
);
create unique index contracts_no_uq on public.contracts (contract_no) where contract_no is not null and deleted_at is null;

-- ---------- company_master: sender / receiver companies per client ----------
create table public.company_master (
  id             uuid primary key default gen_random_uuid(),
  client_id      uuid not null references public.clients(id),
  kind           public.company_kind not null default 'BOTH',
  name           text not null check (length(trim(name)) > 0),
  gstin          text check (gstin is null or public.is_valid_gstin(gstin)),
  pan            text check (pan is null or pan ~ '^[A-Z]{5}[0-9]{4}[A-Z]$'),
  address_line1  text,
  address_line2  text,
  city           text,
  district       text,
  state          text,
  state_code     text references public.gst_states(code),
  pincode        text check (pincode is null or pincode ~ '^[1-9][0-9]{5}$'),
  contact_name   text,
  phone          text,
  email          text,
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz,
  constraint company_gstin_state check (gstin is null or state_code = substr(gstin, 1, 2))
);
create trigger normalise_gst_party before insert or update on public.company_master
  for each row execute function public.normalise_gst_party();

-- ---------- Client-aware helpers ----------
create or replace function public.current_client_id()
returns uuid language sql stable security definer set search_path = ''
as $$
  select p.client_id from public.profiles p
  where p.id = auth.uid() and p.role = 'CLIENT' and p.is_active and p.deleted_at is null
$$;

create or replace function public.is_my_client(p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select p_client_id is not null and p_client_id = public.current_client_id() $$;

-- staff now operate (gate, receipts, picking) in their warehouse; same set as can_read_warehouse
create or replace function public.can_operate_warehouse(p_warehouse_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select public.is_admin() or public.manages_warehouse(p_warehouse_id) or public.is_staff_of(p_warehouse_id) $$;

create or replace function public.client_has_active_contract(p_client_id uuid, p_warehouse_id uuid, p_on date default null)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.contracts c
    join public.clients cl on cl.id = c.client_id
    where c.client_id = p_client_id and c.warehouse_id = p_warehouse_id and c.deleted_at is null
      and c.status = 'ACTIVE' and cl.status = 'ACTIVE' and cl.deleted_at is null
      and c.start_date <= coalesce(p_on, public.today_ist())
      and (c.end_date is null or c.end_date >= coalesce(p_on, public.today_ist()))
  )
$$;

-- a client login may see warehouses it has any (non-deleted) contract with
create or replace function public.client_sees_warehouse(p_warehouse_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.contracts c
    where c.client_id = public.current_client_id() and c.warehouse_id = p_warehouse_id and c.deleted_at is null
  )
$$;

-- admins and managers see every client (managers onboard them); staff see clients
-- contracted to their warehouse; a client login sees itself.
create or replace function public.can_see_client(p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_admin()
      or public.current_app_role() = 'WAREHOUSE_MANAGER'
      or public.is_my_client(p_client_id)
      or exists (
           select 1 from public.contracts c
           where c.client_id = p_client_id and c.deleted_at is null and public.can_read_warehouse(c.warehouse_id)
         )
$$;

-- used by invoker guard triggers, which cannot see every company through RLS
create or replace function public.company_belongs_to_client(p_company_id uuid, p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.company_master c
                 where c.id = p_company_id and c.client_id = p_client_id and c.deleted_at is null)
$$;

-- warehouse operators of the row's warehouse, or the owning client
create or replace function public.can_view_row(p_warehouse_id uuid, p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select public.can_read_warehouse(p_warehouse_id) or public.is_my_client(p_client_id) $$;

-- ---------- RLS ----------
alter table public.gst_states      enable row level security;
alter table public.app_settings    enable row level security;
alter table public.doc_types       enable row level security;
alter table public.doc_counters    enable row level security;
alter table public.clients         enable row level security;
alter table public.contracts       enable row level security;
alter table public.company_master  enable row level security;

create policy gst_states_select on public.gst_states for select to authenticated using (true);

create policy app_settings_select on public.app_settings for select to authenticated
  using (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF'));
create policy app_settings_update on public.app_settings for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy doc_types_select on public.doc_types for select to authenticated
  using (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF'));
create policy doc_types_update on public.doc_types for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy doc_counters_select on public.doc_counters for select to authenticated using (public.is_admin());

create policy clients_select on public.clients for select to authenticated using (public.can_see_client(id));
create policy clients_insert on public.clients for insert to authenticated
  with check (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER'));
create policy clients_update on public.clients for update to authenticated
  using (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER'))
  with check (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER'));
create policy clients_delete on public.clients for delete to authenticated using (public.is_admin());

create policy contracts_select on public.contracts for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy contracts_insert on public.contracts for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id));
create policy contracts_update on public.contracts for update to authenticated
  using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy contracts_delete on public.contracts for delete to authenticated using (public.is_admin());

create policy company_master_select on public.company_master for select to authenticated
  using (public.can_see_client(client_id));
create policy company_master_insert on public.company_master for insert to authenticated
  with check (
    public.is_my_client(client_id)
    or (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF') and public.can_see_client(client_id))
  );
create policy company_master_update on public.company_master for update to authenticated
  using (
    public.is_my_client(client_id)
    or (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF') and public.can_see_client(client_id))
  )
  with check (
    public.is_my_client(client_id)
    or (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF') and public.can_see_client(client_id))
  );
create policy company_master_delete on public.company_master for delete to authenticated using (public.is_admin());

-- clients may read the warehouses they have a contract with (names/addresses on their documents)
create policy warehouses_select_client on public.warehouses for select to authenticated
  using (public.client_sees_warehouse(id));

-- ---------- Indexes ----------
create index clients_status_idx         on public.clients (status);
create index contracts_client_idx       on public.contracts (client_id);
create index contracts_warehouse_idx    on public.contracts (warehouse_id);
create index contracts_status_idx       on public.contracts (status);
create index company_master_client_idx  on public.company_master (client_id);

-- ---------- updated_at ----------
create trigger set_updated_at before update on public.clients        for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.contracts      for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.company_master for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.app_settings   for each row execute function public.set_updated_at();

-- >>> 20261117172012_phase2_booking.sql
-- =====================================================================
-- Phase 2: space booking and slot reservation.
-- =====================================================================

-- Does a zone (type + temperature band) satisfy a requirement?
--   r_set        exact set-point the goods need (must lie inside the zone band)
--   r_min/r_max  band the goods need (zone band must cover it)
--   r_type       storage type the goods need (must equal the zone type)
create or replace function public.zone_matches_temp(
  z_type public.storage_type, z_min numeric, z_max numeric,
  r_type public.storage_type, r_set numeric, r_min numeric, r_max numeric
)
returns boolean
language sql immutable set search_path = ''
as $$
  select (r_type is null or z_type = r_type)
     and case
           when r_set is not null then z_min is not null and z_max is not null and r_set between z_min and z_max
           when r_min is not null and r_max is not null then z_min is not null and z_max is not null
                                                          and z_min <= r_min and z_max >= r_max
           else true
         end
$$;

-- ---------- space_bookings ----------
create table public.space_bookings (
  id                  uuid primary key default gen_random_uuid(),
  booking_no          text unique,
  client_id           uuid not null references public.clients(id),
  warehouse_id        uuid not null references public.warehouses(id),
  storage_type        public.storage_type not null,
  temp_setpoint_c     numeric(5,2),
  temp_min            numeric(5,2),
  temp_max            numeric(5,2),
  brigade_type_id     uuid references public.brigade_types(id),
  brigades_requested  integer not null check (brigades_requested > 0),
  from_date           date not null,
  expected_days       integer not null check (expected_days > 0),
  status              public.booking_status not null default 'REQUESTED',
  reserved_count      integer not null default 0 check (reserved_count >= 0),
  remarks             text,
  requested_by        uuid default auth.uid(),
  decided_by          uuid,
  decided_at          timestamptz,
  decision_note       text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  deleted_at          timestamptz,
  constraint booking_temperature check (
    case
      when storage_type = 'DRY' then temp_setpoint_c is null and temp_min is null and temp_max is null
      when storage_type in ('CHILLED', 'FROZEN', 'DEEP_FREEZE')
        then temp_setpoint_c is not null or (temp_min is not null and temp_max is not null)
      else true
    end
    and (temp_min is null) = (temp_max is null)
    and (temp_min is null or temp_min <= temp_max)
  )
);
create index space_bookings_client_idx    on public.space_bookings (client_id);
create index space_bookings_warehouse_idx on public.space_bookings (warehouse_id);
create index space_bookings_status_idx    on public.space_bookings (status);

-- ---------- slot reservation columns ----------
alter table public.brigade_slots
  add column reserved_client_id uuid references public.clients(id),
  add column booking_id uuid references public.space_bookings(id);
create index brigade_slots_reserved_client_idx on public.brigade_slots (reserved_client_id);
create index brigade_slots_booking_idx on public.brigade_slots (booking_id);

-- API users (role authenticated) may only toggle FREE <-> BLOCKED. RESERVED and
-- OCCUPIED are driven by the booking and stock functions (which run as owner).
create or replace function public.brigade_slots_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.status not in ('FREE', 'BLOCKED') or new.reserved_client_id is not null or new.booking_id is not null then
      raise exception 'New slots must be FREE or BLOCKED' using errcode = '42501';
    end if;
    return new;
  end if;
  if new.reserved_client_id is distinct from old.reserved_client_id or new.booking_id is distinct from old.booking_id then
    raise exception 'Slot reservations change only through bookings' using errcode = '42501';
  end if;
  if new.status is distinct from old.status
     and (old.status not in ('FREE', 'BLOCKED') or new.status not in ('FREE', 'BLOCKED')) then
    raise exception 'Reserved or occupied slots change status only through bookings and stock documents'
      using errcode = '42501';
  end if;
  if old.status in ('RESERVED', 'OCCUPIED')
     and (new.zone_id is distinct from old.zone_id
          or new.brigade_type_id is distinct from old.brigade_type_id
          or new.deleted_at is distinct from old.deleted_at) then
    raise exception 'Reserved or occupied slots cannot be moved or removed' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger a_brigade_slots_guard before insert or update on public.brigade_slots
  for each row execute function public.brigade_slots_guard();

-- Booking inserts from the API always start as REQUESTED by the caller.
create or replace function public.space_bookings_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  new.status := 'REQUESTED';
  new.reserved_count := 0;
  new.decided_by := null;
  new.decided_at := null;
  new.decision_note := null;
  new.booking_no := null;
  new.requested_by := auth.uid();
  if not public.client_has_active_contract(new.client_id, new.warehouse_id, new.from_date) then
    raise exception 'Client has no active contract with this warehouse on %', new.from_date using errcode = 'WMS14';
  end if;
  return new;
end;
$$;
create trigger a_space_bookings_guard before insert on public.space_bookings
  for each row execute function public.space_bookings_guard();
create trigger b_space_bookings_number before insert on public.space_bookings
  for each row execute function public.assign_doc_number('BK', 'booking_no');
create trigger set_updated_at before update on public.space_bookings
  for each row execute function public.set_updated_at();

alter table public.space_bookings enable row level security;
create policy space_bookings_select on public.space_bookings for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy space_bookings_insert on public.space_bookings for insert to authenticated
  with check (
    public.can_write_warehouse(warehouse_id)
    or (public.is_my_client(client_id) and public.client_sees_warehouse(warehouse_id))
  );
-- no update/delete policies: decisions go through the functions below

-- ---------- availability ----------
create or replace function public.check_space_availability(
  p_warehouse_id     uuid,
  p_storage_type     public.storage_type,
  p_setpoint         numeric default null,
  p_temp_min         numeric default null,
  p_temp_max         numeric default null,
  p_brigade_type_id  uuid default null
)
returns table (
  zone_id uuid, zone_code text, zone_name text, storage_type public.storage_type,
  temp_min numeric, temp_max numeric, free_slots integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (public.can_read_warehouse(p_warehouse_id) or public.client_sees_warehouse(p_warehouse_id)) then
    raise exception 'Not allowed to check this warehouse' using errcode = '42501';
  end if;
  return query
    select z.id, z.code, z.name, z.storage_type, z.temp_min, z.temp_max,
           (count(s.id) filter (where s.status = 'FREE'
                                  and (p_brigade_type_id is null or s.brigade_type_id = p_brigade_type_id)))::integer
    from public.zones z
    left join public.brigade_slots s on s.zone_id = z.id and s.deleted_at is null
    where z.warehouse_id = p_warehouse_id and z.deleted_at is null and z.is_active
      and public.zone_matches_temp(z.storage_type, z.temp_min, z.temp_max, p_storage_type, p_setpoint, p_temp_min, p_temp_max)
    group by z.id, z.code, z.name, z.storage_type, z.temp_min, z.temp_max
    order by z.code;
end;
$$;

-- ---------- decisions ----------
create or replace function public.approve_booking(p_booking_id uuid, p_note text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  b      public.space_bookings;
  v_ids  uuid[];
  v_n    integer;
begin
  select * into b from public.space_bookings where id = p_booking_id and deleted_at is null for update;
  if not found then
    raise exception 'Booking not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(b.warehouse_id) then
    raise exception 'Only a manager of this warehouse can approve bookings' using errcode = '42501';
  end if;
  if b.status <> 'REQUESTED' then
    raise exception 'Booking is already %', b.status using errcode = 'WMS03';
  end if;

  select array_agg(t.id) into v_ids from (
    select s.id
    from public.brigade_slots s
    join public.zones z on z.id = s.zone_id
    where s.warehouse_id = b.warehouse_id and s.status = 'FREE' and s.deleted_at is null
      and z.deleted_at is null and z.is_active
      and (b.brigade_type_id is null or s.brigade_type_id = b.brigade_type_id)
      and public.zone_matches_temp(z.storage_type, z.temp_min, z.temp_max,
                                   b.storage_type, b.temp_setpoint_c, b.temp_min, b.temp_max)
    order by z.code, s.aisle, s.rack, s.level, s.position
    limit b.brigades_requested
    for update of s skip locked
  ) t;

  v_n := coalesce(array_length(v_ids, 1), 0);
  if v_n < b.brigades_requested then
    raise exception 'Not enough free slots: % requested, % available', b.brigades_requested, v_n
      using errcode = 'WMS05';
  end if;

  update public.brigade_slots
     set status = 'RESERVED', reserved_client_id = b.client_id, booking_id = b.id
   where id = any (v_ids);
  update public.space_bookings
     set status = 'APPROVED', reserved_count = v_n, decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = b.id;
  return v_n;
end;
$$;

create or replace function public.reject_booking(p_booking_id uuid, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare b public.space_bookings;
begin
  select * into b from public.space_bookings where id = p_booking_id and deleted_at is null for update;
  if not found then
    raise exception 'Booking not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(b.warehouse_id) then
    raise exception 'Only a manager of this warehouse can reject bookings' using errcode = '42501';
  end if;
  if b.status <> 'REQUESTED' then
    raise exception 'Booking is already %', b.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_note), '') = '' then
    raise exception 'A reason is required' using errcode = 'WMS08';
  end if;
  update public.space_bookings
     set status = 'REJECTED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = b.id;
end;
$$;

-- The client may withdraw its own request; a manager may also cancel an approved
-- booking. Reserved (still empty) slots go back to FREE.
create or replace function public.cancel_booking(p_booking_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare b public.space_bookings;
begin
  select * into b from public.space_bookings where id = p_booking_id and deleted_at is null for update;
  if not found then
    raise exception 'Booking not found' using errcode = 'P0002';
  end if;
  if not (public.can_write_warehouse(b.warehouse_id)
          or (public.is_my_client(b.client_id) and b.status = 'REQUESTED')) then
    raise exception 'Not allowed to cancel this booking' using errcode = '42501';
  end if;
  if b.status not in ('REQUESTED', 'APPROVED') then
    raise exception 'Booking is already %', b.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A reason is required' using errcode = 'WMS08';
  end if;
  update public.brigade_slots
     set status = case when status = 'RESERVED' then 'FREE'::public.slot_status else status end,
         reserved_client_id = null, booking_id = null
   where booking_id = b.id;
  update public.space_bookings
     set status = 'CANCELLED', decided_by = auth.uid(), decided_at = now(), decision_note = p_reason
   where id = b.id;
end;
$$;

-- >>> 20261117172042_phase2_gate.sql
-- =====================================================================
-- Phase 2: lorry / gate entries (both directions), load lines, photo storage.
-- =====================================================================

create table public.gate_entries (
  id                     uuid primary key default gen_random_uuid(),
  gate_pass_no           text unique,
  warehouse_id           uuid not null references public.warehouses(id),
  direction              public.gate_direction not null,
  status                 public.gate_status not null default 'AT_GATE',
  client_id              uuid not null references public.clients(id),
  company_id             uuid references public.company_master(id),   -- from company (inward) / to company (outward)
  lorry_number           text not null check (lorry_number ~ '^[A-Z0-9]{4,12}$'),
  lorry_type             text,
  capacity_tonnes        numeric(8,2) check (capacity_tonnes is null or capacity_tonnes > 0),
  driver_name            text,
  driver_phone           text,
  driver_licence_no      text,
  transporter_name       text,
  lr_number              text,
  invoice_number         text,
  eway_bill_number       text check (eway_bill_number is null or eway_bill_number ~ '^[0-9]{12}$'),
  eway_valid_until       timestamptz,
  seal_number_arrival    text,
  seal_number_departure  text,
  gate_in_at             timestamptz not null default now(),
  unloading_start_at     timestamptz,
  unloading_end_at       timestamptz,
  loading_start_at       timestamptz,
  loading_end_at         timestamptz,
  gate_out_at            timestamptz,
  lorry_temp_c           numeric(5,2),
  photos                 text[] not null default '{}',   -- storage paths in bucket gate-photos
  dispatch_request_id    uuid,                           -- outward: set by confirm_delivery_challan
  remarks                text,
  cancel_reason          text,
  cancelled_by           uuid,
  cancelled_at           timestamptz,
  created_by             uuid default auth.uid(),
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  deleted_at             timestamptz
);
create index gate_entries_warehouse_idx on public.gate_entries (warehouse_id);
create index gate_entries_client_idx    on public.gate_entries (client_id);
create index gate_entries_status_idx    on public.gate_entries (status);
create index gate_entries_direction_idx on public.gate_entries (direction);

create table public.gate_entry_lines (
  id               uuid primary key default gen_random_uuid(),
  gate_entry_id    uuid not null references public.gate_entries(id),
  warehouse_id     uuid not null references public.warehouses(id),   -- copied from gate entry
  client_id        uuid not null references public.clients(id),      -- copied from gate entry
  line_no          integer not null,
  item_name        text not null check (length(trim(item_name)) > 0),
  sku              text,
  batch_no         text,
  mfg_date         date,
  expiry_date      date,
  packages         integer not null default 0 check (packages >= 0),
  unit             text not null default 'BOX',
  declared_qty     numeric(14,3) not null check (declared_qty > 0),
  weight_kg        numeric(12,3) not null default 0 check (weight_kg >= 0),
  storage_type     public.storage_type,
  required_temp_c  numeric(5,2),
  counted_qty      numeric(14,3) check (counted_qty is null or counted_qty >= 0),
  accepted_qty     numeric(14,3) check (accepted_qty is null or accepted_qty >= 0),
  short_qty        numeric(14,3) not null default 0 check (short_qty >= 0),
  damaged_qty      numeric(14,3) not null default 0 check (damaged_qty >= 0),
  condition        public.line_condition,
  remarks          text,
  photo_path       text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz,
  constraint gate_line_requirement check (storage_type is not null or required_temp_c is not null),
  constraint gate_line_dates check (mfg_date is null or expiry_date is null or expiry_date >= mfg_date),
  constraint gate_line_no_uq unique (gate_entry_id, line_no)
);
create index gate_entry_lines_entry_idx     on public.gate_entry_lines (gate_entry_id);
create index gate_entry_lines_warehouse_idx on public.gate_entry_lines (warehouse_id);
create index gate_entry_lines_client_idx    on public.gate_entry_lines (client_id);

-- ---------- triggers ----------
create or replace function public.gate_entries_normalise()
returns trigger language plpgsql set search_path = ''
as $$
begin
  new.lorry_number := upper(regexp_replace(coalesce(new.lorry_number, ''), '[^A-Za-z0-9]', '', 'g'));
  new.eway_bill_number := nullif(regexp_replace(coalesce(new.eway_bill_number, ''), '\s', '', 'g'), '');
  return new;
end;
$$;

-- Status workflow for API users. RECEIVED / DISPATCHED are only set by the
-- confirm functions; cancelling needs a manager and a reason.
create or replace function public.gate_entries_guard()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'AT_GATE';
    new.dispatch_request_id := null;
    new.cancel_reason := null; new.cancelled_by := null; new.cancelled_at := null;
    new.gate_pass_no := null;
    new.created_by := auth.uid();
    if not public.client_has_active_contract(new.client_id, new.warehouse_id, public.today_ist()) then
      raise exception 'Client has no active contract with this warehouse' using errcode = 'WMS14';
    end if;
  else
    if new.warehouse_id is distinct from old.warehouse_id or new.direction is distinct from old.direction
       or new.client_id is distinct from old.client_id or new.gate_pass_no is distinct from old.gate_pass_no
       or new.dispatch_request_id is distinct from old.dispatch_request_id
       or new.created_by is distinct from old.created_by then
      raise exception 'Warehouse, direction, client and gate pass number cannot change' using errcode = '42501';
    end if;
    if old.status = 'CANCELLED' then
      raise exception 'A cancelled gate entry cannot be edited' using errcode = 'WMS03';
    end if;
    if new.status is distinct from old.status then
      if new.status = 'CANCELLED' then
        if not public.can_write_warehouse(old.warehouse_id) then
          raise exception 'Only a manager can cancel a gate entry' using errcode = '42501';
        end if;
        if coalesce(trim(new.cancel_reason), '') = '' then
          raise exception 'A cancellation reason is required' using errcode = 'WMS08';
        end if;
        if old.status in ('RECEIVED', 'DISPATCHED') then
          raise exception 'Cancel the receipt or challan instead' using errcode = 'WMS03';
        end if;
        new.cancelled_by := auth.uid();
        new.cancelled_at := now();
      elsif old.direction = 'INWARD' and old.status = 'AT_GATE' and new.status = 'UNLOADING' then
        new.unloading_start_at := coalesce(new.unloading_start_at, now());
      elsif old.direction = 'OUTWARD' and old.status = 'AT_GATE' and new.status = 'LOADING' then
        new.loading_start_at := coalesce(new.loading_start_at, now());
      else
        raise exception 'Gate entry cannot move from % to %', old.status, new.status using errcode = 'WMS03';
      end if;
    elsif new.cancel_reason is distinct from old.cancel_reason
       or new.cancelled_by is distinct from old.cancelled_by
       or new.cancelled_at is distinct from old.cancelled_at then
      raise exception 'Cancellation fields change only when cancelling' using errcode = '42501';
    end if;
  end if;

  if new.company_id is not null and (tg_op = 'INSERT' or new.company_id is distinct from old.company_id) then
    if not public.company_belongs_to_client(new.company_id, new.client_id) then
      raise exception 'Company does not belong to this client' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;

create trigger a_gate_entries_normalise before insert or update on public.gate_entries
  for each row execute function public.gate_entries_normalise();
create trigger b_gate_entries_guard before insert or update on public.gate_entries
  for each row execute function public.gate_entries_guard();
create trigger c_gate_entries_number before insert on public.gate_entries
  for each row execute function public.assign_doc_number('GP', 'gate_pass_no');
create trigger set_updated_at before update on public.gate_entries
  for each row execute function public.set_updated_at();

-- lines: copy warehouse/client from the entry, number lines, and only allow
-- edits while an INWARD entry is still at the gate or unloading.
create or replace function public.gate_entry_lines_sync()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare g public.gate_entries;
begin
  select * into g from public.gate_entries where id = new.gate_entry_id;
  if not found then
    raise exception 'Gate entry not found' using errcode = '23503';
  end if;
  new.warehouse_id := g.warehouse_id;
  new.client_id := g.client_id;
  if tg_op = 'INSERT' and new.line_no is null then
    select coalesce(max(line_no), 0) + 1 into new.line_no
    from public.gate_entry_lines where gate_entry_id = new.gate_entry_id;
  end if;
  return new;
end;
$$;

create or replace function public.gate_entry_lines_guard()
returns trigger language plpgsql set search_path = ''
as $$
declare v_status public.gate_status; v_dir public.gate_direction;
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.gate_entry_id is distinct from old.gate_entry_id then
    raise exception 'A line cannot move to another gate entry' using errcode = '42501';
  end if;
  select g.status, g.direction into v_status, v_dir from public.gate_entries g where g.id = new.gate_entry_id;
  if v_dir <> 'INWARD' or v_status not in ('AT_GATE', 'UNLOADING') then
    raise exception 'Load lines can only change while an inward lorry is at the gate or unloading' using errcode = 'WMS03';
  end if;
  return new;
end;
$$;

create trigger a_gate_entry_lines_sync before insert or update on public.gate_entry_lines
  for each row execute function public.gate_entry_lines_sync();
create trigger b_gate_entry_lines_guard before insert or update on public.gate_entry_lines
  for each row execute function public.gate_entry_lines_guard();
create trigger set_updated_at before update on public.gate_entry_lines
  for each row execute function public.set_updated_at();

-- ---------- RLS ----------
alter table public.gate_entries     enable row level security;
alter table public.gate_entry_lines enable row level security;

create policy gate_entries_select on public.gate_entries for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy gate_entries_insert on public.gate_entries for insert to authenticated
  with check (public.can_operate_warehouse(warehouse_id));
create policy gate_entries_update on public.gate_entries for update to authenticated
  using (public.can_operate_warehouse(warehouse_id)) with check (public.can_operate_warehouse(warehouse_id));

create policy gate_entry_lines_select on public.gate_entry_lines for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy gate_entry_lines_insert on public.gate_entry_lines for insert to authenticated
  with check (public.can_operate_warehouse(warehouse_id));
create policy gate_entry_lines_update on public.gate_entry_lines for update to authenticated
  using (public.can_operate_warehouse(warehouse_id)) with check (public.can_operate_warehouse(warehouse_id));

-- ---------- Storage: private buckets, first path segment = warehouse id ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('gate-photos', 'gate-photos', false, 10485760, array['image/jpeg', 'image/png', 'image/webp']),
  ('signatures',  'signatures',  false, 1048576,  array['image/png'])
on conflict (id) do nothing;

create or replace function public.path_warehouse_id(p_name text)
returns uuid language sql immutable set search_path = ''
as $$
  select case when split_part(p_name, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then split_part(p_name, '/', 1)::uuid end
$$;

create policy wms_gate_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'gate-photos' and public.can_operate_warehouse(public.path_warehouse_id(name)));
create policy wms_gate_photos_select on storage.objects for select to authenticated
  using (bucket_id = 'gate-photos' and public.can_read_warehouse(public.path_warehouse_id(name)));
create policy wms_signatures_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'signatures' and public.can_operate_warehouse(public.path_warehouse_id(name)));
-- signature read policy for clients is added with delivery_challans (dispatch migration)

-- >>> 20261117172135_phase2_stock_inward.sql
-- =====================================================================
-- Phase 2: inward receipts, stock, stock ledger, slot allocations, labour facts.
-- Stock is never written directly by API users: only the SECURITY DEFINER
-- functions below (and in the dispatch migration) change it.
-- Error codes:  WMS01 temperature mismatch   WMS02 over capacity
--               WMS03 wrong document state   WMS04 insufficient stock
--               WMS06 quantities don't add up WMS07 slot not usable
--               WMS08 reason required        WMS09 cannot reverse
-- =====================================================================

create table public.inward_receipts (
  id              uuid primary key default gen_random_uuid(),
  receipt_no      text not null unique,
  warehouse_id    uuid not null references public.warehouses(id),
  client_id       uuid not null references public.clients(id),
  gate_entry_id   uuid not null unique references public.gate_entries(id),
  company_id      uuid references public.company_master(id),
  received_at     timestamptz not null default now(),
  status          public.document_status not null default 'CONFIRMED',
  remarks         text,
  confirmed_by    uuid default auth.uid(),
  cancel_reason   text,
  cancelled_by    uuid,
  cancelled_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz
);
create index inward_receipts_warehouse_idx on public.inward_receipts (warehouse_id);
create index inward_receipts_client_idx    on public.inward_receipts (client_id);
create index inward_receipts_status_idx    on public.inward_receipts (status);

create table public.inward_receipt_lines (
  id                  uuid primary key default gen_random_uuid(),
  receipt_id          uuid not null references public.inward_receipts(id),
  warehouse_id        uuid not null references public.warehouses(id),
  client_id           uuid not null references public.clients(id),
  gate_entry_line_id  uuid not null references public.gate_entry_lines(id),
  line_no             integer not null,
  item_name           text not null,
  sku                 text,
  batch_no            text,
  mfg_date            date,
  expiry_date         date,
  unit                text not null,
  packages            integer not null default 0,
  declared_qty        numeric(14,3) not null,
  accepted_qty        numeric(14,3) not null default 0,
  short_qty           numeric(14,3) not null default 0,
  damaged_qty         numeric(14,3) not null default 0,
  weight_kg           numeric(12,3) not null default 0,
  storage_type        public.storage_type,
  required_temp_c     numeric(5,2),
  condition           public.line_condition not null,
  remarks             text,
  slot_codes          text[] not null default '{}',
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  deleted_at          timestamptz
);
create index inward_receipt_lines_receipt_idx on public.inward_receipt_lines (receipt_id);
create index inward_receipt_lines_client_idx  on public.inward_receipt_lines (client_id);

create table public.stock_items (
  id                 uuid primary key default gen_random_uuid(),
  client_id          uuid not null references public.clients(id),
  warehouse_id       uuid not null references public.warehouses(id),
  zone_id            uuid not null references public.zones(id),
  slot_id            uuid not null references public.brigade_slots(id),
  slot_code          text not null,                      -- denormalised: clients cannot read slots
  item_name          text not null,
  sku                text,
  batch_no           text,
  mfg_date           date,
  expiry_date        date,
  unit               text not null,
  quantity           numeric(14,3) not null check (quantity >= 0),
  packages           integer not null default 0 check (packages >= 0),
  unit_weight_kg     numeric(14,6) not null default 0 check (unit_weight_kg >= 0),
  weight_kg          numeric(12,3) not null default 0 check (weight_kg >= 0),
  condition          public.stock_condition not null default 'GOOD',
  storage_type       public.storage_type,
  required_temp_c    numeric(5,2),
  inward_receipt_id  uuid references public.inward_receipts(id),
  inward_line_id     uuid references public.inward_receipt_lines(id),
  received_at        timestamptz not null default now(),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  deleted_at         timestamptz
);
create index stock_items_client_idx    on public.stock_items (client_id);
create index stock_items_warehouse_idx on public.stock_items (warehouse_id);
create index stock_items_zone_idx      on public.stock_items (zone_id);
create index stock_items_slot_idx      on public.stock_items (slot_id);
create index stock_items_expiry_idx    on public.stock_items (expiry_date);
create index stock_items_sku_idx       on public.stock_items (client_id, sku);
create index stock_items_receipt_idx   on public.stock_items (inward_receipt_id);

-- Append-only ledger. Every change to stock_items has a row here.
create table public.stock_movements (
  id             bigint generated always as identity primary key,
  movement_type  public.movement_type not null,
  stock_item_id  uuid not null references public.stock_items(id),
  client_id      uuid not null references public.clients(id),
  warehouse_id   uuid not null references public.warehouses(id),
  from_slot_id   uuid references public.brigade_slots(id),
  to_slot_id     uuid references public.brigade_slots(id),
  qty_delta      numeric(14,3) not null,
  weight_delta   numeric(12,3) not null default 0,
  document_type  text,
  document_id    uuid,
  reason         text,
  created_by     uuid default auth.uid(),
  created_at     timestamptz not null default now()
);
create index stock_movements_item_idx      on public.stock_movements (stock_item_id);
create index stock_movements_client_idx    on public.stock_movements (client_id);
create index stock_movements_warehouse_idx on public.stock_movements (warehouse_id);
create index stock_movements_document_idx  on public.stock_movements (document_type, document_id);

create or replace function public.forbid_change()
returns trigger language plpgsql set search_path = ''
as $$
begin
  raise exception '% is append-only', tg_table_name using errcode = '42501';
end;
$$;
create trigger stock_movements_append_only before update or delete on public.stock_movements
  for each row execute function public.forbid_change();

-- Which client held which slot from when to when: the basis for Phase 3 rent.
create table public.slot_allocations (
  id                   uuid primary key default gen_random_uuid(),
  client_id            uuid not null references public.clients(id),
  warehouse_id         uuid not null references public.warehouses(id),
  zone_id              uuid not null references public.zones(id),
  slot_id              uuid not null references public.brigade_slots(id),
  brigade_type_id      uuid not null references public.brigade_types(id),
  start_date           date not null,
  end_date             date,
  start_document_type  text,
  start_document_id    uuid,
  end_document_type    text,
  end_document_id      uuid,
  cancelled            boolean not null default false,   -- opened by a document that was later cancelled
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  constraint slot_allocations_dates check (end_date is null or end_date >= start_date)
);
create unique index slot_allocations_open_uq on public.slot_allocations (slot_id) where end_date is null and not cancelled;
create index slot_allocations_client_idx    on public.slot_allocations (client_id);
create index slot_allocations_warehouse_idx on public.slot_allocations (warehouse_id);

-- Labour facts for Phase 3 billing. No money here.
create table public.labour_entries (
  id             uuid primary key default gen_random_uuid(),
  warehouse_id   uuid not null references public.warehouses(id),
  client_id      uuid not null references public.clients(id),
  document_type  text not null check (document_type in ('INWARD_RECEIPT', 'DELIVERY_CHALLAN')),
  document_id    uuid not null,
  activity       public.labour_activity not null,
  packages       integer not null default 0 check (packages >= 0),
  tonnes         numeric(10,3) not null default 0 check (tonnes >= 0),
  workers        integer not null check (workers > 0),
  hours          numeric(6,2) not null check (hours >= 0),
  remarks        text,
  cancelled      boolean not null default false,
  created_by     uuid default auth.uid(),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index labour_entries_document_idx  on public.labour_entries (document_type, document_id);
create index labour_entries_warehouse_idx on public.labour_entries (warehouse_id);
create index labour_entries_client_idx    on public.labour_entries (client_id);

do $$
declare t text;
begin
  foreach t in array array['inward_receipts','inward_receipt_lines','stock_items','slot_allocations','labour_entries']
  loop
    execute format('create trigger set_updated_at before update on public.%I
                      for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ---------- RLS: read-only for everyone; writes only via functions ----------
alter table public.inward_receipts      enable row level security;
alter table public.inward_receipt_lines enable row level security;
alter table public.stock_items          enable row level security;
alter table public.stock_movements      enable row level security;
alter table public.slot_allocations     enable row level security;
alter table public.labour_entries       enable row level security;

create policy inward_receipts_select on public.inward_receipts for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy inward_receipt_lines_select on public.inward_receipt_lines for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy stock_items_select on public.stock_items for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy stock_movements_select on public.stock_movements for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy slot_allocations_select on public.slot_allocations for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy labour_entries_select on public.labour_entries for select to authenticated
  using (public.can_read_warehouse(warehouse_id));

revoke insert, update, delete on public.inward_receipts, public.inward_receipt_lines, public.stock_items,
  public.stock_movements, public.slot_allocations, public.labour_entries from authenticated;

-- ---------- internal helpers ----------
create or replace function public.slot_load_kg(p_slot_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(weight_kg), 0) from public.stock_items
  where slot_id = p_slot_id and quantity > 0 and deleted_at is null
$$;

-- Put goods in a slot: checks client ownership, temperature and weight capacity,
-- marks the slot OCCUPIED and opens an allocation if the client did not hold it yet.
create or replace function public.occupy_slot(
  p_slot_id uuid, p_client_id uuid, p_warehouse_id uuid,
  p_storage_type public.storage_type, p_required_temp numeric, p_add_weight numeric,
  p_doc_type text, p_doc_id uuid, p_on date
)
returns public.brigade_slots
language plpgsql
security definer
set search_path = ''
as $$
declare
  s   public.brigade_slots;
  z   public.zones;
  cap numeric;
begin
  select * into s from public.brigade_slots where id = p_slot_id and deleted_at is null for update;
  if not found or s.warehouse_id <> p_warehouse_id then
    raise exception 'Slot is not in this warehouse' using errcode = 'WMS07';
  end if;
  if s.status = 'BLOCKED' then
    raise exception 'Slot % is blocked', s.code using errcode = 'WMS07';
  end if;
  if s.status = 'RESERVED' and s.reserved_client_id is distinct from p_client_id then
    raise exception 'Slot % is reserved for another client', s.code using errcode = 'WMS07';
  end if;
  if exists (select 1 from public.stock_items i
             where i.slot_id = s.id and i.quantity > 0 and i.deleted_at is null and i.client_id <> p_client_id) then
    raise exception 'Slot % holds another client''s goods', s.code using errcode = 'WMS07';
  end if;

  select * into z from public.zones where id = s.zone_id;
  if not public.zone_matches_temp(z.storage_type, z.temp_min, z.temp_max, p_storage_type, p_required_temp, null, null) then
    raise exception 'Temperature mismatch: goods need % %, slot % is in % zone %',
      coalesce(p_storage_type::text, ''), coalesce(p_required_temp::text || ' C', ''), s.code, z.storage_type,
      coalesce(z.temp_min::text || '..' || z.temp_max::text || ' C', '(no temperature control)')
      using errcode = 'WMS01';
  end if;

  select max_weight_kg into cap from public.brigade_types where id = s.brigade_type_id;
  if public.slot_load_kg(s.id) + coalesce(p_add_weight, 0) > cap then
    raise exception 'Over capacity: slot % would hold % kg, maximum is % kg',
      s.code, public.slot_load_kg(s.id) + coalesce(p_add_weight, 0), cap using errcode = 'WMS02';
  end if;

  if s.status <> 'OCCUPIED' then
    update public.brigade_slots set status = 'OCCUPIED' where id = s.id returning * into s;
  end if;
  if not exists (select 1 from public.slot_allocations a where a.slot_id = s.id and a.end_date is null and not a.cancelled) then
    insert into public.slot_allocations (client_id, warehouse_id, zone_id, slot_id, brigade_type_id, start_date,
                                         start_document_type, start_document_id)
    values (p_client_id, s.warehouse_id, s.zone_id, s.id, s.brigade_type_id, p_on, p_doc_type, p_doc_id);
  end if;
  return s;
end;
$$;

-- After goods leave a slot: if it is now empty, close the allocation and give the
-- slot back (RESERVED if its booking is still approved, else FREE).
create or replace function public.release_slot_if_empty(p_slot_id uuid, p_on date, p_doc_type text, p_doc_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare s public.brigade_slots; v_keep boolean;
begin
  if exists (select 1 from public.stock_items where slot_id = p_slot_id and quantity > 0 and deleted_at is null) then
    return;
  end if;
  update public.slot_allocations
     set end_date = greatest(p_on, start_date), end_document_type = p_doc_type, end_document_id = p_doc_id
   where slot_id = p_slot_id and end_date is null and not cancelled;

  select * into s from public.brigade_slots where id = p_slot_id for update;
  if s.status <> 'OCCUPIED' then
    return;
  end if;
  v_keep := s.booking_id is not null
            and exists (select 1 from public.space_bookings b where b.id = s.booking_id and b.status = 'APPROVED');
  update public.brigade_slots
     set status = case when v_keep then 'RESERVED'::public.slot_status else 'FREE'::public.slot_status end,
         reserved_client_id = case when v_keep then reserved_client_id end,
         booking_id = case when v_keep then booking_id end
   where id = p_slot_id;
end;
$$;

-- ---------- slot suggestions ----------
-- For each line, fill matching slots: the client's RESERVED slots first, then FREE
-- ones, then slots the client already occupies, up to each brigade's weight limit.
-- p_counts (optional): [{gate_entry_line_id, accepted_qty, damaged_qty}]
create or replace function public.suggest_inward_slots(p_gate_entry_id uuid, p_counts jsonb default null)
returns table (
  gate_entry_line_id uuid, slot_id uuid, slot_code text, zone_code text,
  quantity numeric, condition public.stock_condition, reserved boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g        public.gate_entries;
  l        public.gate_entry_lines;
  c        jsonb;
  grp      record;
  cand     record;
  v_used   uuid[] := '{}';
  v_left   numeric;
  v_unit_w numeric;
  v_room   numeric;
  v_take   numeric;
begin
  select * into g from public.gate_entries where id = p_gate_entry_id and deleted_at is null;
  if not found then
    raise exception 'Gate entry not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(g.warehouse_id) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;

  for l in select * from public.gate_entry_lines
           where gate_entry_id = g.id and deleted_at is null order by line_no loop
    c := (select x from jsonb_array_elements(coalesce(p_counts, '[]'::jsonb)) x
          where x ->> 'gate_entry_line_id' = l.id::text limit 1);
    v_unit_w := case when l.declared_qty > 0 then l.weight_kg / l.declared_qty else 0 end;

    for grp in
      select 'GOOD'::public.stock_condition as cond,
             coalesce((c ->> 'accepted_qty')::numeric, l.accepted_qty, l.declared_qty) as qty
      union all
      select 'DAMAGED'::public.stock_condition,
             coalesce((c ->> 'damaged_qty')::numeric, l.damaged_qty, 0)
    loop
      v_left := grp.qty;
      continue when v_left <= 0;
      for cand in
        select s.id, s.code, z.code as zcode, s.status, bt.max_weight_kg,
               public.slot_load_kg(s.id) as load_kg
        from public.brigade_slots s
        join public.zones z on z.id = s.zone_id
        join public.brigade_types bt on bt.id = s.brigade_type_id
        where s.warehouse_id = g.warehouse_id and s.deleted_at is null and z.deleted_at is null and z.is_active
          and not (s.id = any (v_used))
          and public.zone_matches_temp(z.storage_type, z.temp_min, z.temp_max, l.storage_type, l.required_temp_c, null, null)
          and (
            (s.status = 'RESERVED' and s.reserved_client_id = g.client_id)
            or s.status = 'FREE'
            or (s.status = 'OCCUPIED' and not exists (
                  select 1 from public.stock_items i
                  where i.slot_id = s.id and i.quantity > 0 and i.deleted_at is null and i.client_id <> g.client_id))
          )
        order by case when s.status = 'RESERVED' then 0 when s.status = 'FREE' then 1 else 2 end,
                 z.code, s.aisle, s.rack, s.level, s.position
      loop
        exit when v_left <= 0;
        v_room := case when v_unit_w > 0 then floor((cand.max_weight_kg - cand.load_kg) / v_unit_w * 1000) / 1000
                       else v_left end;
        continue when v_room <= 0;
        v_take := least(v_left, v_room);
        v_used := v_used || cand.id;
        gate_entry_line_id := l.id; slot_id := cand.id; slot_code := cand.code; zone_code := cand.zcode;
        quantity := v_take; condition := grp.cond; reserved := cand.status = 'RESERVED';
        return next;
        v_left := v_left - v_take;
      end loop;
    end loop;
  end loop;
end;
$$;

-- ---------- confirm_inward_receipt ----------
-- One transaction: receipt + lines, stock rows, slot occupation, IN movements,
-- allocations and labour facts. Any error rolls everything back (including the
-- document number).
--   p_lines      [{gate_entry_line_id, accepted_qty, damaged_qty, remarks}]
--   p_placements [{gate_entry_line_id, slot_id, quantity, condition: GOOD|DAMAGED}]
--   p_labour     [{activity, packages, tonnes, workers, hours, remarks}]
create or replace function public.confirm_inward_receipt(
  p_gate_entry_id uuid,
  p_lines         jsonb,
  p_placements    jsonb,
  p_labour        jsonb default '[]'::jsonb,
  p_remarks       text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  g          public.gate_entries;
  l          public.gate_entry_lines;
  c          jsonb;
  p          jsonb;
  x          jsonb;
  s          public.brigade_slots;
  v_receipt  uuid;
  v_no       text;
  v_line_id  uuid;
  v_item     uuid;
  v_today    date := public.today_ist();
  v_acc      numeric;
  v_dmg      numeric;
  v_short    numeric;
  v_unit_w   numeric;
  v_qty      numeric;
  v_cond     public.stock_condition;
  v_put_good numeric;
  v_put_dmg  numeric;
  v_codes    text[];
  v_used     integer := 0;
begin
  select * into g from public.gate_entries where id = p_gate_entry_id and deleted_at is null for update;
  if not found then
    raise exception 'Gate entry not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(g.warehouse_id) then
    raise exception 'Not allowed to receive goods in this warehouse' using errcode = '42501';
  end if;
  if g.direction <> 'INWARD' or g.status not in ('AT_GATE', 'UNLOADING') then
    raise exception 'Gate entry % is % and cannot be received', g.gate_pass_no, g.status using errcode = 'WMS03';
  end if;
  if not exists (select 1 from public.gate_entry_lines where gate_entry_id = g.id and deleted_at is null) then
    raise exception 'The gate entry has no load lines' using errcode = 'WMS06';
  end if;

  v_no := public.next_doc_number(g.warehouse_id, 'GRN');
  insert into public.inward_receipts (receipt_no, warehouse_id, client_id, gate_entry_id, company_id, remarks)
  values (v_no, g.warehouse_id, g.client_id, g.id, g.company_id, p_remarks)
  returning id into v_receipt;

  for l in select * from public.gate_entry_lines
           where gate_entry_id = g.id and deleted_at is null order by line_no for update loop
    c := (select e from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) e
          where e ->> 'gate_entry_line_id' = l.id::text limit 1);
    if c is null then
      raise exception 'Missing the unloading count for line %', l.line_no using errcode = 'WMS06';
    end if;
    v_acc := coalesce((c ->> 'accepted_qty')::numeric, 0);
    v_dmg := coalesce((c ->> 'damaged_qty')::numeric, 0);
    if v_acc < 0 or v_dmg < 0 then
      raise exception 'Counts cannot be negative (line %)', l.line_no using errcode = 'WMS06';
    end if;
    v_short := greatest(l.declared_qty - v_acc - v_dmg, 0);
    v_unit_w := case when l.declared_qty > 0 then l.weight_kg / l.declared_qty else 0 end;

    update public.gate_entry_lines
       set counted_qty = v_acc + v_dmg, accepted_qty = v_acc, damaged_qty = v_dmg, short_qty = v_short,
           condition = case when v_dmg > 0 then 'DAMAGED'::public.line_condition
                            when v_short > 0 then 'SHORT'::public.line_condition
                            else 'GOOD'::public.line_condition end,
           remarks = coalesce(nullif(c ->> 'remarks', ''), remarks)
     where id = l.id
     returning * into l;

    insert into public.inward_receipt_lines (
      receipt_id, warehouse_id, client_id, gate_entry_line_id, line_no, item_name, sku, batch_no, mfg_date,
      expiry_date, unit, packages, declared_qty, accepted_qty, short_qty, damaged_qty, weight_kg,
      storage_type, required_temp_c, condition, remarks)
    values (
      v_receipt, g.warehouse_id, g.client_id, l.id, l.line_no, l.item_name, l.sku, l.batch_no, l.mfg_date,
      l.expiry_date, l.unit, l.packages, l.declared_qty, v_acc, v_short, v_dmg,
      round((v_acc + v_dmg) * v_unit_w, 3), l.storage_type, l.required_temp_c, l.condition, l.remarks)
    returning id into v_line_id;

    v_put_good := 0; v_put_dmg := 0; v_codes := '{}';
    for p in select e from jsonb_array_elements(coalesce(p_placements, '[]'::jsonb)) e
             where e ->> 'gate_entry_line_id' = l.id::text loop
      v_used := v_used + 1;
      v_qty := (p ->> 'quantity')::numeric;
      v_cond := coalesce(nullif(p ->> 'condition', ''), 'GOOD')::public.stock_condition;
      if v_qty is null or v_qty <= 0 then
        raise exception 'Placement quantity must be positive (line %)', l.line_no using errcode = 'WMS06';
      end if;

      s := public.occupy_slot((p ->> 'slot_id')::uuid, g.client_id, g.warehouse_id, l.storage_type,
                              l.required_temp_c, round(v_qty * v_unit_w, 3), 'INWARD_RECEIPT', v_receipt, v_today);

      insert into public.stock_items (
        client_id, warehouse_id, zone_id, slot_id, slot_code, item_name, sku, batch_no, mfg_date, expiry_date,
        unit, quantity, packages, unit_weight_kg, weight_kg, condition, storage_type, required_temp_c,
        inward_receipt_id, inward_line_id, received_at)
      values (
        g.client_id, g.warehouse_id, s.zone_id, s.id, s.code, l.item_name, l.sku, l.batch_no, l.mfg_date,
        l.expiry_date, l.unit, v_qty,
        case when l.declared_qty > 0 then round(l.packages * v_qty / l.declared_qty)::integer else 0 end,
        v_unit_w, round(v_qty * v_unit_w, 3), v_cond, l.storage_type, l.required_temp_c,
        v_receipt, v_line_id, now())
      returning id into v_item;

      insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, to_slot_id,
                                          qty_delta, weight_delta, document_type, document_id, reason)
      values ('IN', v_item, g.client_id, g.warehouse_id, s.id, v_qty, round(v_qty * v_unit_w, 3),
              'INWARD_RECEIPT', v_receipt, 'Inward ' || v_no);

      if v_cond = 'GOOD' then v_put_good := v_put_good + v_qty; else v_put_dmg := v_put_dmg + v_qty; end if;
      if not (s.code = any (v_codes)) then v_codes := v_codes || s.code; end if;
    end loop;

    if v_put_good <> v_acc or v_put_dmg <> v_dmg then
      raise exception 'Line %: placed % good + % damaged, but counted % good + % damaged',
        l.line_no, v_put_good, v_put_dmg, v_acc, v_dmg using errcode = 'WMS06';
    end if;
    update public.inward_receipt_lines set slot_codes = v_codes where id = v_line_id;
  end loop;

  if v_used <> jsonb_array_length(coalesce(p_placements, '[]'::jsonb)) then
    raise exception 'Some placements refer to lines that are not on this gate entry' using errcode = 'WMS06';
  end if;

  for x in select e from jsonb_array_elements(coalesce(p_labour, '[]'::jsonb)) e loop
    insert into public.labour_entries (warehouse_id, client_id, document_type, document_id, activity,
                                       packages, tonnes, workers, hours, remarks)
    values (g.warehouse_id, g.client_id, 'INWARD_RECEIPT', v_receipt, (x ->> 'activity')::public.labour_activity,
            coalesce((x ->> 'packages')::integer, 0), coalesce((x ->> 'tonnes')::numeric, 0),
            (x ->> 'workers')::integer, coalesce((x ->> 'hours')::numeric, 0), nullif(x ->> 'remarks', ''));
  end loop;

  update public.gate_entries
     set status = 'RECEIVED',
         unloading_start_at = coalesce(unloading_start_at, gate_in_at),
         unloading_end_at = coalesce(unloading_end_at, now())
   where id = g.id;

  return v_receipt;
end;
$$;

-- >>> 20261117172255_phase2_dispatch.sql
-- =====================================================================
-- Phase 2: dispatch requests, picking (FEFO/FIFO + scan checks), delivery
-- challans, stock transfer / adjustment, document cancellation.
-- More error codes:  WMS11 wrong batch scanned  WMS12 ambiguous slot scan
--                    WMS13 picking incomplete
-- =====================================================================

create table public.dispatch_requests (
  id              uuid primary key default gen_random_uuid(),
  request_no      text unique,
  client_id       uuid not null references public.clients(id),
  warehouse_id    uuid not null references public.warehouses(id),
  to_company_id   uuid not null references public.company_master(id),
  requested_date  date not null,
  status          public.dispatch_status not null default 'REQUESTED',
  remarks         text,
  requested_by    uuid default auth.uid(),
  decided_by      uuid,
  decided_at      timestamptz,
  decision_note   text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz
);
create index dispatch_requests_client_idx    on public.dispatch_requests (client_id);
create index dispatch_requests_warehouse_idx on public.dispatch_requests (warehouse_id);
create index dispatch_requests_status_idx    on public.dispatch_requests (status);

create table public.dispatch_request_lines (
  id            uuid primary key default gen_random_uuid(),
  request_id    uuid not null references public.dispatch_requests(id),
  warehouse_id  uuid not null references public.warehouses(id),
  client_id     uuid not null references public.clients(id),
  line_no       integer not null,
  item_name     text not null check (length(trim(item_name)) > 0),
  sku           text,
  batch_no      text,     -- optional: ask for one specific batch
  unit          text not null default 'BOX',
  quantity      numeric(14,3) not null check (quantity > 0),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  constraint dispatch_line_no_uq unique (request_id, line_no)
);
create index dispatch_request_lines_request_idx on public.dispatch_request_lines (request_id);
create index dispatch_request_lines_client_idx  on public.dispatch_request_lines (client_id);

create table public.dispatch_picks (
  id               uuid primary key default gen_random_uuid(),
  request_id       uuid not null references public.dispatch_requests(id),
  request_line_id  uuid not null references public.dispatch_request_lines(id),
  warehouse_id     uuid not null references public.warehouses(id),
  client_id        uuid not null references public.clients(id),
  pick_seq         integer not null,
  stock_item_id    uuid not null references public.stock_items(id),
  slot_id          uuid not null references public.brigade_slots(id),
  slot_code        text not null,
  item_name        text not null,
  sku              text,
  batch_no         text,
  expiry_date      date,
  quantity         numeric(14,3) not null check (quantity > 0),
  picked           boolean not null default false,
  picked_by        uuid,
  picked_at        timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index dispatch_picks_request_idx on public.dispatch_picks (request_id);
create index dispatch_picks_item_idx    on public.dispatch_picks (stock_item_id);

create table public.delivery_challans (
  id                   uuid primary key default gen_random_uuid(),
  challan_no           text not null unique,
  warehouse_id         uuid not null references public.warehouses(id),
  client_id            uuid not null references public.clients(id),
  dispatch_request_id  uuid not null unique references public.dispatch_requests(id),
  gate_entry_id        uuid not null unique references public.gate_entries(id),
  to_company_id        uuid not null references public.company_master(id),
  dispatched_at        timestamptz not null default now(),
  dispatch_temp_c      numeric(5,2),
  seal_number          text,
  receiver_name        text,
  signature_path       text,          -- bucket "signatures": proof of delivery
  pod_signed_at        timestamptz,
  status               public.document_status not null default 'CONFIRMED',
  remarks              text,
  confirmed_by         uuid default auth.uid(),
  cancel_reason        text,
  cancelled_by         uuid,
  cancelled_at         timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  deleted_at           timestamptz
);
create index delivery_challans_warehouse_idx on public.delivery_challans (warehouse_id);
create index delivery_challans_client_idx    on public.delivery_challans (client_id);
create index delivery_challans_status_idx    on public.delivery_challans (status);

create table public.delivery_challan_lines (
  id             uuid primary key default gen_random_uuid(),
  challan_id     uuid not null references public.delivery_challans(id),
  warehouse_id   uuid not null references public.warehouses(id),
  client_id      uuid not null references public.clients(id),
  pick_id        uuid references public.dispatch_picks(id),
  stock_item_id  uuid not null references public.stock_items(id),
  slot_id        uuid not null references public.brigade_slots(id),
  slot_code      text not null,
  line_no        integer not null,
  item_name      text not null,
  sku            text,
  batch_no       text,
  mfg_date       date,
  expiry_date    date,
  unit           text not null,
  quantity       numeric(14,3) not null check (quantity > 0),
  packages       integer not null default 0,
  weight_kg      numeric(12,3) not null default 0,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index delivery_challan_lines_challan_idx on public.delivery_challan_lines (challan_id);
create index delivery_challan_lines_client_idx  on public.delivery_challan_lines (client_id);

alter table public.gate_entries add constraint gate_entries_dispatch_request_fk
  foreign key (dispatch_request_id) references public.dispatch_requests(id);

do $$
declare t text;
begin
  foreach t in array array['dispatch_requests','dispatch_request_lines','dispatch_picks',
                           'delivery_challans','delivery_challan_lines']
  loop
    execute format('create trigger set_updated_at before update on public.%I
                      for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ---------- request guards ----------
create or replace function public.dispatch_requests_guard()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  new.status := 'REQUESTED';
  new.request_no := null;
  new.decided_by := null; new.decided_at := null; new.decision_note := null;
  new.requested_by := auth.uid();
  if not (public.is_my_client(new.client_id) or public.can_write_warehouse(new.warehouse_id)) then
    raise exception 'Not allowed to raise dispatch requests for this client' using errcode = '42501';
  end if;
  if not public.client_has_active_contract(new.client_id, new.warehouse_id, public.today_ist()) then
    raise exception 'Client has no active contract with this warehouse' using errcode = 'WMS14';
  end if;
  if not public.company_belongs_to_client(new.to_company_id, new.client_id) then
    raise exception 'Company does not belong to this client' using errcode = '23514';
  end if;
  return new;
end;
$$;
create trigger a_dispatch_requests_guard before insert on public.dispatch_requests
  for each row execute function public.dispatch_requests_guard();
create trigger b_dispatch_requests_number before insert on public.dispatch_requests
  for each row execute function public.assign_doc_number('DR', 'request_no');

create or replace function public.dispatch_request_lines_sync()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare r public.dispatch_requests;
begin
  select * into r from public.dispatch_requests where id = new.request_id;
  if not found then
    raise exception 'Dispatch request not found' using errcode = '23503';
  end if;
  if tg_op = 'INSERT' and r.status <> 'REQUESTED' then
    raise exception 'Lines can only be added while the request is REQUESTED' using errcode = 'WMS03';
  end if;
  new.warehouse_id := r.warehouse_id;
  new.client_id := r.client_id;
  if new.line_no is null then
    select coalesce(max(line_no), 0) + 1 into new.line_no from public.dispatch_request_lines where request_id = new.request_id;
  end if;
  return new;
end;
$$;

create trigger a_dispatch_request_lines_sync before insert or update on public.dispatch_request_lines
  for each row execute function public.dispatch_request_lines_sync();

-- RLS
alter table public.dispatch_requests      enable row level security;
alter table public.dispatch_request_lines enable row level security;
alter table public.dispatch_picks         enable row level security;
alter table public.delivery_challans      enable row level security;
alter table public.delivery_challan_lines enable row level security;

create policy dispatch_requests_select on public.dispatch_requests for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy dispatch_requests_insert on public.dispatch_requests for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id)
              or (public.is_my_client(client_id) and public.client_sees_warehouse(warehouse_id)));
create policy dispatch_request_lines_select on public.dispatch_request_lines for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy dispatch_request_lines_insert on public.dispatch_request_lines for insert to authenticated
  with check (public.can_write_warehouse(warehouse_id) or public.is_my_client(client_id));
create policy dispatch_picks_select on public.dispatch_picks for select to authenticated
  using (public.can_read_warehouse(warehouse_id));
create policy delivery_challans_select on public.delivery_challans for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));
create policy delivery_challan_lines_select on public.delivery_challan_lines for select to authenticated
  using (public.can_view_row(warehouse_id, client_id));

revoke update, delete on public.dispatch_requests, public.dispatch_request_lines from authenticated;
revoke insert, update, delete on public.dispatch_picks, public.delivery_challans, public.delivery_challan_lines
  from authenticated;

-- clients may read the signature on their own challans
create policy wms_signatures_select on storage.objects for select to authenticated
  using (bucket_id = 'signatures'
         and (public.can_read_warehouse(public.path_warehouse_id(name))
              or exists (select 1 from public.delivery_challans d
                         where d.signature_path = name and public.is_my_client(d.client_id))));

-- ---------- helpers ----------
create or replace function public.stock_reserved_qty(p_stock_item_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(p.quantity), 0)
  from public.dispatch_picks p join public.dispatch_requests r on r.id = p.request_id
  where p.stock_item_id = p_stock_item_id and r.status in ('APPROVED', 'PICKING')
$$;

-- available = on hand - already promised to approved requests
create or replace function public.stock_available_qty(p_stock_item_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $$
  select greatest(i.quantity - public.stock_reserved_qty(i.id), 0)
  from public.stock_items i where i.id = p_stock_item_id
$$;

-- ---------- approve / reject / cancel requests ----------
create or replace function public.approve_dispatch_request(p_request_id uuid, p_note text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r       public.dispatch_requests;
  ln      public.dispatch_request_lines;
  it      record;
  v_rule  public.pick_rule;
  v_need  numeric;
  v_take  numeric;
  v_seq   integer := 0;
  v_have  numeric;
begin
  select * into r from public.dispatch_requests where id = p_request_id and deleted_at is null for update;
  if not found then
    raise exception 'Dispatch request not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(r.warehouse_id) then
    raise exception 'Only a manager of this warehouse can approve dispatches' using errcode = '42501';
  end if;
  if r.status <> 'REQUESTED' then
    raise exception 'Dispatch request is already %', r.status using errcode = 'WMS03';
  end if;
  if not exists (select 1 from public.dispatch_request_lines where request_id = r.id and deleted_at is null) then
    raise exception 'The request has no lines' using errcode = 'WMS06';
  end if;
  select pick_rule into v_rule from public.clients where id = r.client_id;

  for ln in select * from public.dispatch_request_lines
            where request_id = r.id and deleted_at is null order by line_no loop
    v_need := ln.quantity;
    for it in
      select i.*, public.stock_available_qty(i.id) as avail
      from public.stock_items i
      where i.client_id = r.client_id and i.warehouse_id = r.warehouse_id and i.deleted_at is null
        and i.quantity > 0 and i.condition = 'GOOD'
        and (case when ln.sku is not null then i.sku = ln.sku else i.item_name = ln.item_name end)
        and (ln.batch_no is null or i.batch_no = ln.batch_no)
      order by
        case when v_rule = 'FEFO' then i.expiry_date end asc nulls last,
        i.received_at asc,
        i.quantity asc,      -- ties: empty the smaller (partial) slot first so slots free up sooner
        i.slot_code, i.id
      for update of i
    loop
      exit when v_need <= 0;
      continue when it.avail <= 0;
      v_take := least(v_need, it.avail);
      v_seq := v_seq + 1;
      insert into public.dispatch_picks (request_id, request_line_id, warehouse_id, client_id, pick_seq,
        stock_item_id, slot_id, slot_code, item_name, sku, batch_no, expiry_date, quantity)
      values (r.id, ln.id, r.warehouse_id, r.client_id, v_seq, it.id, it.slot_id, it.slot_code, it.item_name,
              it.sku, it.batch_no, it.expiry_date, v_take);
      v_need := v_need - v_take;
    end loop;
    if v_need > 0 then
      v_have := ln.quantity - v_need;
      raise exception 'Insufficient stock for %: requested %, available %',
        coalesce(ln.sku, ln.item_name), ln.quantity, v_have using errcode = 'WMS04';
    end if;
  end loop;

  update public.dispatch_requests
     set status = 'APPROVED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = r.id;
  return v_seq;
end;
$$;

create or replace function public.reject_dispatch_request(p_request_id uuid, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare r public.dispatch_requests;
begin
  select * into r from public.dispatch_requests where id = p_request_id and deleted_at is null for update;
  if not found then
    raise exception 'Dispatch request not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(r.warehouse_id) then
    raise exception 'Only a manager can reject dispatches' using errcode = '42501';
  end if;
  if r.status <> 'REQUESTED' then
    raise exception 'Dispatch request is already %', r.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_note), '') = '' then
    raise exception 'A reason is required' using errcode = 'WMS08';
  end if;
  update public.dispatch_requests
     set status = 'REJECTED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = r.id;
end;
$$;

create or replace function public.cancel_dispatch_request(p_request_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare r public.dispatch_requests;
begin
  select * into r from public.dispatch_requests where id = p_request_id and deleted_at is null for update;
  if not found then
    raise exception 'Dispatch request not found' using errcode = 'P0002';
  end if;
  if not (public.can_write_warehouse(r.warehouse_id) or (public.is_my_client(r.client_id) and r.status = 'REQUESTED')) then
    raise exception 'Not allowed to cancel this request' using errcode = '42501';
  end if;
  if r.status not in ('REQUESTED', 'APPROVED', 'PICKING') then
    raise exception 'Dispatch request is already %', r.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A reason is required' using errcode = 'WMS08';
  end if;
  -- picks stop reserving stock as soon as the request is no longer APPROVED/PICKING
  update public.dispatch_requests
     set status = 'CANCELLED', decided_by = auth.uid(), decided_at = now(), decision_note = p_reason
   where id = r.id;
end;
$$;

-- ---------- picking by scan ----------
-- Accepted codes:  WMS:STOCK:<stock item id>   (pallet / batch label)
--                  WMS:SLOT:<slot id>          (only if the slot holds just this batch)
--                  the batch number itself      (e.g. a manufacturer barcode)
create or replace function public.record_pick_scan(p_pick_id uuid, p_code text)
returns public.dispatch_picks
language plpgsql
security definer
set search_path = ''
as $$
declare
  pk      public.dispatch_picks;
  r       public.dispatch_requests;
  v_code  text := trim(coalesce(p_code, ''));
  v_id    uuid;
  other   public.stock_items;
begin
  select * into pk from public.dispatch_picks where id = p_pick_id for update;
  if not found then
    raise exception 'Pick not found' using errcode = 'P0002';
  end if;
  select * into r from public.dispatch_requests where id = pk.request_id for update;
  if not public.can_operate_warehouse(r.warehouse_id) then
    raise exception 'Not allowed to pick in this warehouse' using errcode = '42501';
  end if;
  if r.status not in ('APPROVED', 'PICKING') then
    raise exception 'Dispatch request is %', r.status using errcode = 'WMS03';
  end if;

  if upper(v_code) like 'WMS:STOCK:%' then
    v_id := nullif(substr(v_code, 11), '')::uuid;
    if v_id <> pk.stock_item_id then
      select * into other from public.stock_items where id = v_id;
      raise exception 'Wrong batch: scanned % (%), pick % from slot %',
        coalesce(other.batch_no, '-'), coalesce(other.slot_code, '?'), coalesce(pk.batch_no, '-'), pk.slot_code
        using errcode = 'WMS11';
    end if;
  elsif upper(v_code) like 'WMS:SLOT:%' then
    v_id := nullif(substr(v_code, 10), '')::uuid;
    if v_id <> pk.slot_id then
      raise exception 'Wrong slot: pick from %', pk.slot_code using errcode = 'WMS11';
    end if;
    if exists (select 1 from public.stock_items i
               where i.slot_id = pk.slot_id and i.quantity > 0 and i.deleted_at is null
                 and i.id <> pk.stock_item_id and i.batch_no is distinct from pk.batch_no) then
      raise exception 'Slot % holds several batches; scan the batch label', pk.slot_code using errcode = 'WMS12';
    end if;
  elsif pk.batch_no is not null and upper(v_code) = upper(pk.batch_no) then
    null;  -- batch number matches
  else
    raise exception 'Wrong batch: scanned %, pick % from slot %', v_code, coalesce(pk.batch_no, '-'), pk.slot_code
      using errcode = 'WMS11';
  end if;

  update public.dispatch_picks set picked = true, picked_by = auth.uid(), picked_at = now()
   where id = pk.id returning * into pk;
  if r.status = 'APPROVED' then
    update public.dispatch_requests set status = 'PICKING' where id = r.id;
  end if;
  return pk;
end;
$$;

-- ---------- confirm_delivery_challan ----------
-- One transaction: challan + lines, stock deduction, OUT movements, emptied slots
-- released (allocation end_date), dispatch temperature + seal, gate entry linked.
create or replace function public.confirm_delivery_challan(
  p_request_id      uuid,
  p_gate_entry_id   uuid,
  p_dispatch_temp_c numeric default null,
  p_seal_number     text default null,
  p_receiver_name   text default null,
  p_signature_path  text default null,
  p_labour          jsonb default '[]'::jsonb,
  p_remarks         text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  r          public.dispatch_requests;
  g          public.gate_entries;
  pk         public.dispatch_picks;
  it         public.stock_items;
  x          jsonb;
  v_challan  uuid;
  v_no       text;
  v_line     integer := 0;
  v_w        numeric;
  v_pk       integer;
  v_today    date := public.today_ist();
begin
  select * into r from public.dispatch_requests where id = p_request_id and deleted_at is null for update;
  if not found then
    raise exception 'Dispatch request not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(r.warehouse_id) then
    raise exception 'Not allowed to dispatch from this warehouse' using errcode = '42501';
  end if;
  if r.status not in ('APPROVED', 'PICKING') then
    raise exception 'Dispatch request is %', r.status using errcode = 'WMS03';
  end if;
  if not exists (select 1 from public.dispatch_picks where request_id = r.id) then
    raise exception 'Nothing to dispatch' using errcode = 'WMS13';
  end if;
  if exists (select 1 from public.dispatch_picks where request_id = r.id and not picked) then
    raise exception 'Scan every pick before confirming the challan' using errcode = 'WMS13';
  end if;

  select * into g from public.gate_entries where id = p_gate_entry_id and deleted_at is null for update;
  if not found then
    raise exception 'Gate entry not found' using errcode = 'P0002';
  end if;
  if g.direction <> 'OUTWARD' or g.warehouse_id <> r.warehouse_id or g.client_id <> r.client_id
     or g.status not in ('AT_GATE', 'LOADING') then
    raise exception 'Gate entry % is not an open outward lorry for this client', g.gate_pass_no using errcode = 'WMS03';
  end if;

  v_no := public.next_doc_number(r.warehouse_id, 'DC');
  insert into public.delivery_challans (challan_no, warehouse_id, client_id, dispatch_request_id, gate_entry_id,
    to_company_id, dispatch_temp_c, seal_number, receiver_name, signature_path, pod_signed_at, remarks)
  values (v_no, r.warehouse_id, r.client_id, r.id, g.id, r.to_company_id, p_dispatch_temp_c,
          nullif(p_seal_number, ''), nullif(p_receiver_name, ''), nullif(p_signature_path, ''),
          case when nullif(p_signature_path, '') is not null then now() end, p_remarks)
  returning id into v_challan;

  for pk in select * from public.dispatch_picks where request_id = r.id order by pick_seq loop
    select * into it from public.stock_items where id = pk.stock_item_id for update;
    if it.quantity < pk.quantity then
      raise exception 'Insufficient stock in % for batch %: need %, have %',
        it.slot_code, coalesce(it.batch_no, '-'), pk.quantity, it.quantity using errcode = 'WMS04';
    end if;
    v_w := case when it.quantity = pk.quantity then it.weight_kg else round(pk.quantity * it.unit_weight_kg, 3) end;
    v_pk := case when it.quantity = pk.quantity then it.packages
                 else least(it.packages, round(it.packages * pk.quantity / it.quantity)::integer) end;

    update public.stock_items
       set quantity = quantity - pk.quantity,
           weight_kg = greatest(weight_kg - v_w, 0),
           packages = greatest(packages - v_pk, 0)
     where id = it.id;

    insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, from_slot_id,
                                        qty_delta, weight_delta, document_type, document_id, reason)
    values ('OUT', it.id, r.client_id, r.warehouse_id, it.slot_id, -pk.quantity, -v_w,
            'DELIVERY_CHALLAN', v_challan, 'Dispatch ' || v_no);

    v_line := v_line + 1;
    insert into public.delivery_challan_lines (challan_id, warehouse_id, client_id, pick_id, stock_item_id, slot_id,
      slot_code, line_no, item_name, sku, batch_no, mfg_date, expiry_date, unit, quantity, packages, weight_kg)
    values (v_challan, r.warehouse_id, r.client_id, pk.id, it.id, it.slot_id, it.slot_code, v_line, it.item_name,
            it.sku, it.batch_no, it.mfg_date, it.expiry_date, it.unit, pk.quantity, v_pk, v_w);

    perform public.release_slot_if_empty(it.slot_id, v_today, 'DELIVERY_CHALLAN', v_challan);
  end loop;

  for x in select e from jsonb_array_elements(coalesce(p_labour, '[]'::jsonb)) e loop
    insert into public.labour_entries (warehouse_id, client_id, document_type, document_id, activity,
                                       packages, tonnes, workers, hours, remarks)
    values (r.warehouse_id, r.client_id, 'DELIVERY_CHALLAN', v_challan, (x ->> 'activity')::public.labour_activity,
            coalesce((x ->> 'packages')::integer, 0), coalesce((x ->> 'tonnes')::numeric, 0),
            (x ->> 'workers')::integer, coalesce((x ->> 'hours')::numeric, 0), nullif(x ->> 'remarks', ''));
  end loop;

  update public.gate_entries
     set status = 'DISPATCHED', dispatch_request_id = r.id,
         seal_number_departure = coalesce(nullif(p_seal_number, ''), seal_number_departure),
         loading_start_at = coalesce(loading_start_at, gate_in_at),
         loading_end_at = coalesce(loading_end_at, now())
   where id = g.id;
  update public.dispatch_requests set status = 'DISPATCHED' where id = r.id;
  return v_challan;
end;
$$;

-- proof of delivery added after dispatch (receiver signs at destination)
create or replace function public.record_challan_pod(p_challan_id uuid, p_receiver_name text, p_signature_path text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare d public.delivery_challans;
begin
  select * into d from public.delivery_challans where id = p_challan_id for update;
  if not found then
    raise exception 'Challan not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(d.warehouse_id) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if d.status <> 'CONFIRMED' then
    raise exception 'Challan is %', d.status using errcode = 'WMS03';
  end if;
  update public.delivery_challans
     set receiver_name = coalesce(nullif(p_receiver_name, ''), receiver_name),
         signature_path = p_signature_path, pod_signed_at = now()
   where id = d.id;
end;
$$;

-- ---------- transfer between slots ----------
create or replace function public.transfer_stock(p_stock_item_id uuid, p_to_slot_id uuid, p_quantity numeric, p_reason text default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  it      public.stock_items;
  s       public.brigade_slots;
  v_new   uuid;
  v_w     numeric;
  v_pk    integer;
  v_today date := public.today_ist();
begin
  select * into it from public.stock_items where id = p_stock_item_id and deleted_at is null for update;
  if not found then
    raise exception 'Stock item not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(it.warehouse_id) then
    raise exception 'Not allowed to move stock in this warehouse' using errcode = '42501';
  end if;
  if p_to_slot_id = it.slot_id then
    raise exception 'Choose a different slot' using errcode = 'WMS07';
  end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity > public.stock_available_qty(it.id) then
    raise exception 'Can move at most % (the rest is reserved for dispatch)', public.stock_available_qty(it.id)
      using errcode = 'WMS04';
  end if;

  v_w := case when p_quantity = it.quantity then it.weight_kg else round(p_quantity * it.unit_weight_kg, 3) end;
  v_pk := case when p_quantity = it.quantity then it.packages else round(it.packages * p_quantity / it.quantity)::integer end;
  s := public.occupy_slot(p_to_slot_id, it.client_id, it.warehouse_id, it.storage_type, it.required_temp_c, v_w,
                          'TRANSFER', it.id, v_today);

  update public.stock_items set quantity = quantity - p_quantity, weight_kg = greatest(weight_kg - v_w, 0),
         packages = greatest(packages - v_pk, 0)
   where id = it.id;
  insert into public.stock_items (client_id, warehouse_id, zone_id, slot_id, slot_code, item_name, sku, batch_no,
    mfg_date, expiry_date, unit, quantity, packages, unit_weight_kg, weight_kg, condition, storage_type,
    required_temp_c, inward_receipt_id, inward_line_id, received_at)
  values (it.client_id, it.warehouse_id, s.zone_id, s.id, s.code, it.item_name, it.sku, it.batch_no, it.mfg_date,
          it.expiry_date, it.unit, p_quantity, v_pk, it.unit_weight_kg, v_w, it.condition, it.storage_type,
          it.required_temp_c, it.inward_receipt_id, it.inward_line_id, it.received_at)
  returning id into v_new;

  insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, from_slot_id, to_slot_id,
                                      qty_delta, weight_delta, document_type, document_id, reason)
  values ('TRANSFER', it.id, it.client_id, it.warehouse_id, it.slot_id, s.id, -p_quantity, -v_w, 'TRANSFER', v_new, p_reason),
         ('TRANSFER', v_new, it.client_id, it.warehouse_id, it.slot_id, s.id, p_quantity, v_w, 'TRANSFER', it.id, p_reason);

  perform public.release_slot_if_empty(it.slot_id, v_today, 'TRANSFER', v_new);
  return v_new;
end;
$$;

-- ---------- adjustment (manager, reason required) ----------
create or replace function public.adjust_stock(p_stock_item_id uuid, p_new_quantity numeric, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  it      public.stock_items;
  v_delta numeric;
  v_w     numeric;
  v_cap   numeric;
begin
  select * into it from public.stock_items where id = p_stock_item_id and deleted_at is null for update;
  if not found then
    raise exception 'Stock item not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(it.warehouse_id) then
    raise exception 'Only a manager can adjust stock' using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A reason is required for a stock adjustment' using errcode = 'WMS08';
  end if;
  if p_new_quantity is null or p_new_quantity < 0 then
    raise exception 'Quantity cannot be negative' using errcode = 'WMS06';
  end if;
  if p_new_quantity < public.stock_reserved_qty(it.id) then
    raise exception 'Quantity cannot go below % already reserved for dispatch', public.stock_reserved_qty(it.id)
      using errcode = 'WMS04';
  end if;
  v_delta := p_new_quantity - it.quantity;
  if v_delta = 0 then
    return;
  end if;
  v_w := round(p_new_quantity * it.unit_weight_kg, 3) - it.weight_kg;
  if v_delta > 0 then
    select bt.max_weight_kg into v_cap from public.brigade_slots s join public.brigade_types bt on bt.id = s.brigade_type_id
     where s.id = it.slot_id;
    if public.slot_load_kg(it.slot_id) + v_w > v_cap then
      raise exception 'Over capacity: slot % maximum is % kg', it.slot_code, v_cap using errcode = 'WMS02';
    end if;
  end if;
  update public.stock_items
     set quantity = p_new_quantity, weight_kg = greatest(weight_kg + v_w, 0),
         packages = case when it.quantity > 0 then round(it.packages * p_new_quantity / it.quantity)::integer else packages end
   where id = it.id;
  insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, from_slot_id,
                                      qty_delta, weight_delta, document_type, document_id, reason)
  values ('ADJUSTMENT', it.id, it.client_id, it.warehouse_id, it.slot_id, v_delta, v_w, 'ADJUSTMENT', null, p_reason);
  if p_new_quantity = 0 then
    perform public.release_slot_if_empty(it.slot_id, public.today_ist(), 'ADJUSTMENT', it.id);
  end if;
end;
$$;

-- ---------- cancellations (manager + reason; reversed by new ledger rows) ----------
create or replace function public.cancel_inward_receipt(p_receipt_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  rc    public.inward_receipts;
  it    public.stock_items;
begin
  select * into rc from public.inward_receipts where id = p_receipt_id for update;
  if not found then
    raise exception 'Receipt not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(rc.warehouse_id) then
    raise exception 'Only a manager can cancel a receipt' using errcode = '42501';
  end if;
  if rc.status <> 'CONFIRMED' then
    raise exception 'Receipt is already %', rc.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A cancellation reason is required' using errcode = 'WMS08';
  end if;
  if exists (select 1 from public.stock_movements m
             join public.stock_items i on i.id = m.stock_item_id
             where i.inward_receipt_id = rc.id and m.movement_type <> 'IN') then
    raise exception 'Goods from % have already been moved or dispatched; reverse those first', rc.receipt_no
      using errcode = 'WMS09';
  end if;

  for it in select * from public.stock_items where inward_receipt_id = rc.id and quantity > 0 for update loop
    update public.stock_items set quantity = 0, weight_kg = 0, packages = 0 where id = it.id;
    insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, from_slot_id,
                                        qty_delta, weight_delta, document_type, document_id, reason)
    values ('ADJUSTMENT', it.id, it.client_id, it.warehouse_id, it.slot_id, -it.quantity, -it.weight_kg,
            'INWARD_RECEIPT_CANCEL', rc.id, p_reason);
    perform public.release_slot_if_empty(it.slot_id, public.today_ist(), 'INWARD_RECEIPT_CANCEL', rc.id);
  end loop;

  update public.slot_allocations set cancelled = true
   where start_document_type = 'INWARD_RECEIPT' and start_document_id = rc.id;
  update public.labour_entries set cancelled = true where document_type = 'INWARD_RECEIPT' and document_id = rc.id;
  update public.inward_receipts
     set status = 'CANCELLED', cancel_reason = p_reason, cancelled_by = auth.uid(), cancelled_at = now()
   where id = rc.id;
  update public.gate_entries
     set status = 'CANCELLED', cancel_reason = p_reason, cancelled_by = auth.uid(), cancelled_at = now()
   where id = rc.gate_entry_id;
end;
$$;

create or replace function public.cancel_delivery_challan(p_challan_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d     public.delivery_challans;
  ln    public.delivery_challan_lines;
  it    public.stock_items;
  v_today date := public.today_ist();
begin
  select * into d from public.delivery_challans where id = p_challan_id for update;
  if not found then
    raise exception 'Challan not found' using errcode = 'P0002';
  end if;
  if not public.can_write_warehouse(d.warehouse_id) then
    raise exception 'Only a manager can cancel a challan' using errcode = '42501';
  end if;
  if d.status <> 'CONFIRMED' then
    raise exception 'Challan is already %', d.status using errcode = 'WMS03';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A cancellation reason is required' using errcode = 'WMS08';
  end if;

  for ln in select * from public.delivery_challan_lines where challan_id = d.id order by line_no loop
    select * into it from public.stock_items where id = ln.stock_item_id for update;
    -- an allocation closed by this challan simply re-opens (no billing gap)...
    update public.slot_allocations a
       set end_date = null, end_document_type = null, end_document_id = null
     where a.slot_id = it.slot_id and a.client_id = it.client_id
       and a.end_document_type = 'DELIVERY_CHALLAN' and a.end_document_id = d.id
       and not exists (select 1 from public.slot_allocations o
                       where o.slot_id = a.slot_id and o.end_date is null and not o.cancelled);
    -- ...then put the goods back where they came from (re-checks ownership, temperature, capacity)
    perform public.occupy_slot(it.slot_id, it.client_id, it.warehouse_id, it.storage_type, it.required_temp_c,
                               ln.weight_kg, 'DELIVERY_CHALLAN_CANCEL', d.id, v_today);

    update public.stock_items
       set quantity = quantity + ln.quantity, weight_kg = weight_kg + ln.weight_kg, packages = packages + ln.packages
     where id = it.id;
    insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, to_slot_id,
                                        qty_delta, weight_delta, document_type, document_id, reason)
    values ('ADJUSTMENT', it.id, it.client_id, it.warehouse_id, it.slot_id, ln.quantity, ln.weight_kg,
            'DELIVERY_CHALLAN_CANCEL', d.id, p_reason);
  end loop;

  update public.labour_entries set cancelled = true where document_type = 'DELIVERY_CHALLAN' and document_id = d.id;
  update public.delivery_challans
     set status = 'CANCELLED', cancel_reason = p_reason, cancelled_by = auth.uid(), cancelled_at = now()
   where id = d.id;
  update public.dispatch_requests
     set status = 'CANCELLED', decision_note = coalesce(decision_note || ' / ', '') || 'Challan cancelled: ' || p_reason
   where id = d.dispatch_request_id;
  update public.gate_entries
     set status = 'CANCELLED', cancel_reason = p_reason, cancelled_by = auth.uid(), cancelled_at = now()
   where id = d.gate_entry_id;
end;
$$;

-- >>> 20261117172315_phase2_audit_grants.sql
-- =====================================================================
-- Phase 2: audit triggers on every new table, dashboard view update,
-- function privileges.
-- =====================================================================

-- Every insert / update / delete (so every status change) lands in audit_logs.
do $$
declare t text;
begin
  foreach t in array array[
    'app_settings', 'doc_types', 'clients', 'contracts', 'company_master', 'space_bookings',
    'gate_entries', 'gate_entry_lines', 'inward_receipts', 'inward_receipt_lines', 'stock_items',
    'slot_allocations', 'labour_entries', 'dispatch_requests', 'dispatch_request_lines', 'dispatch_picks',
    'delivery_challans', 'delivery_challan_lines'
  ] loop
    execute format(
      'create trigger audit_row_change after insert or update or delete on public.%I
         for each row execute function public.audit_row_change()', t);
  end loop;
end $$;
-- stock_movements is itself an append-only ledger, so it is not audited twice.

-- Dashboard: add RESERVED slots (new column at the end keeps the view compatible).
create or replace view public.v_zone_slot_summary
with (security_invoker = true)
as
select
  w.id            as warehouse_id,
  w.code          as warehouse_code,
  w.name          as warehouse_name,
  z.id            as zone_id,
  z.code          as zone_code,
  z.name          as zone_name,
  z.storage_type  as storage_type,
  z.temp_min,
  z.temp_max,
  count(s.id)::integer                                       as total_slots,
  (count(s.id) filter (where s.status = 'FREE'))::integer     as free_slots,
  (count(s.id) filter (where s.status = 'OCCUPIED'))::integer as occupied_slots,
  (count(s.id) filter (where s.status = 'BLOCKED'))::integer  as blocked_slots,
  (count(s.id) filter (where s.status = 'RESERVED'))::integer as reserved_slots
from public.warehouses w
join public.zones z
  on z.warehouse_id = w.id and z.deleted_at is null
left join public.brigade_slots s
  on s.zone_id = z.id and s.deleted_at is null
where w.deleted_at is null
group by w.id, w.code, w.name, z.id, z.code, z.name, z.storage_type, z.temp_min, z.temp_max;

-- ---------- Function privileges ----------
-- Internal building blocks and trigger functions: never callable through the API.
do $$
declare f text;
begin
  foreach f in array array[
    'next_doc_number(uuid, text, date)', 'assign_doc_number()', 'normalise_gst_party()',
    'brigade_slots_guard()', 'space_bookings_guard()', 'gate_entries_normalise()', 'gate_entries_guard()',
    'gate_entry_lines_sync()', 'gate_entry_lines_guard()', 'dispatch_requests_guard()',
    'dispatch_request_lines_sync()', 'forbid_change()', 'handle_new_user()', 'handle_user_app_metadata()',
    'profiles_guard()',
    'occupy_slot(uuid, uuid, uuid, public.storage_type, numeric, numeric, text, uuid, date)',
    'release_slot_if_empty(uuid, date, text, uuid)', 'slot_load_kg(uuid)'
  ] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
  end loop;
end $$;

-- Helpers used inside RLS policies, check constraints and invoker triggers,
-- plus the RPCs the app calls. Each RPC checks the caller's role itself.
do $$
declare f text;
begin
  foreach f in array array[
    'today_ist()', 'financial_year_label(date)', 'is_valid_gstin(text)',
    'zone_matches_temp(public.storage_type, numeric, numeric, public.storage_type, numeric, numeric, numeric)',
    'current_client_id()', 'is_my_client(uuid)', 'can_operate_warehouse(uuid)',
    'client_has_active_contract(uuid, uuid, date)', 'client_sees_warehouse(uuid)', 'can_see_client(uuid)',
    'can_view_row(uuid, uuid)', 'company_belongs_to_client(uuid, uuid)', 'path_warehouse_id(text)', 'stock_reserved_qty(uuid)', 'stock_available_qty(uuid)',
    'check_space_availability(uuid, public.storage_type, numeric, numeric, numeric, uuid)',
    'approve_booking(uuid, text)', 'reject_booking(uuid, text)', 'cancel_booking(uuid, text)',
    'suggest_inward_slots(uuid, jsonb)', 'confirm_inward_receipt(uuid, jsonb, jsonb, jsonb, text)',
    'approve_dispatch_request(uuid, text)', 'reject_dispatch_request(uuid, text)',
    'cancel_dispatch_request(uuid, text)', 'record_pick_scan(uuid, text)',
    'confirm_delivery_challan(uuid, uuid, numeric, text, text, text, jsonb, text)',
    'record_challan_pod(uuid, text, text)', 'transfer_stock(uuid, uuid, numeric, text)',
    'adjust_stock(uuid, numeric, text)', 'cancel_inward_receipt(uuid, text)', 'cancel_delivery_challan(uuid, text)'
  ] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke insert, update, delete on public.doc_counters from authenticated;

-- >>> 20261117181902_phase3_enums.sql
-- Phase 3 enums. Values added to existing enums cannot be used in the same transaction, so they live here.
alter type public.app_role       add value if not exists 'ACCOUNTANT';
alter type public.labour_activity add value if not exists 'PICKING';
alter type public.labour_activity add value if not exists 'PACKING';

create type public.rate_scope      as enum ('CLIENT', 'GROUP', 'WAREHOUSE', 'GLOBAL');
create type public.rent_basis      as enum ('PER_BRIGADE', 'PER_M3');
create type public.labour_basis    as enum ('PER_PACKAGE', 'PER_TONNE', 'PER_BRIGADE_MOVED', 'PER_HOUR', 'FLAT_PER_LORRY');
create type public.premium_type    as enum ('NONE', 'PERCENT', 'AMOUNT');
create type public.billing_cycle   as enum ('WEEKLY', 'MONTHLY', 'ON_DEMAND');
create type public.billing_mode    as enum ('RENT_ONLY', 'LABOUR_ONLY', 'BOTH');
create type public.invoice_status  as enum ('DRAFT', 'ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE', 'CANCELLED');
create type public.invoice_section as enum ('RENT', 'LABOUR', 'OTHER');
create type public.note_kind       as enum ('CREDIT', 'DEBIT');
create type public.payment_method  as enum ('UPI', 'BANK_TRANSFER', 'CHEQUE', 'CASH', 'ONLINE', 'DEPOSIT_ADJUSTMENT');
create type public.charge_calc     as enum ('FIXED', 'PERCENT');

-- >>> 20261117181955_phase3_masters.sql
-- =====================================================================
-- Phase 3 masters: billing settings, tax rules, other charges, rate cards, rate resolvers.
-- Money is integer paise; percentages and multipliers are integer basis points (100 bp = 1 %, 10000 = 1.00x).
-- =====================================================================
create extension if not exists btree_gist;

-- ---------- role helpers ----------
create or replace function public.is_accountant()
returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce(public.current_app_role() = 'ACCOUNTANT', false) $$;

create or replace function public.can_view_billing(p_warehouse_id uuid, p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select public.is_admin() or public.is_accountant() or public.manages_warehouse(p_warehouse_id) or public.is_my_client(p_client_id) $$;

-- accountants may look up clients and warehouses (read only)
create or replace function public.can_see_client(p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_admin() or public.is_accountant()
      or public.current_app_role() = 'WAREHOUSE_MANAGER'
      or public.is_my_client(p_client_id)
      or exists (select 1 from public.contracts c
                 where c.client_id = p_client_id and c.deleted_at is null and public.can_read_warehouse(c.warehouse_id))
$$;
create policy warehouses_select_accountant on public.warehouses for select to authenticated using (public.is_accountant());

-- ---------- settings (all tunables live here, never in code) ----------
insert into public.app_settings (key, value, description) values
 ('supplier', jsonb_build_object('name','','legal_name','','gstin','','pan','','state_code','33','state_name','Tamil Nadu',
     'address','','phone','','email','','bank_name','','bank_account','','bank_ifsc','','bank_branch','','upi_id',''),
  'Supplier details printed on every invoice. Fill in before the first invoice.'),
 ('invoice_terms', to_jsonb('Payment is due by the due date shown. Goods are stored at the owner''s risk unless insured separately.'::text), 'Terms printed on invoices'),
 ('day_count_rule', '{"include_start":true,"include_end":false,"part_day_counts":true}', 'How storage days are counted: start day included, end day excluded; a Brigade held part of a day counts that day'),
 ('billing_block', '{"enabled":false,"overdue_days":30,"block_over_credit_limit":true}', 'Block new bookings and dispatch requests for clients over their credit limit or overdue beyond N days'),
 ('razorpay', '{"enabled":false}', 'Feature flag for Razorpay payment links'),
 ('email', '{"enabled":false,"from":""}', 'Feature flag for sending invoice emails'),
 ('reminders', '{"enabled":true,"days_after_due":[1,7,15]}', 'Days after the due date on which overdue reminders are queued')
on conflict (key) do nothing;

drop policy if exists app_settings_select on public.app_settings;
create policy app_settings_select on public.app_settings for select to authenticated
  using (public.current_app_role() in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF', 'ACCOUNTANT')
         or (public.current_app_role() = 'CLIENT' and key in ('supplier', 'invoice_terms')));

create or replace function public.setting_json(p_key text)
returns jsonb language sql stable security definer set search_path = ''
as $$ select value from public.app_settings where key = p_key $$;

-- ---------- groups and client billing fields ----------
create table public.client_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (length(trim(name)) > 0),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz
);
alter table public.clients
  add column group_id uuid references public.client_groups(id),
  add column billing_cycle public.billing_cycle not null default 'MONTHLY',
  add column billing_mode  public.billing_mode  not null default 'BOTH',
  add column payment_terms_days integer not null default 15 check (payment_terms_days >= 0),
  add column gst_exempt boolean not null default false,
  add column gst_exempt_reason text,
  add column billing_override_until date,
  add column billing_override_reason text,
  add constraint clients_exempt_reason check (not gst_exempt or coalesce(trim(gst_exempt_reason), '') <> '');
create index clients_group_idx on public.clients (group_id);

-- ---------- tax rules (SAC and GST rate per section) ----------
create table public.tax_rules (
  id uuid primary key default gen_random_uuid(),
  section public.invoice_section not null,
  storage_type public.storage_type,                 -- RENT only: null = any storage type
  sac_code text not null check (sac_code ~ '^[0-9]{4,8}$'),
  gst_rate_bp integer not null check (gst_rate_bp between 0 and 10000),
  description text,
  valid_from date not null default date '2017-07-01',
  valid_to date,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  constraint tax_rules_dates check (valid_to is null or valid_to >= valid_from)
);
-- SUGGESTED DEFAULTS, to be confirmed by the accountant (editable in the app)
insert into public.tax_rules (section, storage_type, sac_code, gst_rate_bp, description) values
 ('RENT', 'CHILLED',     '996721', 1800, 'Refrigerated storage'),
 ('RENT', 'FROZEN',      '996721', 1800, 'Refrigerated storage'),
 ('RENT', 'DEEP_FREEZE', '996721', 1800, 'Refrigerated storage'),
 ('RENT', null,          '996729', 1800, 'Other storage and warehousing'),
 ('LABOUR', null,        '996719', 1800, 'Other cargo handling'),
 ('OTHER', null,         '996729', 1800, 'Other charges');

create or replace function public.resolve_tax_rule(p_section public.invoice_section, p_storage_type public.storage_type, p_date date)
returns table (sac_code text, gst_rate_bp integer)
language sql stable security definer set search_path = ''
as $$
  select t.sac_code, t.gst_rate_bp from public.tax_rules t
  where t.section = p_section and (t.storage_type is null or t.storage_type = p_storage_type)
    and p_date >= t.valid_from and (t.valid_to is null or p_date <= t.valid_to)
  order by (t.storage_type is not null) desc, t.valid_from desc limit 1
$$;

-- ---------- other charges master ----------
create table public.other_charges (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9_]{2,30}$'),
  name text not null,
  calc public.charge_calc not null default 'FIXED',
  fixed_amount_paise bigint not null default 0 check (fixed_amount_paise >= 0),
  percent_bp integer not null default 0 check (percent_bp between 0 and 100000),
  percent_base text not null default 'RENT_LABOUR' check (percent_base in ('RENT', 'LABOUR', 'RENT_LABOUR')),
  sac_code text check (sac_code is null or sac_code ~ '^[0-9]{4,8}$'),
  gst_rate_bp integer check (gst_rate_bp is null or gst_rate_bp between 0 and 10000),   -- null = use the OTHER tax rule
  is_active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz
);
insert into public.other_charges (code, name, calc, is_active) values
 ('POWER_DEEP_FREEZE', 'Power surcharge (deep freeze)', 'FIXED', false),
 ('BLAST_FREEZING',    'Blast freezing',                'FIXED', false),
 ('INSURANCE',         'Insurance',                     'PERCENT', false),
 ('PACKING_MATERIAL',  'Packaging material',            'FIXED', false),
 ('LATE_PICKUP',       'Late pickup penalty',           'FIXED', false);

-- ---------- rate cards ----------
create table public.rate_cards (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) > 0),
  scope public.rate_scope not null,
  client_id uuid references public.clients(id),
  group_id uuid references public.client_groups(id),
  warehouse_id uuid references public.warehouses(id),
  valid_from date not null default current_date,
  valid_to date,
  rent_discount_bp integer not null default 0 check (rent_discount_bp between 0 and 10000),
  labour_discount_bp integer not null default 0 check (labour_discount_bp between 0 and 10000),
  free_days integer not null default 0 check (free_days >= 0),
  min_billing_days integer not null default 0 check (min_billing_days >= 0),
  is_active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz,
  constraint rate_cards_dates check (valid_to is null or valid_to >= valid_from),
  constraint rate_cards_scope_keys check (
    (scope = 'CLIENT'    and client_id is not null and group_id is null) or
    (scope = 'GROUP'     and group_id  is not null and client_id is null) or
    (scope = 'WAREHOUSE' and warehouse_id is not null and client_id is null and group_id is null) or
    (scope = 'GLOBAL'    and client_id is null and group_id is null and warehouse_id is null))
);
create index rate_cards_client_idx on public.rate_cards (client_id);
create index rate_cards_group_idx on public.rate_cards (group_id);
create index rate_cards_warehouse_idx on public.rate_cards (warehouse_id);

create table public.rent_rates (
  id uuid primary key default gen_random_uuid(),
  rate_card_id uuid not null references public.rate_cards(id),
  storage_type public.storage_type not null,
  temp_min numeric(5,2), temp_max numeric(5,2),
  brigade_type_id uuid references public.brigade_types(id),
  basis public.rent_basis not null default 'PER_BRIGADE',
  rate_paise bigint not null check (rate_paise >= 0),          -- per brigade per day, or per m3 per day
  tier_from integer, tier_to integer,                          -- volume tier by Brigades held that day
  valid_from date not null, valid_to date, notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz,
  constraint rent_rates_band check ((temp_min is null) = (temp_max is null) and (temp_min is null or temp_min <= temp_max)),
  constraint rent_rates_tier check ((tier_from is null and tier_to is null) or (tier_from >= 1 and (tier_to is null or tier_to >= tier_from))),
  constraint rent_rates_dates check (valid_to is null or valid_to >= valid_from)
);
create index rent_rates_card_idx on public.rent_rates (rate_card_id);

create table public.labour_rates (
  id uuid primary key default gen_random_uuid(),
  rate_card_id uuid not null references public.rate_cards(id),
  activity public.labour_activity not null,
  basis public.labour_basis not null,
  rate_paise bigint not null check (rate_paise >= 0),
  cold_premium_type public.premium_type not null default 'NONE',
  cold_premium_value bigint not null default 0 check (cold_premium_value >= 0),   -- bp if PERCENT, paise per unit if AMOUNT
  night_multiplier_bp integer not null default 10000 check (night_multiplier_bp >= 0),
  overtime_multiplier_bp integer not null default 10000 check (overtime_multiplier_bp >= 0),
  valid_from date not null, valid_to date, notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz,
  constraint labour_rates_dates check (valid_to is null or valid_to >= valid_from)
);
create index labour_rates_card_idx on public.labour_rates (rate_card_id);

-- A rate used on any invoice line can never be edited or removed: close it (valid_to) and create a new one.
create or replace function public.rates_guard()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare v_used boolean;
begin
  execute 'select exists (select 1 from public.invoice_lines where rate_ids @> array[$1])' into v_used using old.id;
  if v_used then
    if (to_jsonb(new) - 'valid_to' - 'updated_at') is distinct from (to_jsonb(old) - 'valid_to' - 'updated_at') then
      raise exception 'This rate is already used on an invoice; close it with a valid-to date and create a new rate' using errcode = 'WMS21';
    end if;
    if new.valid_to is null or new.valid_to < old.valid_from or (old.valid_to is not null and new.valid_to > old.valid_to) then
      raise exception 'A used rate can only be closed earlier, not extended' using errcode = 'WMS21';
    end if;
  end if;
  return new;
end;
$$;
create trigger rent_rates_guard   before update on public.rent_rates   for each row execute function public.rates_guard();
create trigger labour_rates_guard before update on public.labour_rates for each row execute function public.rates_guard();

-- ---------- resolvers: ONE function per family, used everywhere ----------
-- Scope order: CLIENT, then GROUP, then WAREHOUSE default, then GLOBAL default. First match valid on the date wins.
create or replace function public.rent_rate_candidates(
  p_client_id uuid, p_warehouse_id uuid, p_storage_type public.storage_type, p_temp_min numeric, p_temp_max numeric,
  p_brigade_type_id uuid, p_date date, p_brigades integer default 1)
returns table (rank integer, rent_rate_id uuid, rate_card_id uuid, card_name text, scope public.rate_scope,
               basis public.rent_basis, rate_paise bigint, tier_from integer, tier_to integer, source text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if auth.uid() is not null and not (public.is_admin() or public.is_accountant()) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query
  select (row_number() over (order by x.sr, x.spec desc, x.valid_from desc, x.id))::integer, x.id, x.card_id, x.card_name, x.scope,
         x.basis, x.rate_paise, x.tier_from, x.tier_to,
         format('%s rate card "%s" · %s%s · %s paise/%s%s · valid %s to %s', initcap(x.scope::text), x.card_name, x.storage_type,
                case when x.temp_min is not null then format(' %s..%s C', x.temp_min, x.temp_max) else '' end,
                x.rate_paise, case x.basis when 'PER_M3' then 'm3/day' else 'brigade/day' end,
                case when x.tier_from is not null then format(' · tier %s-%s', x.tier_from, coalesce(x.tier_to::text, 'up')) else '' end,
                x.valid_from, coalesce(x.valid_to::text, 'open'))
  from (
    select rr.id, rc.id as card_id, rc.name as card_name, rc.scope, rr.basis, rr.rate_paise, rr.tier_from, rr.tier_to,
           rr.storage_type, rr.temp_min, rr.temp_max, rr.valid_from, rr.valid_to,
           case rc.scope when 'CLIENT' then 1 when 'GROUP' then 2 when 'WAREHOUSE' then 3 else 4 end as sr,
           (rr.temp_min is not null)::int + (rr.brigade_type_id is not null)::int + (rr.tier_from is not null)::int as spec
    from public.rent_rates rr
    join public.rate_cards rc on rc.id = rr.rate_card_id
    where rc.is_active and rc.deleted_at is null and rr.deleted_at is null
      and p_date >= rc.valid_from and (rc.valid_to is null or p_date <= rc.valid_to)
      and p_date >= rr.valid_from and (rr.valid_to is null or p_date <= rr.valid_to)
      and ((rc.scope = 'CLIENT' and rc.client_id = p_client_id)
        or (rc.scope = 'GROUP' and rc.group_id = (select cl.group_id from public.clients cl where cl.id = p_client_id))
        or (rc.scope = 'WAREHOUSE' and rc.warehouse_id = p_warehouse_id)
        or rc.scope = 'GLOBAL')
      and (rc.warehouse_id is null or rc.warehouse_id = p_warehouse_id)
      and rr.storage_type = p_storage_type
      and (rr.temp_min is null or (p_temp_min is not null and p_temp_max is not null and rr.temp_min <= p_temp_min and p_temp_max <= rr.temp_max))
      and (rr.brigade_type_id is null or rr.brigade_type_id = p_brigade_type_id)
      and (rr.tier_from is null or (p_brigades >= rr.tier_from and (rr.tier_to is null or p_brigades <= rr.tier_to)))
  ) x order by 1;
end;
$$;

create or replace function public.resolve_rent_rate(
  p_client_id uuid, p_warehouse_id uuid, p_storage_type public.storage_type, p_temp_min numeric, p_temp_max numeric,
  p_brigade_type_id uuid, p_date date, p_brigades integer default 1)
returns table (rent_rate_id uuid, rate_card_id uuid, scope public.rate_scope, basis public.rent_basis, rate_paise bigint, source text)
language sql stable security definer set search_path = ''
as $$
  select c.rent_rate_id, c.rate_card_id, c.scope, c.basis, c.rate_paise, c.source
  from public.rent_rate_candidates(p_client_id, p_warehouse_id, p_storage_type, p_temp_min, p_temp_max, p_brigade_type_id, p_date, p_brigades) c
  where c.rank = 1
$$;

create or replace function public.labour_rate_candidates(p_client_id uuid, p_warehouse_id uuid, p_activity public.labour_activity, p_date date)
returns table (rank integer, labour_rate_id uuid, rate_card_id uuid, card_name text, scope public.rate_scope, basis public.labour_basis,
               rate_paise bigint, cold_premium_type public.premium_type, cold_premium_value bigint,
               night_multiplier_bp integer, overtime_multiplier_bp integer, source text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if auth.uid() is not null and not (public.is_admin() or public.is_accountant()) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query
  select (row_number() over (order by x.sr, x.valid_from desc, x.id))::integer, x.id, x.card_id, x.card_name, x.scope, x.basis, x.rate_paise,
         x.cold_premium_type, x.cold_premium_value, x.night_multiplier_bp, x.overtime_multiplier_bp,
         format('%s rate card "%s" · %s %s · %s paise · valid %s to %s', initcap(x.scope::text), x.card_name, x.activity, x.basis,
                x.rate_paise, x.valid_from, coalesce(x.valid_to::text, 'open'))
  from (
    select lr.id, rc.id as card_id, rc.name as card_name, rc.scope, lr.activity, lr.basis, lr.rate_paise, lr.cold_premium_type, lr.cold_premium_value,
           lr.night_multiplier_bp, lr.overtime_multiplier_bp, lr.valid_from, lr.valid_to,
           case rc.scope when 'CLIENT' then 1 when 'GROUP' then 2 when 'WAREHOUSE' then 3 else 4 end as sr
    from public.labour_rates lr
    join public.rate_cards rc on rc.id = lr.rate_card_id
    where rc.is_active and rc.deleted_at is null and lr.deleted_at is null and lr.activity = p_activity
      and p_date >= rc.valid_from and (rc.valid_to is null or p_date <= rc.valid_to)
      and p_date >= lr.valid_from and (lr.valid_to is null or p_date <= lr.valid_to)
      and ((rc.scope = 'CLIENT' and rc.client_id = p_client_id)
        or (rc.scope = 'GROUP' and rc.group_id = (select cl.group_id from public.clients cl where cl.id = p_client_id))
        or (rc.scope = 'WAREHOUSE' and rc.warehouse_id = p_warehouse_id)
        or rc.scope = 'GLOBAL')
      and (rc.warehouse_id is null or rc.warehouse_id = p_warehouse_id)
  ) x order by 1;
end;
$$;

create or replace function public.resolve_labour_rate(p_client_id uuid, p_warehouse_id uuid, p_activity public.labour_activity, p_date date)
returns table (labour_rate_id uuid, rate_card_id uuid, scope public.rate_scope, basis public.labour_basis, rate_paise bigint,
               cold_premium_type public.premium_type, cold_premium_value bigint, night_multiplier_bp integer, overtime_multiplier_bp integer, source text)
language sql stable security definer set search_path = ''
as $$
  select c.labour_rate_id, c.rate_card_id, c.scope, c.basis, c.rate_paise, c.cold_premium_type, c.cold_premium_value,
         c.night_multiplier_bp, c.overtime_multiplier_bp, c.source
  from public.labour_rate_candidates(p_client_id, p_warehouse_id, p_activity, p_date) c where c.rank = 1
$$;

-- Discount %, free days and minimum billing days come from the first matching rate card (same scope order).
create or replace function public.resolve_rate_terms(p_client_id uuid, p_warehouse_id uuid, p_date date)
returns table (rate_card_id uuid, scope public.rate_scope, rent_discount_bp integer, labour_discount_bp integer, free_days integer, min_billing_days integer)
language sql stable security definer set search_path = ''
as $$
  select rc.id, rc.scope, rc.rent_discount_bp, rc.labour_discount_bp, rc.free_days, rc.min_billing_days
  from public.rate_cards rc
  where rc.is_active and rc.deleted_at is null and p_date >= rc.valid_from and (rc.valid_to is null or p_date <= rc.valid_to)
    and ((rc.scope = 'CLIENT' and rc.client_id = p_client_id)
      or (rc.scope = 'GROUP' and rc.group_id = (select cl.group_id from public.clients cl where cl.id = p_client_id))
      or (rc.scope = 'WAREHOUSE' and rc.warehouse_id = p_warehouse_id)
      or rc.scope = 'GLOBAL')
    and (rc.warehouse_id is null or rc.warehouse_id = p_warehouse_id)
  order by case rc.scope when 'CLIENT' then 1 when 'GROUP' then 2 when 'WAREHOUSE' then 3 else 4 end, rc.valid_from desc, rc.id
  limit 1
$$;

-- What a client sees of its own rates (effective today, best scope per key)
create or replace function public.my_rate_summary()
returns table (kind text, label text, basis text, rate_paise bigint, scope text, detail text)
language sql stable security definer set search_path = ''
as $$
  with me as (select public.current_client_id() as id),
  rent as (
    select distinct on (rr.storage_type, rr.temp_min, rr.temp_max, rr.brigade_type_id, rr.tier_from, rr.tier_to)
           'RENT'::text k, rr.storage_type::text || coalesce(format(' %s..%s C', rr.temp_min, rr.temp_max), '') as lbl, rr.basis::text b, rr.rate_paise, rc.scope::text s,
           coalesce(format('tier %s-%s brigades', rr.tier_from, coalesce(rr.tier_to::text, 'up')), '') d
    from public.rent_rates rr join public.rate_cards rc on rc.id = rr.rate_card_id, me
    where me.id is not null and rc.is_active and rc.deleted_at is null and rr.deleted_at is null
      and current_date >= rc.valid_from and (rc.valid_to is null or current_date <= rc.valid_to)
      and current_date >= rr.valid_from and (rr.valid_to is null or current_date <= rr.valid_to)
      and (rc.scope = 'GLOBAL' or (rc.scope = 'CLIENT' and rc.client_id = me.id)
           or (rc.scope = 'GROUP' and rc.group_id = (select group_id from public.clients where id = me.id))
           or rc.scope = 'WAREHOUSE')
    order by rr.storage_type, rr.temp_min, rr.temp_max, rr.brigade_type_id, rr.tier_from, rr.tier_to,
             case rc.scope when 'CLIENT' then 1 when 'GROUP' then 2 when 'WAREHOUSE' then 3 else 4 end),
  lab as (
    select distinct on (lr.activity) 'LABOUR'::text k, lr.activity::text lbl, lr.basis::text b, lr.rate_paise, rc.scope::text s,
           case when lr.cold_premium_type <> 'NONE' then 'cold-room premium applies' else '' end d
    from public.labour_rates lr join public.rate_cards rc on rc.id = lr.rate_card_id, me
    where me.id is not null and rc.is_active and rc.deleted_at is null and lr.deleted_at is null
      and current_date >= rc.valid_from and (rc.valid_to is null or current_date <= rc.valid_to)
      and current_date >= lr.valid_from and (lr.valid_to is null or current_date <= lr.valid_to)
      and (rc.scope = 'GLOBAL' or (rc.scope = 'CLIENT' and rc.client_id = me.id)
           or (rc.scope = 'GROUP' and rc.group_id = (select group_id from public.clients where id = me.id))
           or rc.scope = 'WAREHOUSE')
    order by lr.activity, case rc.scope when 'CLIENT' then 1 when 'GROUP' then 2 when 'WAREHOUSE' then 3 else 4 end)
  select * from rent union all select * from lab
$$;

-- ---------- RLS ----------
alter table public.client_groups enable row level security;
alter table public.tax_rules     enable row level security;
alter table public.other_charges enable row level security;
alter table public.rate_cards    enable row level security;
alter table public.rent_rates    enable row level security;
alter table public.labour_rates  enable row level security;

create policy client_groups_select on public.client_groups for select to authenticated
  using (public.is_admin() or public.is_accountant() or public.current_app_role() = 'WAREHOUSE_MANAGER');
create policy client_groups_write on public.client_groups for all to authenticated using (public.is_admin()) with check (public.is_admin());
do $$
declare t text;
begin
  foreach t in array array['tax_rules', 'other_charges', 'rate_cards', 'rent_rates', 'labour_rates'] loop
    execute format('create policy %I_select on public.%I for select to authenticated using (public.is_admin() or public.is_accountant())', t, t);
    execute format('create policy %I_insert on public.%I for insert to authenticated with check (public.is_admin())', t, t);
    execute format('create policy %I_update on public.%I for update to authenticated using (public.is_admin()) with check (public.is_admin())', t, t);
    execute format('create trigger set_updated_at before update on public.%I for each row execute function public.set_updated_at()', t);
  end loop;
end $$;
create trigger set_updated_at before update on public.client_groups for each row execute function public.set_updated_at();

insert into public.doc_types (code, prefix, name) values
  ('INV', 'IN', 'Tax invoice'), ('CN', 'CN', 'Credit note'), ('DN', 'DN', 'Debit note'), ('PAY', 'PY', 'Payment receipt')
on conflict (code) do nothing;

-- >>> 20261117182014_phase3_occupancy.sql
-- =====================================================================
-- Phase 3: billing hooks on Phase 2 tables, daily occupancy snapshot and its cron job.
-- =====================================================================
create extension if not exists pg_cron;

alter table public.labour_entries add column is_night boolean not null default false, add column is_overtime boolean not null default false;
alter table public.inward_receipts   add column billed_invoice_id uuid;   -- FK added with the invoices table
alter table public.delivery_challans add column billed_invoice_id uuid;
alter table public.slot_allocations  add column min_days_invoice_id uuid;
create index inward_receipts_billed_idx   on public.inward_receipts (billed_invoice_id);
create index delivery_challans_billed_idx on public.delivery_challans (billed_invoice_id);

-- ---------- day counting rule (a setting) ----------
create or replace function public.alloc_counts_on(p_start date, p_end date, p_day date)
returns boolean language sql stable security definer set search_path = ''
as $$
  with r as (select coalesce(public.setting_json('day_count_rule'), '{"include_start":true,"include_end":false,"part_day_counts":true}'::jsonb) j)
  select (case when (j ->> 'include_start')::boolean then p_start <= p_day else p_start < p_day end)
     and (p_end is null or p_end > p_day
          or (p_end = p_day and (j ->> 'include_end')::boolean)
          or (p_end = p_start and p_day = p_start and (j ->> 'part_day_counts')::boolean))
  from r
$$;

create or replace function public.alloc_days(p_start date, p_end date)
returns integer language sql stable security definer set search_path = ''
as $$
  select count(*)::integer from generate_series(p_start, coalesce(p_end, public.today_ist()), interval '1 day') g(d)
  where public.alloc_counts_on(p_start, p_end, g.d::date)
$$;

create or replace function public.free_days_for(p_client_id uuid, p_warehouse_id uuid, p_date date)
returns integer language sql stable security definer set search_path = ''
as $$ select coalesce((select t.free_days from public.resolve_rate_terms(p_client_id, p_warehouse_id, p_date) t), 0) $$;

-- ---------- daily occupancy ----------
create table public.daily_occupancy (
  id uuid primary key default gen_random_uuid(),
  occ_date date not null,
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  storage_type public.storage_type not null,
  temp_min numeric(5,2), temp_max numeric(5,2),
  brigade_type_id uuid not null references public.brigade_types(id),
  brigades integer not null check (brigades > 0),          -- Brigades held that day
  free_brigades integer not null default 0 check (free_brigades >= 0),   -- of which inside the free-days window
  volume_m3 numeric(14,3) not null default 0,
  created_at timestamptz not null default now()
);
create unique index daily_occupancy_uq on public.daily_occupancy
  (occ_date, client_id, warehouse_id, storage_type, brigade_type_id, coalesce(temp_min, -999), coalesce(temp_max, -999));
create index daily_occupancy_client_idx on public.daily_occupancy (client_id, warehouse_id, occ_date);

create table public.occupancy_runs (
  occ_date date primary key, run_at timestamptz not null default now(), row_count integer not null
);

create or replace function public.snapshot_occupancy(p_date date)
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_n integer;
begin
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'Only an administrator can run the snapshot' using errcode = '42501';
  end if;
  if p_date >= public.today_ist() then
    raise exception 'Day % is not finished yet', p_date using errcode = 'WMS22';
  end if;
  -- a client's day that is already on an invoice is never recomputed (the others are)
  delete from public.daily_occupancy o where o.occ_date = p_date
     and not exists (select 1 from public.invoices i where i.client_id = o.client_id and i.warehouse_id = o.warehouse_id
                      and i.rent_range @> p_date and i.status <> 'CANCELLED');
  insert into public.daily_occupancy (occ_date, client_id, warehouse_id, storage_type, temp_min, temp_max, brigade_type_id, brigades, free_brigades, volume_m3)
  select p_date, a.client_id, a.warehouse_id, z.storage_type, z.temp_min, z.temp_max, a.brigade_type_id, count(*)::integer,
         (count(*) filter (where (p_date - a.start_date) < public.free_days_for(a.client_id, a.warehouse_id, p_date)))::integer,
         coalesce(sum(bt.volume_m3), 0)
  from public.slot_allocations a
  join public.zones z on z.id = a.zone_id
  join public.brigade_types bt on bt.id = a.brigade_type_id
  where not a.cancelled and public.alloc_counts_on(a.start_date, a.end_date, p_date)
    and not exists (select 1 from public.invoices i where i.client_id = a.client_id and i.warehouse_id = a.warehouse_id
                     and i.rent_range @> p_date and i.status <> 'CANCELLED')
  group by a.client_id, a.warehouse_id, z.storage_type, z.temp_min, z.temp_max, a.brigade_type_id;
  get diagnostics v_n = row_count;
  insert into public.occupancy_runs (occ_date, row_count) values (p_date, v_n)
  on conflict (occ_date) do update set run_at = now(), row_count = excluded.row_count;
  return v_n;
end;
$$;

-- Fills every finished day that has no snapshot yet (missed cron runs, first run, history). p_force recomputes.
create or replace function public.snapshot_occupancy_backfill(p_from date default null, p_to date default null, p_force boolean default false)
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_from date; v_to date; v_n integer := 0; d date;
begin
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'Only an administrator can run the snapshot' using errcode = '42501';
  end if;
  v_to := least(coalesce(p_to, public.today_ist() - 1), public.today_ist() - 1);
  v_from := coalesce(p_from, (select min(start_date) from public.slot_allocations where not cancelled), v_to + 1);
  for d in select g::date from generate_series(v_from, v_to, interval '1 day') g loop
    if p_force or not exists (select 1 from public.occupancy_runs r where r.occ_date = d) then
      perform public.snapshot_occupancy(d);
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

alter table public.daily_occupancy enable row level security;
alter table public.occupancy_runs  enable row level security;
create policy daily_occupancy_select on public.daily_occupancy for select to authenticated using (public.can_view_billing(warehouse_id, client_id));
create policy occupancy_runs_select on public.occupancy_runs for select to authenticated using (public.is_admin() or public.is_accountant());

-- 00:05 India time = 18:35 UTC (the previous UTC day). pg_cron schedules are always UTC.
do $$ begin perform cron.unschedule('wms-occupancy-snapshot'); exception when others then null; end $$;
select cron.schedule('wms-occupancy-snapshot', '35 18 * * *', $cron$select public.snapshot_occupancy_backfill()$cron$);

-- >>> 20261117182138_phase3_invoices.sql
-- =====================================================================
-- Phase 3: invoices, GST, generation from rent (occupancy) and labour (receipts / challans), issue, e-invoice JSON.
-- Error codes:  WMS20 nothing to bill   WMS21 rate already used   WMS22 period not finished
--               WMS23 no rate / tax rule   WMS25 invoice immutable   WMS26 period already billed
-- =====================================================================
create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  invoice_no text unique,
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  status public.invoice_status not null default 'DRAFT',
  billing_mode public.billing_mode not null,
  period_from date not null, period_to date not null,
  rent_range daterange,
  invoice_date date, due_date date,
  supply_kind text not null default 'INTRA' check (supply_kind in ('INTRA', 'INTER', 'CONSUMER')),
  place_of_supply text,
  supplier_snapshot jsonb, client_snapshot jsonb,
  rent_taxable_paise bigint not null default 0, labour_taxable_paise bigint not null default 0, other_taxable_paise bigint not null default 0,
  taxable_paise bigint not null default 0,
  cgst_paise bigint not null default 0, sgst_paise bigint not null default 0, igst_paise bigint not null default 0, tax_paise bigint not null default 0,
  total_before_round_paise bigint not null default 0, round_off_paise bigint not null default 0, grand_total_paise bigint not null default 0,
  paid_paise bigint not null default 0, credit_paise bigint not null default 0,
  irn text, qr_code text, ack_no text, ack_date timestamptz,
  pdf_path text, emailed_at timestamptz,
  generated_by uuid, issued_by uuid, issued_at timestamptz, cancel_reason text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  constraint invoices_period check (period_to >= period_from),
  constraint invoices_rent_not_twice exclude using gist (client_id with =, warehouse_id with =, rent_range with &&)
    where (rent_range is not null and status <> 'CANCELLED')
);
create index invoices_client_idx on public.invoices (client_id);
create index invoices_warehouse_idx on public.invoices (warehouse_id);
create index invoices_status_idx on public.invoices (status);
create index invoices_due_idx on public.invoices (due_date);

create table public.invoice_lines (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  section public.invoice_section not null,
  line_no integer not null,
  description text not null,
  doc_type text, doc_id uuid, doc_no text, lorry_number text,
  storage_type public.storage_type, temp_min numeric(5,2), temp_max numeric(5,2),
  from_date date, to_date date,
  quantity numeric(16,3) not null default 1, unit text not null default 'nos',
  rate_paise bigint not null default 0,
  rate_ids uuid[] not null default '{}',
  rate_source text,
  amount_paise bigint not null default 0,
  discount_paise bigint not null default 0,
  taxable_paise bigint not null default 0,
  sac_code text, gst_rate_bp integer not null default 0,
  exempt boolean not null default false, exempt_reason text,
  allocation_ids uuid[] not null default '{}',
  charge_id uuid references public.other_charges(id), percent_bp integer, percent_base text,
  manual boolean not null default false,
  fix_reason text, original_amount_paise bigint, fixed_by uuid, fixed_at timestamptz,
  calc_detail jsonb,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  constraint invoice_lines_exempt check (not exempt or coalesce(trim(exempt_reason), '') <> '')
);
create index invoice_lines_invoice_idx on public.invoice_lines (invoice_id);
create index invoice_lines_rate_ids_idx on public.invoice_lines using gin (rate_ids);

create table public.invoice_tax_lines (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  section public.invoice_section not null,
  sac_code text, gst_rate_bp integer not null,
  taxable_paise bigint not null, exempt boolean not null default false, exempt_reason text,
  cgst_paise bigint not null default 0, sgst_paise bigint not null default 0, igst_paise bigint not null default 0
);
create index invoice_tax_lines_invoice_idx on public.invoice_tax_lines (invoice_id);

alter table public.inward_receipts   add constraint inward_receipts_billed_fk   foreign key (billed_invoice_id) references public.invoices(id);
alter table public.delivery_challans add constraint delivery_challans_billed_fk foreign key (billed_invoice_id) references public.invoices(id);
alter table public.slot_allocations  add constraint slot_allocations_min_fk     foreign key (min_days_invoice_id) references public.invoices(id);

-- ---------- immutability ----------
create or replace function public.invoices_guard()
returns trigger language plpgsql set search_path = ''
as $$
declare k text[] := array['status','paid_paise','credit_paise','irn','qr_code','ack_no','ack_date','pdf_path','emailed_at','updated_at'];
begin
  if tg_op = 'DELETE' then
    raise exception 'Invoices cannot be deleted' using errcode = 'WMS25';
  end if;
  if old.status <> 'DRAFT' then
    if new.status = 'DRAFT' or old.status = 'CANCELLED' then
      raise exception 'An issued invoice cannot go back to draft' using errcode = 'WMS25';
    end if;
    if (to_jsonb(new) - k) is distinct from (to_jsonb(old) - k) then
      raise exception 'Issued invoices cannot be edited; issue a credit or debit note' using errcode = 'WMS25';
    end if;
  end if;
  return new;
end;
$$;
create trigger invoices_guard before update or delete on public.invoices for each row execute function public.invoices_guard();

create or replace function public.invoice_children_guard()
returns trigger language plpgsql set search_path = ''
as $$
declare s public.invoice_status;
begin
  select status into s from public.invoices where id = coalesce(new.invoice_id, old.invoice_id);
  if s is distinct from 'DRAFT' then
    raise exception 'Lines of an issued invoice cannot change' using errcode = 'WMS25';
  end if;
  return coalesce(new, old);
end;
$$;
create trigger invoice_lines_guard before insert or update or delete on public.invoice_lines for each row execute function public.invoice_children_guard();
create trigger invoice_tax_lines_guard before insert or update or delete on public.invoice_tax_lines for each row execute function public.invoice_children_guard();
create trigger set_updated_at before update on public.invoices for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.invoice_lines for each row execute function public.set_updated_at();

-- ---------- GST ----------
-- Half the rate each for CGST and SGST (always equal), full rate for IGST; each amount rounded to the nearest paisa.
create or replace function public.gst_split(p_taxable bigint, p_rate_bp integer, p_supply_kind text, p_exempt boolean)
returns table (cgst bigint, sgst bigint, igst bigint)
language sql immutable set search_path = ''
as $$
  select case when p_exempt or p_supply_kind = 'INTER' then 0 else round(p_taxable::numeric * p_rate_bp / 20000)::bigint end,
         case when p_exempt or p_supply_kind = 'INTER' then 0 else round(p_taxable::numeric * p_rate_bp / 20000)::bigint end,
         case when p_exempt or p_supply_kind <> 'INTER' then 0 else round(p_taxable::numeric * p_rate_bp / 10000)::bigint end
$$;

-- Supplier state is a setting (Tamil Nadu = 33). No GSTIN = consumer, taxed by the supplier-state rule.
create or replace function public.supply_kind_for(p_client_id uuid)
returns table (kind text, place text)
language sql stable security definer set search_path = ''
as $$
  with s as (select coalesce(public.setting_json('supplier') ->> 'state_code', '33') as code)
  select case when c.gstin is null then 'CONSUMER' when c.state_code = s.code then 'INTRA' else 'INTER' end,
         case when c.gstin is null or c.state_code is null then s.code else c.state_code end
  from public.clients c, s where c.id = p_client_id
$$;

create or replace function public.invoice_outstanding(p_invoice_id uuid)
returns bigint language sql stable security definer set search_path = ''
as $$ select i.grand_total_paise - i.paid_paise - i.credit_paise from public.invoices i where i.id = p_invoice_id $$;

-- Recomputes percentage charges, taxable values, tax groups, totals and the whole-rupee round-off. Draft only.
create or replace function public.recalculate_invoice(p_invoice_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare inv public.invoices; c public.clients; v_rent bigint; v_lab bigint; v_oth bigint; v_tax bigint; v_total bigint; v_grand bigint;
begin
  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found then raise exception 'Invoice not found' using errcode = 'P0002'; end if;
  if inv.status <> 'DRAFT' then raise exception 'Only a draft can be recalculated' using errcode = 'WMS25'; end if;
  select * into c from public.clients where id = inv.client_id;

  update public.invoice_lines l set
    amount_paise = round((case l.percent_base when 'RENT' then (select coalesce(sum(x.amount_paise - x.discount_paise), 0) from public.invoice_lines x where x.invoice_id = l.invoice_id and x.section = 'RENT')
                                              when 'LABOUR' then (select coalesce(sum(x.amount_paise - x.discount_paise), 0) from public.invoice_lines x where x.invoice_id = l.invoice_id and x.section = 'LABOUR')
                                              else (select coalesce(sum(x.amount_paise - x.discount_paise), 0) from public.invoice_lines x where x.invoice_id = l.invoice_id and x.section in ('RENT', 'LABOUR')) end)::numeric
                         * l.percent_bp / 10000)::bigint, discount_paise = 0
  where l.invoice_id = p_invoice_id and l.percent_bp is not null;
  update public.invoice_lines set taxable_paise = amount_paise - discount_paise where invoice_id = p_invoice_id;

  delete from public.invoice_tax_lines where invoice_id = p_invoice_id;
  insert into public.invoice_tax_lines (invoice_id, section, sac_code, gst_rate_bp, taxable_paise, exempt, exempt_reason, cgst_paise, sgst_paise, igst_paise)
  select p_invoice_id, g.section, g.sac_code, g.rate, g.taxable, g.ex, g.reason, s.cgst, s.sgst, s.igst
  from (select l.section, l.sac_code, case when l.exempt or c.gst_exempt then 0 else l.gst_rate_bp end as rate,
               sum(l.taxable_paise) as taxable, (l.exempt or c.gst_exempt) as ex,
               case when l.exempt or c.gst_exempt then coalesce(l.exempt_reason, c.gst_exempt_reason) end as reason
        from public.invoice_lines l where l.invoice_id = p_invoice_id
        group by l.section, l.sac_code, case when l.exempt or c.gst_exempt then 0 else l.gst_rate_bp end, (l.exempt or c.gst_exempt),
                 case when l.exempt or c.gst_exempt then coalesce(l.exempt_reason, c.gst_exempt_reason) end) g
  cross join lateral public.gst_split(g.taxable::bigint, g.rate::integer, inv.supply_kind, g.ex) s;

  select coalesce(sum(taxable_paise) filter (where section = 'RENT'), 0), coalesce(sum(taxable_paise) filter (where section = 'LABOUR'), 0),
         coalesce(sum(taxable_paise) filter (where section = 'OTHER'), 0) into v_rent, v_lab, v_oth
  from public.invoice_lines where invoice_id = p_invoice_id;
  select coalesce(sum(cgst_paise + sgst_paise + igst_paise), 0) into v_tax from public.invoice_tax_lines where invoice_id = p_invoice_id;
  v_total := v_rent + v_lab + v_oth + v_tax;
  v_grand := ((v_total + 50) / 100) * 100;
  update public.invoices set rent_taxable_paise = v_rent, labour_taxable_paise = v_lab, other_taxable_paise = v_oth,
    taxable_paise = v_rent + v_lab + v_oth,
    cgst_paise = (select coalesce(sum(cgst_paise), 0) from public.invoice_tax_lines where invoice_id = p_invoice_id),
    sgst_paise = (select coalesce(sum(sgst_paise), 0) from public.invoice_tax_lines where invoice_id = p_invoice_id),
    igst_paise = (select coalesce(sum(igst_paise), 0) from public.invoice_tax_lines where invoice_id = p_invoice_id),
    tax_paise = v_tax, total_before_round_paise = v_total, round_off_paise = v_grand - v_total, grand_total_paise = v_grand
  where id = p_invoice_id;
end;
$$;

-- ---------- rent lines ----------
create or replace function public._emit_rent_line(
  p_inv uuid, p_client uuid, p_wh uuid, p_st public.storage_type, p_tmin numeric, p_tmax numeric,
  p_from date, p_to date, p_chg integer, p_free integer, p_vol numeric,
  p_rate_id uuid, p_basis public.rent_basis, p_rate bigint, p_src text)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_days integer := p_to - p_from + 1; v_qty numeric; v_amt bigint; v_disc bigint; t record; v_bp integer;
begin
  select * into t from public.resolve_tax_rule('RENT', p_st, p_to);
  if t.sac_code is null then raise exception 'No tax rule for rent (%)', p_st using errcode = 'WMS23'; end if;
  select coalesce((select rent_discount_bp from public.resolve_rate_terms(p_client, p_wh, p_from)), 0) into v_bp;
  if p_basis = 'PER_M3' then v_qty := p_vol * v_days; else v_qty := p_chg * v_days; end if;
  v_amt := round(v_qty * p_rate)::bigint;
  v_disc := round(v_amt::numeric * v_bp / 10000)::bigint;
  insert into public.invoice_lines (invoice_id, section, line_no, description, storage_type, temp_min, temp_max, from_date, to_date,
      quantity, unit, rate_paise, rate_ids, rate_source, amount_paise, discount_paise, taxable_paise, sac_code, gst_rate_bp, calc_detail)
  values (p_inv, 'RENT', (select coalesce(max(line_no), 0) + 1 from public.invoice_lines where invoice_id = p_inv),
      format('Storage %s%s: %s %s x %s day(s), %s to %s%s', p_st, case when p_tmin is not null then format(' (%s to %s C)', p_tmin, p_tmax) else '' end,
             p_chg, case when p_basis = 'PER_M3' then 'brigades (priced per m3)' else 'brigade(s)' end, v_days, p_from, p_to,
             case when p_free > 0 then format('; %s brigade-day(s) free', p_free) else '' end),
      p_st, p_tmin, p_tmax, p_from, p_to, v_qty, case when p_basis = 'PER_M3' then 'm3-days' else 'brigade-days' end, p_rate,
      array[p_rate_id], p_src, v_amt, v_disc, v_amt - v_disc, t.sac_code, t.gst_rate_bp,
      jsonb_build_object('brigades', p_chg, 'days', v_days, 'free_brigade_days', p_free, 'discount_bp', v_bp));
end;
$$;

create or replace function public._draft_rent_lines(p_inv uuid, p_client uuid, p_wh uuid, p_from date, p_to date)
returns integer language plpgsql security definer set search_path = ''
as $$
declare g record; d record; r record; a record;
  v_n integer := 0; v_chg integer; v_key text; v_min integer;
  rs date; rl date; rkey text; rchg integer; rfree integer; rvol numeric; rid uuid; rbasis public.rent_basis; rrate bigint; rsrc text;
begin
  for g in select distinct o.storage_type, o.temp_min, o.temp_max, o.brigade_type_id from public.daily_occupancy o
           where o.client_id = p_client and o.warehouse_id = p_wh and o.occ_date between p_from and p_to
           order by 1, 2, 3, 4 loop
    rs := null;
    for d in select * from public.daily_occupancy o
             where o.client_id = p_client and o.warehouse_id = p_wh and o.occ_date between p_from and p_to
               and o.storage_type = g.storage_type and o.temp_min is not distinct from g.temp_min and o.temp_max is not distinct from g.temp_max
               and o.brigade_type_id = g.brigade_type_id order by o.occ_date loop
      v_chg := d.brigades - d.free_brigades;
      if v_chg <= 0 then
        if rs is not null then
          perform public._emit_rent_line(p_inv, p_client, p_wh, g.storage_type, g.temp_min, g.temp_max, rs, rl, rchg, rfree, rvol, rid, rbasis, rrate, rsrc);
          v_n := v_n + 1; rs := null;
        end if;
        continue;
      end if;
      select * into r from public.resolve_rent_rate(p_client, p_wh, g.storage_type, g.temp_min, g.temp_max, g.brigade_type_id, d.occ_date, d.brigades);
      if r.rent_rate_id is null then
        raise exception 'No rent rate for % on % (client rate card, group, warehouse or global default)', g.storage_type, d.occ_date using errcode = 'WMS23';
      end if;
      v_key := format('%s|%s|%s', v_chg, r.rent_rate_id, d.volume_m3);
      if rs is not null and rkey = v_key and d.occ_date = rl + 1 then
        rl := d.occ_date; rfree := rfree + d.free_brigades;
      else
        if rs is not null then
          perform public._emit_rent_line(p_inv, p_client, p_wh, g.storage_type, g.temp_min, g.temp_max, rs, rl, rchg, rfree, rvol, rid, rbasis, rrate, rsrc);
          v_n := v_n + 1;
        end if;
        rs := d.occ_date; rl := d.occ_date; rkey := v_key; rchg := v_chg; rfree := d.free_brigades;
        rvol := d.volume_m3 * v_chg / d.brigades; rid := r.rent_rate_id; rbasis := r.basis; rrate := r.rate_paise; rsrc := r.source;
      end if;
    end loop;
    if rs is not null then
      perform public._emit_rent_line(p_inv, p_client, p_wh, g.storage_type, g.temp_min, g.temp_max, rs, rl, rchg, rfree, rvol, rid, rbasis, rrate, rsrc);
      v_n := v_n + 1;
    end if;
  end loop;

  -- Minimum billing days: a Brigade released inside the period that was held for fewer days than the minimum is topped up once.
  for a in
    select z.storage_type st, z.temp_min tmin, z.temp_max tmax, al.brigade_type_id btid, bt.volume_m3 vol, al.id aid, al.end_date edate,
           greatest(coalesce((select t.min_billing_days from public.resolve_rate_terms(p_client, p_wh, al.end_date) t), 0),
                    coalesce((select max(k.min_days) from public.contracts k where k.client_id = p_client and k.warehouse_id = p_wh and k.deleted_at is null
                              and k.status = 'ACTIVE' and k.start_date <= al.end_date and (k.end_date is null or k.end_date >= al.end_date)), 0)) as mind,
           public.alloc_days(al.start_date, al.end_date) as held
    from public.slot_allocations al join public.zones z on z.id = al.zone_id join public.brigade_types bt on bt.id = al.brigade_type_id
    where al.client_id = p_client and al.warehouse_id = p_wh and not al.cancelled and al.min_days_invoice_id is null
      and al.end_date between p_from and p_to
  loop
    if a.held < a.mind then
      select * into r from public.resolve_rent_rate(p_client, p_wh, a.st, a.tmin, a.tmax, a.btid, a.edate, 1);
      if r.rent_rate_id is null then raise exception 'No rent rate for % on %', a.st, a.edate using errcode = 'WMS23'; end if;
      declare t record; v_qty numeric; v_amt bigint; v_disc bigint; v_bp integer;
      begin
        select * into t from public.resolve_tax_rule('RENT', a.st, a.edate);
        select coalesce((select rent_discount_bp from public.resolve_rate_terms(p_client, p_wh, a.edate)), 0) into v_bp;
        v_qty := case when r.basis = 'PER_M3' then a.vol * (a.mind - a.held) else (a.mind - a.held) end;
        v_amt := round(v_qty * r.rate_paise)::bigint; v_disc := round(v_amt::numeric * v_bp / 10000)::bigint;
        insert into public.invoice_lines (invoice_id, section, line_no, description, storage_type, temp_min, temp_max, from_date, to_date, quantity, unit,
            rate_paise, rate_ids, rate_source, amount_paise, discount_paise, taxable_paise, sac_code, gst_rate_bp, allocation_ids, calc_detail)
        values (p_inv, 'RENT', (select coalesce(max(line_no), 0) + 1 from public.invoice_lines where invoice_id = p_inv),
            format('Minimum billing top-up %s: held %s day(s), minimum %s, released %s', a.st, a.held, a.mind, a.edate),
            a.st, a.tmin, a.tmax, a.edate, a.edate, v_qty, case when r.basis = 'PER_M3' then 'm3-days' else 'brigade-days' end, r.rate_paise,
            array[r.rent_rate_id], r.source, v_amt, v_disc, v_amt - v_disc, t.sac_code, t.gst_rate_bp, array[a.aid],
            jsonb_build_object('held_days', a.held, 'minimum_days', a.mind));
        update public.slot_allocations set min_days_invoice_id = p_inv where id = a.aid;
        v_n := v_n + 1;
      end;
    end if;
  end loop;
  return v_n;
end;
$$;

-- ---------- labour lines: one per confirmed receipt / challan, from the Phase 2 labour facts ----------
create or replace function public._draft_labour_lines(p_inv uuid, p_client uuid, p_wh uuid, p_to date)
returns integer language plpgsql security definer set search_path = ''
as $$
declare doc record; e record; r record; t record;
  v_n integer := 0; v_units numeric; v_base bigint; v_adj bigint; v_prem bigint; v_tot bigint; v_disc bigint; v_bp integer;
  v_cold numeric; v_all numeric; v_slots integer; v_parts text; v_detail jsonb; v_ids uuid[]; v_label text;
begin
  for doc in
    select 'INWARD_RECEIPT' as dtype, rc.id, rc.receipt_no as dno, ge.lorry_number, (rc.received_at at time zone 'Asia/Kolkata')::date as dt
    from public.inward_receipts rc join public.gate_entries ge on ge.id = rc.gate_entry_id
    where rc.client_id = p_client and rc.warehouse_id = p_wh and rc.status = 'CONFIRMED' and rc.billed_invoice_id is null
      and (rc.received_at at time zone 'Asia/Kolkata')::date <= p_to
    union all
    select 'DELIVERY_CHALLAN', dc.id, dc.challan_no, ge.lorry_number, (dc.dispatched_at at time zone 'Asia/Kolkata')::date
    from public.delivery_challans dc join public.gate_entries ge on ge.id = dc.gate_entry_id
    where dc.client_id = p_client and dc.warehouse_id = p_wh and dc.status = 'CONFIRMED' and dc.billed_invoice_id is null
      and (dc.dispatched_at at time zone 'Asia/Kolkata')::date <= p_to
    order by 5, 3
  loop
    if not exists (select 1 from public.labour_entries le where le.document_type = doc.dtype and le.document_id = doc.id and not le.cancelled) then continue; end if;
    if doc.dtype = 'INWARD_RECEIPT' then
      select coalesce(sum(l.packages) filter (where l.storage_type in ('CHILLED', 'FROZEN', 'DEEP_FREEZE') or l.required_temp_c < 8), 0), coalesce(sum(l.packages), 0)
        into v_cold, v_all from public.inward_receipt_lines l where l.receipt_id = doc.id;
      select count(distinct m.to_slot_id) into v_slots from public.stock_movements m where m.document_type = 'INWARD_RECEIPT' and m.document_id = doc.id and m.movement_type = 'IN';
    else
      select coalesce(sum(l.packages) filter (where z.storage_type in ('CHILLED', 'FROZEN', 'DEEP_FREEZE')), 0), coalesce(sum(l.packages), 0)
        into v_cold, v_all from public.delivery_challan_lines l join public.brigade_slots s on s.id = l.slot_id join public.zones z on z.id = s.zone_id where l.challan_id = doc.id;
      select count(distinct l.slot_id) into v_slots from public.delivery_challan_lines l where l.challan_id = doc.id;
    end if;
    v_tot := 0; v_parts := ''; v_detail := '[]'::jsonb; v_ids := '{}';
    for e in select * from public.labour_entries le where le.document_type = doc.dtype and le.document_id = doc.id and not le.cancelled order by le.created_at, le.id loop
      select * into r from public.resolve_labour_rate(p_client, p_wh, e.activity, doc.dt);
      if r.labour_rate_id is null then raise exception 'No labour rate for % on % (document %)', e.activity, doc.dt, doc.dno using errcode = 'WMS23'; end if;
      v_units := case r.basis when 'PER_PACKAGE' then e.packages when 'PER_TONNE' then e.tonnes when 'PER_HOUR' then e.workers * e.hours
                              when 'PER_BRIGADE_MOVED' then v_slots else 1 end;
      v_base := round(v_units * r.rate_paise)::bigint;
      v_adj := v_base;
      if e.is_night then v_adj := round(v_adj::numeric * r.night_multiplier_bp / 10000)::bigint; end if;
      if e.is_overtime then v_adj := round(v_adj::numeric * r.overtime_multiplier_bp / 10000)::bigint; end if;
      v_prem := 0;
      if v_all > 0 and v_cold > 0 then
        if r.cold_premium_type = 'PERCENT' then v_prem := round(v_adj::numeric * v_cold * r.cold_premium_value / (v_all * 10000))::bigint;
        elsif r.cold_premium_type = 'AMOUNT' then v_prem := round(v_units * r.cold_premium_value * v_cold / v_all)::bigint; end if;
      end if;
      v_tot := v_tot + v_adj + v_prem;
      v_ids := v_ids || r.labour_rate_id;
      v_label := format('%s %s %s', initcap(lower(e.activity::text)), trim(trailing '.' from trim(trailing '0' from v_units::text)), lower(replace(r.basis::text, 'PER_', '/')));
      v_parts := v_parts || case when v_parts = '' then '' else '; ' end || v_label
                 || case when e.is_night then ' night' else '' end || case when e.is_overtime then ' overtime' else '' end || case when v_prem > 0 then ' +cold premium' else '' end;
      v_detail := v_detail || jsonb_build_object('activity', e.activity, 'basis', r.basis, 'units', v_units, 'rate_paise', r.rate_paise, 'base_paise', v_base,
                   'after_multipliers_paise', v_adj, 'cold_premium_paise', v_prem, 'is_night', e.is_night, 'is_overtime', e.is_overtime, 'source', r.source);
    end loop;
    select * into t from public.resolve_tax_rule('LABOUR', null, doc.dt);
    if t.sac_code is null then raise exception 'No tax rule for labour' using errcode = 'WMS23'; end if;
    select coalesce((select labour_discount_bp from public.resolve_rate_terms(p_client, p_wh, doc.dt)), 0) into v_bp;
    v_disc := round(v_tot::numeric * v_bp / 10000)::bigint;
    insert into public.invoice_lines (invoice_id, section, line_no, description, doc_type, doc_id, doc_no, lorry_number, from_date, to_date, quantity, unit,
        rate_paise, rate_ids, rate_source, amount_paise, discount_paise, taxable_paise, sac_code, gst_rate_bp, calc_detail)
    values (p_inv, 'LABOUR', (select coalesce(max(line_no), 0) + 1 from public.invoice_lines where invoice_id = p_inv),
        format('%s %s, lorry %s: %s', case doc.dtype when 'INWARD_RECEIPT' then 'Inward receipt' else 'Delivery challan' end, doc.dno, doc.lorry_number, v_parts),
        doc.dtype, doc.id, doc.dno, doc.lorry_number, doc.dt, doc.dt, 1, 'document', v_tot, v_ids,
        (select string_agg(x ->> 'source', ' | ') from jsonb_array_elements(v_detail) x), v_tot, v_disc, v_tot - v_disc, t.sac_code, t.gst_rate_bp,
        jsonb_build_object('entries', v_detail, 'cold_packages', v_cold, 'total_packages', v_all, 'discount_bp', v_bp));
    if doc.dtype = 'INWARD_RECEIPT' then update public.inward_receipts set billed_invoice_id = p_inv where id = doc.id;
    else update public.delivery_challans set billed_invoice_id = p_inv where id = doc.id; end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

create or replace function public.generate_invoice_draft(p_client_id uuid, p_warehouse_id uuid, p_from date, p_to date, p_mode public.billing_mode default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare c public.clients; v_id uuid; v_mode public.billing_mode; v_kind text; v_place text; v_n integer := 0;
begin
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'Only an administrator can generate invoices' using errcode = '42501';
  end if;
  select * into c from public.clients where id = p_client_id and deleted_at is null;
  if not found then raise exception 'Client not found' using errcode = 'P0002'; end if;
  if p_to < p_from then raise exception 'The period end is before its start' using errcode = '22023'; end if;
  if p_to >= public.today_ist() then
    raise exception 'Only finished days can be billed: the period must end on or before %', public.today_ist() - 1 using errcode = 'WMS22';
  end if;
  v_mode := coalesce(p_mode, c.billing_mode);
  select k.kind, k.place into v_kind, v_place from public.supply_kind_for(p_client_id) k;
  perform public.snapshot_occupancy_backfill(null, p_to);
  begin
    insert into public.invoices (client_id, warehouse_id, billing_mode, period_from, period_to, supply_kind, place_of_supply, generated_by,
                                 rent_range)
    values (p_client_id, p_warehouse_id, v_mode, p_from, p_to, v_kind, v_place, auth.uid(),
            case when v_mode in ('RENT_ONLY', 'BOTH') then daterange(p_from, p_to, '[]') end)
    returning id into v_id;
  exception when exclusion_violation then
    raise exception 'Rent for part of this period is already on another invoice' using errcode = 'WMS26';
  end;
  if v_mode in ('RENT_ONLY', 'BOTH') then v_n := v_n + public._draft_rent_lines(v_id, p_client_id, p_warehouse_id, p_from, p_to); end if;
  if v_mode in ('LABOUR_ONLY', 'BOTH') then v_n := v_n + public._draft_labour_lines(v_id, p_client_id, p_warehouse_id, p_to); end if;
  if v_n = 0 then raise exception 'Nothing to bill for this client and period' using errcode = 'WMS20'; end if;
  perform public.recalculate_invoice(v_id);
  return v_id;
end;
$$;

-- ---------- draft editing (admin, with a reason) ----------
create or replace function public.fix_invoice_line(p_line_id uuid, p_amount_paise bigint, p_reason text, p_exempt boolean default null, p_exempt_reason text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare l public.invoice_lines;
begin
  if not public.is_admin() then raise exception 'Only an administrator can fix invoice lines' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into l from public.invoice_lines where id = p_line_id for update;
  if not found then raise exception 'Line not found' using errcode = 'P0002'; end if;
  if p_amount_paise is not null and p_amount_paise < 0 then raise exception 'Amount cannot be negative' using errcode = '22023'; end if;
  update public.invoice_lines set
    original_amount_paise = coalesce(original_amount_paise, amount_paise),
    amount_paise = coalesce(p_amount_paise, amount_paise),
    discount_paise = case when p_amount_paise is not null then least(round(p_amount_paise::numeric * coalesce((calc_detail ->> 'discount_bp')::integer, 0) / 10000)::bigint, p_amount_paise) else discount_paise end,
    exempt = coalesce(p_exempt, exempt), exempt_reason = case when coalesce(p_exempt, exempt) then coalesce(p_exempt_reason, exempt_reason) else null end,
    fix_reason = p_reason, fixed_by = auth.uid(), fixed_at = now()
  where id = p_line_id;
  perform public.recalculate_invoice(l.invoice_id);
end;
$$;

create or replace function public.remove_invoice_line(p_line_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = ''
as $$
declare l public.invoice_lines;
begin
  if not public.is_admin() then raise exception 'Only an administrator can remove invoice lines' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into l from public.invoice_lines where id = p_line_id for update;
  if not found then raise exception 'Line not found' using errcode = 'P0002'; end if;
  delete from public.invoice_lines where id = p_line_id;
  if l.doc_type = 'INWARD_RECEIPT' then update public.inward_receipts set billed_invoice_id = null where id = l.doc_id;
  elsif l.doc_type = 'DELIVERY_CHALLAN' then update public.delivery_challans set billed_invoice_id = null where id = l.doc_id; end if;
  if cardinality(l.allocation_ids) > 0 then update public.slot_allocations set min_days_invoice_id = null where id = any (l.allocation_ids); end if;
  perform public.recalculate_invoice(l.invoice_id);
end;
$$;

create or replace function public.add_other_charge(p_invoice_id uuid, p_charge_id uuid, p_description text, p_quantity numeric, p_amount_paise bigint,
                                                   p_reason text, p_sac_code text default null, p_gst_rate_bp integer default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare inv public.invoices; ch public.other_charges; t record; v_id uuid; v_amt bigint; v_sac text; v_rate integer; v_desc text; v_pct integer; v_base text;
begin
  if not public.is_admin() then raise exception 'Only an administrator can add charges' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found or inv.status <> 'DRAFT' then raise exception 'Charges can only be added to a draft' using errcode = 'WMS25'; end if;
  select * into t from public.resolve_tax_rule('OTHER', null, inv.period_to);
  if p_charge_id is not null then
    select * into ch from public.other_charges where id = p_charge_id and deleted_at is null and is_active;
    if not found then raise exception 'Charge not found or inactive' using errcode = 'P0002'; end if;
    v_desc := coalesce(nullif(p_description, ''), ch.name);
    v_sac := coalesce(p_sac_code, ch.sac_code, t.sac_code); v_rate := coalesce(p_gst_rate_bp, ch.gst_rate_bp, t.gst_rate_bp);
    if ch.calc = 'PERCENT' then v_pct := ch.percent_bp; v_base := ch.percent_base; v_amt := 0;
    else v_amt := coalesce(p_amount_paise, round(ch.fixed_amount_paise * coalesce(p_quantity, 1))::bigint); end if;
  else
    if coalesce(trim(p_description), '') = '' or p_amount_paise is null then raise exception 'A manual charge needs a description and an amount' using errcode = '22023'; end if;
    v_desc := p_description; v_amt := p_amount_paise; v_sac := coalesce(p_sac_code, t.sac_code); v_rate := coalesce(p_gst_rate_bp, t.gst_rate_bp);
  end if;
  if v_sac is null or v_rate is null then raise exception 'No tax rule for other charges' using errcode = 'WMS23'; end if;
  insert into public.invoice_lines (invoice_id, section, line_no, description, quantity, unit, rate_paise, amount_paise, discount_paise, taxable_paise, sac_code,
      gst_rate_bp, charge_id, percent_bp, percent_base, manual, fix_reason, fixed_by, fixed_at)
  values (p_invoice_id, 'OTHER', (select coalesce(max(line_no), 0) + 1 from public.invoice_lines where invoice_id = p_invoice_id), v_desc,
      coalesce(p_quantity, 1), 'nos', v_amt, v_amt, 0, v_amt, v_sac, v_rate, p_charge_id, v_pct, v_base, true, p_reason, auth.uid(), now())
  returning id into v_id;
  perform public.recalculate_invoice(p_invoice_id);
  return v_id;
end;
$$;

-- Discarding a draft releases everything it reserved (documents, minimum-day top-ups, rent period).
create or replace function public.discard_draft_invoice(p_invoice_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = ''
as $$
declare inv public.invoices;
begin
  if not public.is_admin() then raise exception 'Only an administrator can discard a draft' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found or inv.status <> 'DRAFT' then raise exception 'Only a draft can be discarded' using errcode = 'WMS25'; end if;
  update public.inward_receipts set billed_invoice_id = null where billed_invoice_id = p_invoice_id;
  update public.delivery_challans set billed_invoice_id = null where billed_invoice_id = p_invoice_id;
  update public.slot_allocations set min_days_invoice_id = null where min_days_invoice_id = p_invoice_id;
  update public.invoices set status = 'CANCELLED', cancel_reason = p_reason, rent_range = null where id = p_invoice_id;
end;
$$;

-- ---------- issue: locks the invoice forever, numbers it inside the same transaction ----------
create or replace function public.issue_invoice(p_invoice_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare inv public.invoices; c public.clients; v_no text; v_today date := public.today_ist(); sup jsonb;
begin
  if not public.is_admin() then raise exception 'Only an administrator can issue invoices' using errcode = '42501'; end if;
  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found then raise exception 'Invoice not found' using errcode = 'P0002'; end if;
  if inv.status <> 'DRAFT' then raise exception 'Invoice is already %', inv.status using errcode = 'WMS25'; end if;
  if not exists (select 1 from public.invoice_lines where invoice_id = inv.id) then raise exception 'The invoice has no lines' using errcode = 'WMS20'; end if;
  perform public.recalculate_invoice(inv.id);
  select * into c from public.clients where id = inv.client_id;
  sup := coalesce(public.setting_json('supplier'), '{}'::jsonb);
  v_no := public.next_doc_number(inv.warehouse_id, 'INV');
  update public.invoices set invoice_no = v_no, status = 'ISSUED', invoice_date = v_today, due_date = v_today + c.payment_terms_days,
    issued_by = auth.uid(), issued_at = now(), supplier_snapshot = sup,
    client_snapshot = jsonb_build_object('name', c.company_name, 'gstin', c.gstin, 'pan', c.pan, 'state_code', c.state_code, 'state', c.state,
        'address', concat_ws(', ', c.address_line1, c.address_line2, c.city, c.district, c.state, c.pincode), 'email', c.email, 'phone', c.phone,
        'gst_exempt', c.gst_exempt)
  where id = inv.id;
  perform public.apply_advances(inv.client_id);
  return v_no;
end;
$$;

-- ---------- e-invoice JSON (IRP schema 1.1 shape). The government portal is NOT called. ----------
create or replace function public.einvoice_json(p_invoice_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare i public.invoices; s jsonb; c jsonb; v_items jsonb; n integer := 0;
begin
  if not (public.is_admin() or public.is_accountant()) then raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into i from public.invoices where id = p_invoice_id;
  if not found or i.status in ('DRAFT', 'CANCELLED') then raise exception 'Only issued invoices can be exported' using errcode = 'WMS25'; end if;
  s := i.supplier_snapshot; c := i.client_snapshot;
  select jsonb_agg(jsonb_build_object('SlNo', (row_number() over (order by t.section, t.sac_code, t.gst_rate_bp))::text, 'PrdDesc', initcap(lower(t.section::text)) || ' services',
         'IsServc', 'Y', 'HsnCd', t.sac_code, 'Qty', 1, 'Unit', 'OTH', 'UnitPrice', t.taxable_paise / 100.0, 'TotAmt', t.taxable_paise / 100.0, 'Discount', 0,
         'AssAmt', t.taxable_paise / 100.0, 'GstRt', t.gst_rate_bp / 100.0, 'IgstAmt', t.igst_paise / 100.0, 'CgstAmt', t.cgst_paise / 100.0, 'SgstAmt', t.sgst_paise / 100.0,
         'TotItemVal', (t.taxable_paise + t.cgst_paise + t.sgst_paise + t.igst_paise) / 100.0) order by t.section, t.sac_code, t.gst_rate_bp)
    into v_items from public.invoice_tax_lines t where t.invoice_id = i.id;
  return jsonb_build_object('Version', '1.1',
    'TranDtls', jsonb_build_object('TaxSch', 'GST', 'SupTyp', case when c ->> 'gstin' is null then 'B2C' else 'B2B' end, 'RegRev', 'N', 'IgstOnIntra', 'N'),
    'DocDtls', jsonb_build_object('Typ', 'INV', 'No', i.invoice_no, 'Dt', to_char(i.invoice_date, 'DD/MM/YYYY')),
    'SellerDtls', jsonb_build_object('Gstin', s ->> 'gstin', 'LglNm', coalesce(nullif(s ->> 'legal_name', ''), s ->> 'name'), 'Addr1', s ->> 'address', 'Loc', s ->> 'state_name', 'Stcd', s ->> 'state_code'),
    'BuyerDtls', jsonb_build_object('Gstin', coalesce(c ->> 'gstin', 'URP'), 'LglNm', c ->> 'name', 'Pos', i.place_of_supply, 'Addr1', c ->> 'address', 'Loc', c ->> 'state', 'Stcd', coalesce(c ->> 'state_code', i.place_of_supply)),
    'ItemList', coalesce(v_items, '[]'::jsonb),
    'ValDtls', jsonb_build_object('AssVal', i.taxable_paise / 100.0, 'CgstVal', i.cgst_paise / 100.0, 'SgstVal', i.sgst_paise / 100.0, 'IgstVal', i.igst_paise / 100.0,
                                  'RndOffAmt', i.round_off_paise / 100.0, 'TotInvVal', i.grand_total_paise / 100.0),
    'Irn', i.irn, 'QrCode', i.qr_code);
end;
$$;

-- >>> 20261117182234_phase3_payments.sql
-- =====================================================================
-- Phase 3: credit/debit notes, payments, ledger, ageing, overdue, credit block, scheduled billing.
-- =====================================================================
create table public.adjustment_notes (
  id uuid primary key default gen_random_uuid(),
  note_no text not null unique,
  kind public.note_kind not null,
  invoice_id uuid not null references public.invoices(id),
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  note_date date not null,
  reason text not null check (length(trim(reason)) > 0),
  supply_kind text not null, place_of_supply text,
  taxable_paise bigint not null, cgst_paise bigint not null default 0, sgst_paise bigint not null default 0, igst_paise bigint not null default 0,
  tax_paise bigint not null, total_before_round_paise bigint not null, round_off_paise bigint not null, grand_total_paise bigint not null,
  paid_paise bigint not null default 0,          -- debit notes: collected so far
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index adjustment_notes_invoice_idx on public.adjustment_notes (invoice_id);
create index adjustment_notes_client_idx on public.adjustment_notes (client_id);
create table public.adjustment_note_lines (
  id uuid primary key default gen_random_uuid(),
  note_id uuid not null references public.adjustment_notes(id),
  section public.invoice_section not null,
  description text not null,
  taxable_paise bigint not null check (taxable_paise > 0),
  sac_code text, gst_rate_bp integer not null,
  exempt boolean not null default false, exempt_reason text,
  cgst_paise bigint not null default 0, sgst_paise bigint not null default 0, igst_paise bigint not null default 0
);
create index adjustment_note_lines_note_idx on public.adjustment_note_lines (note_id);

create or replace function public.notes_guard()
returns trigger language plpgsql set search_path = ''
as $$
declare k text[] := array['paid_paise', 'updated_at'];
begin
  if tg_table_name = 'adjustment_note_lines' or tg_op = 'DELETE' then
    raise exception 'Credit and debit notes cannot be edited or deleted' using errcode = 'WMS25';
  end if;
  if old.grand_total_paise > 0 and (to_jsonb(new) - k) is distinct from (to_jsonb(old) - k) then
    raise exception 'Credit and debit notes cannot be edited' using errcode = 'WMS25';
  end if;
  return new;
end;
$$;
create trigger adjustment_notes_guard before update or delete on public.adjustment_notes for each row execute function public.notes_guard();
create trigger adjustment_note_lines_guard before update or delete on public.adjustment_note_lines for each row execute function public.notes_guard();

create table public.payments (
  id uuid primary key default gen_random_uuid(),
  payment_no text not null unique,
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  amount_paise bigint not null check (amount_paise > 0),
  method public.payment_method not null,
  reference text,
  paid_on date not null,
  external_ref text unique,                     -- e.g. Razorpay payment id: makes webhook retries idempotent
  status text not null default 'RECORDED' check (status in ('RECORDED', 'REVERSED')),
  reversed_reason text, reversed_at timestamptz,
  notes text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index payments_client_idx on public.payments (client_id);
create table public.payment_allocations (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.payments(id),
  doc_type text not null check (doc_type in ('INVOICE', 'DEBIT_NOTE')),
  doc_id uuid not null,
  amount_paise bigint not null check (amount_paise > 0),
  created_at timestamptz not null default now()
);
create index payment_allocations_payment_idx on public.payment_allocations (payment_id);
create index payment_allocations_doc_idx on public.payment_allocations (doc_type, doc_id);
create trigger set_updated_at before update on public.payments for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.adjustment_notes for each row execute function public.set_updated_at();

create table public.reminder_queue (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  client_id uuid not null references public.clients(id),
  days_after_due integer not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'SENT', 'FAILED', 'SKIPPED')),
  error text, created_at timestamptz not null default now(), sent_at timestamptz,
  unique (invoice_id, days_after_due)
);
create table public.billing_job_log (
  id bigint generated always as identity primary key,
  job text not null, client_id uuid, warehouse_id uuid, ok boolean not null, message text, created_at timestamptz not null default now()
);

-- ---------- invoice payment state ----------
create or replace function public.refresh_invoice_state(p_invoice_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare i public.invoices; v_out bigint;
begin
  select * into i from public.invoices where id = p_invoice_id;
  if not found or i.status in ('DRAFT', 'CANCELLED') then return; end if;
  v_out := i.grand_total_paise - i.paid_paise - i.credit_paise;
  update public.invoices set status = case when v_out <= 0 then 'PAID'::public.invoice_status
                                           when i.due_date < public.today_ist() then 'OVERDUE'::public.invoice_status
                                           when i.paid_paise + i.credit_paise > 0 then 'PARTIALLY_PAID'::public.invoice_status
                                           else 'ISSUED'::public.invoice_status end
  where id = p_invoice_id;
end;
$$;

create or replace function public._doc_outstanding(p_type text, p_id uuid)
returns bigint language sql stable security definer set search_path = ''
as $$
  select case p_type when 'INVOICE' then (select i.grand_total_paise - i.paid_paise - i.credit_paise from public.invoices i where i.id = p_id)
                     else (select n.grand_total_paise - n.paid_paise from public.adjustment_notes n where n.id = p_id and n.kind = 'DEBIT') end
$$;

create or replace function public._allocate_to(p_payment uuid, p_type text, p_id uuid, p_max bigint)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_out bigint := public._doc_outstanding(p_type, p_id); v_take bigint;
begin
  v_take := least(coalesce(v_out, 0), p_max);
  if v_take <= 0 then return 0; end if;
  insert into public.payment_allocations (payment_id, doc_type, doc_id, amount_paise) values (p_payment, p_type, p_id, v_take);
  if p_type = 'INVOICE' then update public.invoices set paid_paise = paid_paise + v_take where id = p_id; perform public.refresh_invoice_state(p_id);
  else update public.adjustment_notes set paid_paise = paid_paise + v_take where id = p_id; end if;
  return v_take;
end;
$$;

-- Oldest open invoice / debit note first.
create or replace function public._allocate_fifo(p_payment uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare pay public.payments; v_left bigint; d record;
begin
  select * into pay from public.payments where id = p_payment and status = 'RECORDED';
  if not found then return; end if;
  v_left := pay.amount_paise - coalesce((select sum(amount_paise) from public.payment_allocations where payment_id = p_payment), 0);
  for d in
    select 'INVOICE' t, i.id, i.invoice_date dt, i.issued_at ts from public.invoices i
      where i.client_id = pay.client_id and i.status in ('ISSUED', 'PARTIALLY_PAID', 'OVERDUE') and i.grand_total_paise - i.paid_paise - i.credit_paise > 0
    union all
    select 'DEBIT_NOTE', n.id, n.note_date, n.created_at from public.adjustment_notes n
      where n.client_id = pay.client_id and n.kind = 'DEBIT' and n.grand_total_paise - n.paid_paise > 0
    order by 3, 4
  loop
    exit when v_left <= 0;
    v_left := v_left - public._allocate_to(p_payment, d.t, d.id, v_left);
  end loop;
end;
$$;

create or replace function public.apply_advances(p_client_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare p record;
begin
  for p in select id from public.payments where client_id = p_client_id and status = 'RECORDED'
           and amount_paise > coalesce((select sum(a.amount_paise) from public.payment_allocations a where a.payment_id = payments.id), 0)
           order by paid_on, created_at loop
    perform public._allocate_fifo(p.id);
  end loop;
end;
$$;

create or replace function public.record_payment(p_client_id uuid, p_warehouse_id uuid, p_amount_paise bigint, p_method public.payment_method,
    p_reference text, p_paid_on date, p_invoice_id uuid default null, p_external_ref text default null, p_notes text default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_dep bigint;
begin
  if auth.uid() is not null and not public.is_admin() then raise exception 'Only an administrator can record payments' using errcode = '42501'; end if;
  if p_amount_paise is null or p_amount_paise <= 0 then raise exception 'The amount must be positive' using errcode = '22023'; end if;
  if not exists (select 1 from public.clients where id = p_client_id and deleted_at is null) then raise exception 'Client not found' using errcode = 'P0002'; end if;
  if p_external_ref is not null then
    select id into v_id from public.payments where external_ref = p_external_ref;
    if found then return v_id; end if;                    -- webhook retry: already recorded
  end if;
  if p_method = 'DEPOSIT_ADJUSTMENT' then
    v_dep := coalesce((select sum(security_deposit_paise) from public.contracts where client_id = p_client_id and deleted_at is null and status = 'ACTIVE'), 0)
           - coalesce((select sum(amount_paise) from public.payments where client_id = p_client_id and method = 'DEPOSIT_ADJUSTMENT' and status = 'RECORDED'), 0);
    if p_amount_paise > v_dep then raise exception 'Only % paise of the security deposit is left to adjust', v_dep using errcode = 'WMS27'; end if;
  end if;
  insert into public.payments (payment_no, client_id, warehouse_id, amount_paise, method, reference, paid_on, external_ref, notes)
  values (public.next_doc_number(p_warehouse_id, 'PAY'), p_client_id, p_warehouse_id, p_amount_paise, p_method, nullif(p_reference, ''), p_paid_on, p_external_ref, p_notes)
  returning id into v_id;
  if p_invoice_id is not null then
    if not exists (select 1 from public.invoices where id = p_invoice_id and client_id = p_client_id) then raise exception 'Invoice does not belong to this client' using errcode = '22023'; end if;
    perform public._allocate_to(v_id, 'INVOICE', p_invoice_id, p_amount_paise);   -- the rest stays as an advance
  else
    perform public._allocate_fifo(v_id);
  end if;
  return v_id;
end;
$$;

create or replace function public.reverse_payment(p_payment_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = ''
as $$
declare pay public.payments; a record;
begin
  if not public.is_admin() then raise exception 'Only an administrator can reverse a payment' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into pay from public.payments where id = p_payment_id for update;
  if not found or pay.status <> 'RECORDED' then raise exception 'Payment not found or already reversed' using errcode = 'WMS03'; end if;
  for a in select * from public.payment_allocations where payment_id = p_payment_id loop
    if a.doc_type = 'INVOICE' then update public.invoices set paid_paise = paid_paise - a.amount_paise where id = a.doc_id; perform public.refresh_invoice_state(a.doc_id);
    else update public.adjustment_notes set paid_paise = paid_paise - a.amount_paise where id = a.doc_id; end if;
  end loop;
  delete from public.payment_allocations where payment_id = p_payment_id;
  update public.payments set status = 'REVERSED', reversed_reason = p_reason, reversed_at = now() where id = p_payment_id;
end;
$$;

-- ---------- credit / debit notes (same sections and tax split as the invoice) ----------
-- p_lines: [{section, description, taxable_paise, sac_code?, gst_rate_bp?}]. For a CREDIT note with no lines the whole invoice is reversed.
create or replace function public.issue_adjustment_note(p_invoice_id uuid, p_kind public.note_kind, p_reason text, p_lines jsonb default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare inv public.invoices; v_id uuid; v_no text; x jsonb; t record; s record; v_sec public.invoice_section; v_tax bigint; v_tot bigint; v_grand bigint; v_ex boolean;
  v_taxable bigint := 0; v_c bigint := 0; v_s bigint := 0; v_i bigint := 0; v_sac text; v_rate integer; v_amt bigint; v_exr text;
begin
  if not public.is_admin() then raise exception 'Only an administrator can issue credit or debit notes' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found or inv.status in ('DRAFT', 'CANCELLED') then raise exception 'Notes can only be raised against an issued invoice' using errcode = 'WMS25'; end if;
  v_ex := coalesce((inv.client_snapshot ->> 'gst_exempt')::boolean, false);
  v_exr := (select coalesce(c.gst_exempt_reason, 'Exempt') from public.clients c where c.id = inv.client_id);
  if p_lines is null then
    if p_kind <> 'CREDIT' then raise exception 'A debit note needs its lines' using errcode = '22023'; end if;
    p_lines := (select jsonb_agg(jsonb_build_object('section', tl.section, 'description', 'Reversal of ' || lower(tl.section::text) || ' charges',
                'taxable_paise', tl.taxable_paise, 'sac_code', tl.sac_code, 'gst_rate_bp', tl.gst_rate_bp)) from public.invoice_tax_lines tl where tl.invoice_id = inv.id and tl.taxable_paise > 0);
  end if;
  if p_lines is null or jsonb_array_length(p_lines) = 0 then raise exception 'The note has no lines' using errcode = 'WMS20'; end if;
  v_no := public.next_doc_number(inv.warehouse_id, case p_kind when 'CREDIT' then 'CN' else 'DN' end);
  insert into public.adjustment_notes (note_no, kind, invoice_id, client_id, warehouse_id, note_date, reason, supply_kind, place_of_supply,
      taxable_paise, tax_paise, total_before_round_paise, round_off_paise, grand_total_paise)
  values (v_no, p_kind, inv.id, inv.client_id, inv.warehouse_id, public.today_ist(), p_reason, inv.supply_kind, inv.place_of_supply, 0, 0, 0, 0, 0) returning id into v_id;
  for x in select e from jsonb_array_elements(p_lines) e loop
    v_sec := (x ->> 'section')::public.invoice_section; v_amt := (x ->> 'taxable_paise')::bigint;
    select * into t from public.resolve_tax_rule(v_sec, null, public.today_ist());
    v_sac := coalesce(x ->> 'sac_code', t.sac_code); v_rate := coalesce((x ->> 'gst_rate_bp')::integer, t.gst_rate_bp);
    if v_rate is null then raise exception 'No tax rule for %', v_sec using errcode = 'WMS23'; end if;
    select * into s from public.gst_split(v_amt, v_rate, inv.supply_kind, v_ex);
    insert into public.adjustment_note_lines (note_id, section, description, taxable_paise, sac_code, gst_rate_bp, exempt, exempt_reason, cgst_paise, sgst_paise, igst_paise)
    values (v_id, v_sec, coalesce(nullif(x ->> 'description', ''), initcap(lower(v_sec::text))), v_amt, v_sac, case when v_ex then 0 else v_rate end, v_ex, case when v_ex then v_exr end, s.cgst, s.sgst, s.igst);
    v_taxable := v_taxable + v_amt; v_c := v_c + s.cgst; v_s := v_s + s.sgst; v_i := v_i + s.igst;
  end loop;
  v_tax := v_c + v_s + v_i; v_tot := v_taxable + v_tax; v_grand := ((v_tot + 50) / 100) * 100;
  if p_kind = 'CREDIT' and v_grand > inv.grand_total_paise - inv.credit_paise then
    raise exception 'The credit note (% paise) exceeds what is left to credit on this invoice', v_grand using errcode = 'WMS28';
  end if;
  update public.adjustment_notes set taxable_paise = v_taxable, cgst_paise = v_c, sgst_paise = v_s, igst_paise = v_i, tax_paise = v_tax,
         total_before_round_paise = v_tot, round_off_paise = v_grand - v_tot, grand_total_paise = v_grand where id = v_id;
  if p_kind = 'CREDIT' then
    update public.invoices set credit_paise = credit_paise + v_grand where id = inv.id;
    perform public.refresh_invoice_state(inv.id);
  else
    perform public.apply_advances(inv.client_id);
  end if;
  return v_id;
end;
$$;

-- ---------- ledger and ageing (security invoker: row level security decides what each role sees) ----------
create or replace function public.client_ledger(p_client_id uuid, p_from date default null, p_to date default null)
returns table (entry_date date, doc_type text, doc_no text, description text, debit_paise bigint, credit_paise bigint, balance_paise bigint, doc_id uuid)
language sql stable set search_path = ''
as $$
  with e as (
    select i.invoice_date d, i.issued_at ts, 'INVOICE'::text t, i.invoice_no n, format('Invoice %s to %s', i.period_from, i.period_to) ds, i.grand_total_paise db, 0::bigint cr, i.id
      from public.invoices i where i.client_id = p_client_id and i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE')
    union all select n.note_date, n.created_at, case n.kind when 'DEBIT' then 'DEBIT_NOTE' else 'CREDIT_NOTE' end, n.note_no, n.reason,
        case when n.kind = 'DEBIT' then n.grand_total_paise else 0 end, case when n.kind = 'CREDIT' then n.grand_total_paise else 0 end, n.id
      from public.adjustment_notes n where n.client_id = p_client_id
    union all select p.paid_on, p.created_at, 'PAYMENT', p.payment_no, concat_ws(' ', p.method::text, p.reference), 0, p.amount_paise, p.id
      from public.payments p where p.client_id = p_client_id
    union all select p.reversed_at::date, p.reversed_at, 'PAYMENT_REVERSAL', p.payment_no, p.reversed_reason, p.amount_paise, 0, p.id
      from public.payments p where p.client_id = p_client_id and p.status = 'REVERSED'
  ), o as (select e.*, sum(e.db - e.cr) over (order by e.d, e.ts, e.id) bal from e)
  select o.d, o.t, o.n, o.ds, o.db, o.cr, o.bal::bigint, o.id from o
  where (p_from is null or o.d >= p_from) and (p_to is null or o.d <= p_to) order by o.d, o.ts, o.id
$$;

-- Ageing by days since the invoice (or debit note) date.
create or replace function public.ageing_report(p_as_of date default null)
returns table (client_id uuid, client_name text, b0_30 bigint, b31_60 bigint, b61_90 bigint, b90_plus bigint, outstanding_paise bigint, advance_paise bigint, net_paise bigint)
language sql stable set search_path = ''
as $$
  with d as (
    select i.client_id, coalesce(p_as_of, public.today_ist()) - i.invoice_date age, i.grand_total_paise - i.paid_paise - i.credit_paise o
      from public.invoices i where i.status in ('ISSUED', 'PARTIALLY_PAID', 'OVERDUE')
    union all
    select n.client_id, coalesce(p_as_of, public.today_ist()) - n.note_date, n.grand_total_paise - n.paid_paise from public.adjustment_notes n where n.kind = 'DEBIT'
  ), a as (
    select b.client_id, sum(b.amount_paise - coalesce((select sum(x.amount_paise) from public.payment_allocations x where x.payment_id = b.id), 0)) adv
      from public.payments b where b.status = 'RECORDED' group by b.client_id
  ), s as (
    select d.client_id, coalesce(sum(d.o) filter (where d.age <= 30), 0) a1, coalesce(sum(d.o) filter (where d.age between 31 and 60), 0) a2,
           coalesce(sum(d.o) filter (where d.age between 61 and 90), 0) a3, coalesce(sum(d.o) filter (where d.age > 90), 0) a4, coalesce(sum(d.o), 0) tot
      from d where d.o > 0 group by d.client_id
  )
  select c.id, c.company_name, coalesce(s.a1, 0), coalesce(s.a2, 0), coalesce(s.a3, 0), coalesce(s.a4, 0), coalesce(s.tot, 0), coalesce(a.adv, 0),
         coalesce(s.tot, 0) - coalesce(a.adv, 0)
  from public.clients c left join s on s.client_id = c.id left join a on a.client_id = c.id
  where coalesce(s.tot, 0) > 0 or coalesce(a.adv, 0) > 0 order by c.company_name
$$;

-- ---------- overdue and reminders ----------
create or replace function public.mark_overdue_invoices()
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_n integer; v_cfg jsonb := coalesce(public.setting_json('reminders'), '{"enabled":true,"days_after_due":[1,7,15]}'::jsonb); d integer;
begin
  if auth.uid() is not null and not public.is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  update public.invoices set status = 'OVERDUE'
   where status in ('ISSUED', 'PARTIALLY_PAID') and due_date < public.today_ist() and grand_total_paise - paid_paise - credit_paise > 0;
  get diagnostics v_n = row_count;
  if coalesce((v_cfg ->> 'enabled')::boolean, true) then
    for d in select (e)::integer from jsonb_array_elements_text(v_cfg -> 'days_after_due') e loop
      insert into public.reminder_queue (invoice_id, client_id, days_after_due)
      select i.id, i.client_id, d from public.invoices i
      where i.status = 'OVERDUE' and public.today_ist() - i.due_date >= d
      on conflict (invoice_id, days_after_due) do nothing;
    end loop;
  end if;
  return v_n;
end;
$$;

-- ---------- credit block (setting) with an admin override ----------
create or replace function public.billing_block_reason(p_client_id uuid)
returns text language plpgsql stable security definer set search_path = ''
as $$
declare cfg jsonb := coalesce(public.setting_json('billing_block'), '{}'::jsonb); c public.clients; v_out bigint; v_days integer;
begin
  if not coalesce((cfg ->> 'enabled')::boolean, false) then return null; end if;
  if auth.uid() is not null and not (public.is_admin() or public.is_accountant() or public.current_app_role() = 'WAREHOUSE_MANAGER' or public.is_my_client(p_client_id)) then return null; end if;
  select * into c from public.clients where id = p_client_id;
  if not found or (c.billing_override_until is not null and c.billing_override_until >= public.today_ist()) then return null; end if;
  select coalesce(sum(i.grand_total_paise - i.paid_paise - i.credit_paise), 0) into v_out from public.invoices i where i.client_id = p_client_id and i.status in ('ISSUED', 'PARTIALLY_PAID', 'OVERDUE');
  v_out := v_out + coalesce((select sum(n.grand_total_paise - n.paid_paise) from public.adjustment_notes n where n.client_id = p_client_id and n.kind = 'DEBIT'), 0);
  v_out := v_out - coalesce((select sum(p.amount_paise - coalesce((select sum(a.amount_paise) from public.payment_allocations a where a.payment_id = p.id), 0))
                             from public.payments p where p.client_id = p_client_id and p.status = 'RECORDED'), 0);
  if coalesce((cfg ->> 'block_over_credit_limit')::boolean, true) and c.credit_limit_paise > 0 and v_out > c.credit_limit_paise then
    return format('Outstanding %s paise is over the credit limit of %s paise', v_out, c.credit_limit_paise);
  end if;
  v_days := coalesce((cfg ->> 'overdue_days')::integer, 30);
  if exists (select 1 from public.invoices i where i.client_id = p_client_id and i.status = 'OVERDUE' and public.today_ist() - i.due_date > v_days) then
    return format('An invoice is overdue by more than %s days', v_days);
  end if;
  return null;
end;
$$;

create or replace function public.set_billing_override(p_client_id uuid, p_until date, p_reason text)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Only an administrator can override the credit block' using errcode = '42501'; end if;
  if p_until is not null and coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required' using errcode = 'WMS08'; end if;
  update public.clients set billing_override_until = p_until, billing_override_reason = case when p_until is null then null else p_reason end where id = p_client_id;
end;
$$;

-- ---------- scheduled draft generation (cron) ----------
create or replace function public.generate_scheduled_drafts(p_today date default null)
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_today date := coalesce(p_today, public.today_ist()); r record; v_from date; v_to date; v_n integer := 0;
begin
  if auth.uid() is not null and not public.is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  for r in select distinct c.id cid, c.billing_cycle cyc, k.warehouse_id wid from public.clients c
           join public.contracts k on k.client_id = c.id and k.deleted_at is null and k.status = 'ACTIVE'
           where c.deleted_at is null and c.status = 'ACTIVE' and c.billing_cycle <> 'ON_DEMAND' loop
    v_from := null;
    if r.cyc = 'WEEKLY' and extract(isodow from v_today) = 1 then v_from := v_today - 7; v_to := v_today - 1;
    elsif r.cyc = 'MONTHLY' and extract(day from v_today) = 1 then v_from := (v_today - interval '1 month')::date; v_to := v_today - 1; end if;
    continue when v_from is null;
    if exists (select 1 from public.invoices i where i.client_id = r.cid and i.warehouse_id = r.wid and i.status <> 'CANCELLED' and i.period_from = v_from and i.period_to = v_to) then continue; end if;
    begin
      perform public.generate_invoice_draft(r.cid, r.wid, v_from, v_to);
      v_n := v_n + 1;
      insert into public.billing_job_log (job, client_id, warehouse_id, ok, message) values ('drafts', r.cid, r.wid, true, format('%s to %s', v_from, v_to));
    exception when others then
      insert into public.billing_job_log (job, client_id, warehouse_id, ok, message) values ('drafts', r.cid, r.wid, sqlerrm like 'Nothing to bill%', sqlerrm);
    end;
  end loop;
  return v_n;
end;
$$;

-- 00:30 India = 19:00 UTC (overdue), 00:40 India = 19:10 UTC (drafts). pg_cron schedules are UTC.
do $$ begin perform cron.unschedule('wms-mark-overdue'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('wms-generate-invoices'); exception when others then null; end $$;
select cron.schedule('wms-mark-overdue', '0 19 * * *', $cron$select public.mark_overdue_invoices()$cron$);
select cron.schedule('wms-generate-invoices', '10 19 * * *', $cron$select public.generate_scheduled_drafts()$cron$);

-- >>> 20261117182308_phase3_reports_security.sql
-- =====================================================================
-- Phase 3: reports and exports, RLS, audit, grants.
-- Reports are SECURITY INVOKER: row level security decides what each role sees (managers: own warehouses only).
-- =====================================================================
create or replace function public._rupees(p bigint) returns text language sql immutable set search_path = ''
as $$ select to_char(p / 100.0, 'FM999999999990.00') $$;

create or replace function public.report_revenue(p_from date, p_to date, p_group text default 'month')
returns table (bucket text, rent_paise bigint, labour_paise bigint, other_paise bigint, tax_paise bigint, total_paise bigint)
language sql stable set search_path = ''
as $$
  with f as (
    select i.invoice_date d, i.client_id, i.warehouse_id, i.rent_taxable_paise r, i.labour_taxable_paise l, i.other_taxable_paise o, i.tax_paise t, i.grand_total_paise g
      from public.invoices i where i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.invoice_date between p_from and p_to
    union all
    select n.note_date, n.client_id, n.warehouse_id,
           (case n.kind when 'CREDIT' then -1 else 1 end) * coalesce((select sum(x.taxable_paise) from public.adjustment_note_lines x where x.note_id = n.id and x.section = 'RENT'), 0),
           (case n.kind when 'CREDIT' then -1 else 1 end) * coalesce((select sum(x.taxable_paise) from public.adjustment_note_lines x where x.note_id = n.id and x.section = 'LABOUR'), 0),
           (case n.kind when 'CREDIT' then -1 else 1 end) * coalesce((select sum(x.taxable_paise) from public.adjustment_note_lines x where x.note_id = n.id and x.section = 'OTHER'), 0),
           (case n.kind when 'CREDIT' then -1 else 1 end) * n.tax_paise, (case n.kind when 'CREDIT' then -1 else 1 end) * n.grand_total_paise
      from public.adjustment_notes n where n.note_date between p_from and p_to)
  select case p_group when 'client' then c.company_name when 'warehouse' then w.code || ' · ' || w.name else to_char(f.d, 'YYYY-MM') end b,
         sum(f.r)::bigint, sum(f.l)::bigint, sum(f.o)::bigint, sum(f.t)::bigint, sum(f.g)::bigint
  from f join public.clients c on c.id = f.client_id join public.warehouses w on w.id = f.warehouse_id
  group by 1 order by 1
$$;

create or replace function public.report_utilisation(p_from date, p_to date)
returns table (warehouse_id uuid, warehouse text, held_brigade_days bigint, billed_brigade_days bigint, available_brigade_days bigint, utilisation_bp integer)
language sql stable set search_path = ''
as $$
  select w.id, w.code || ' · ' || w.name,
         coalesce((select sum(o.brigades) from public.daily_occupancy o where o.warehouse_id = w.id and o.occ_date between p_from and p_to), 0)::bigint,
         coalesce((select sum(o.brigades - o.free_brigades) from public.daily_occupancy o where o.warehouse_id = w.id and o.occ_date between p_from and p_to
                   and exists (select 1 from public.invoices i where i.client_id = o.client_id and i.warehouse_id = o.warehouse_id
                               and i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.rent_range @> o.occ_date)), 0)::bigint,
         ((select count(*) from public.brigade_slots s where s.warehouse_id = w.id and s.deleted_at is null) * (p_to - p_from + 1))::bigint,
         case when (select count(*) from public.brigade_slots s where s.warehouse_id = w.id and s.deleted_at is null) = 0 then 0
              else (coalesce((select sum(o.brigades) from public.daily_occupancy o where o.warehouse_id = w.id and o.occ_date between p_from and p_to), 0) * 10000
                    / ((select count(*) from public.brigade_slots s where s.warehouse_id = w.id and s.deleted_at is null) * (p_to - p_from + 1)))::integer end
  from public.warehouses w where w.deleted_at is null order by 2
$$;

-- GSTR-1 style sales register: invoices (B2B with GSTIN, B2C without) and credit / debit notes, one row per section and tax rate.
create or replace function public.gstr1_register(p_from date, p_to date)
returns table (category text, doc_type text, doc_no text, doc_date date, party_name text, gstin text, place_of_supply text, section text,
               sac_code text, gst_rate_bp integer, taxable_paise bigint, cgst_paise bigint, sgst_paise bigint, igst_paise bigint, exempt_reason text)
language sql stable set search_path = ''
as $$
  select case when i.client_snapshot ->> 'gstin' is null then 'B2C' else 'B2B' end, 'INVOICE', i.invoice_no, i.invoice_date, i.client_snapshot ->> 'name', i.client_snapshot ->> 'gstin',
         i.place_of_supply, t.section::text, t.sac_code, t.gst_rate_bp, t.taxable_paise, t.cgst_paise, t.sgst_paise, t.igst_paise, t.exempt_reason
  from public.invoices i join public.invoice_tax_lines t on t.invoice_id = i.id
  where i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.invoice_date between p_from and p_to
  union all
  select case when c.gstin is null then 'B2C' else 'B2B' end, case n.kind when 'CREDIT' then 'CREDIT_NOTE' else 'DEBIT_NOTE' end, n.note_no, n.note_date, c.company_name, c.gstin,
         n.place_of_supply, l.section::text, l.sac_code, l.gst_rate_bp, l.taxable_paise, l.cgst_paise, l.sgst_paise, l.igst_paise, l.exempt_reason
  from public.adjustment_notes n join public.adjustment_note_lines l on l.note_id = n.id join public.clients c on c.id = n.client_id
  where n.note_date between p_from and p_to
  order by 4, 3, 8
$$;

-- Tally-compatible XML (Import Data -> Vouchers): sales vouchers for invoices, receipt vouchers for payments.
create or replace function public.tally_export_xml(p_from date, p_to date)
returns text language plpgsql stable set search_path = ''
as $$
declare v text := ''; i record; p record;
begin
  if not (public.is_admin() or public.is_accountant()) then raise exception 'Not allowed' using errcode = '42501'; end if;
  for i in select * from public.invoices where status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and invoice_date between p_from and p_to order by invoice_date, invoice_no loop
    v := v || xmlelement(name "TALLYMESSAGE", xmlattributes('TallyUDF' as "xmlns:UDF"), xmlelement(name "VOUCHER", xmlattributes('Sales' as "VCHTYPE", 'Create' as "ACTION"),
      xmlelement(name "DATE", to_char(i.invoice_date, 'YYYYMMDD')), xmlelement(name "VOUCHERTYPENAME", 'Sales'), xmlelement(name "VOUCHERNUMBER", i.invoice_no),
      xmlelement(name "PARTYLEDGERNAME", i.client_snapshot ->> 'name'), xmlelement(name "NARRATION", format('Invoice for %s to %s', i.period_from, i.period_to)),
      xmlelement(name "ALLLEDGERENTRIES.LIST", xmlelement(name "LEDGERNAME", i.client_snapshot ->> 'name'), xmlelement(name "ISDEEMEDPOSITIVE", 'Yes'), xmlelement(name "AMOUNT", '-' || public._rupees(i.grand_total_paise))),
      (select xmlagg(xmlelement(name "ALLLEDGERENTRIES.LIST", xmlelement(name "LEDGERNAME", x.n), xmlelement(name "ISDEEMEDPOSITIVE", 'No'), xmlelement(name "AMOUNT", public._rupees(x.a))))
         from (values ('Warehouse Rent', i.rent_taxable_paise), ('Labour Charges', i.labour_taxable_paise), ('Other Charges', i.other_taxable_paise),
                      ('CGST', i.cgst_paise), ('SGST', i.sgst_paise), ('IGST', i.igst_paise), ('Round Off', i.round_off_paise)) x(n, a) where x.a <> 0)))::text;
  end loop;
  for p in select pm.*, c.company_name from public.payments pm join public.clients c on c.id = pm.client_id where pm.status = 'RECORDED' and pm.paid_on between p_from and p_to order by pm.paid_on, pm.payment_no loop
    v := v || xmlelement(name "TALLYMESSAGE", xmlattributes('TallyUDF' as "xmlns:UDF"), xmlelement(name "VOUCHER", xmlattributes('Receipt' as "VCHTYPE", 'Create' as "ACTION"),
      xmlelement(name "DATE", to_char(p.paid_on, 'YYYYMMDD')), xmlelement(name "VOUCHERTYPENAME", 'Receipt'), xmlelement(name "VOUCHERNUMBER", p.payment_no),
      xmlelement(name "PARTYLEDGERNAME", p.company_name), xmlelement(name "NARRATION", concat_ws(' ', p.method::text, p.reference)),
      xmlelement(name "ALLLEDGERENTRIES.LIST", xmlelement(name "LEDGERNAME", p.company_name), xmlelement(name "ISDEEMEDPOSITIVE", 'No'), xmlelement(name "AMOUNT", public._rupees(p.amount_paise))),
      xmlelement(name "ALLLEDGERENTRIES.LIST", xmlelement(name "LEDGERNAME", case when p.method = 'CASH' then 'Cash' else 'Bank Account' end), xmlelement(name "ISDEEMEDPOSITIVE", 'Yes'), xmlelement(name "AMOUNT", '-' || public._rupees(p.amount_paise)))))::text;
  end loop;
  return '<ENVELOPE><HEADER><TALLYREQUEST>Import Data</TALLYREQUEST></HEADER><BODY><IMPORTDATA><REQUESTDESC><REPORTNAME>Vouchers</REPORTNAME></REQUESTDESC><REQUESTDATA>' || v || '</REQUESTDATA></IMPORTDATA></BODY></ENVELOPE>';
end;
$$;

-- ---------- RLS ----------
alter table public.invoices            enable row level security;
alter table public.invoice_lines       enable row level security;
alter table public.invoice_tax_lines   enable row level security;
alter table public.adjustment_notes    enable row level security;
alter table public.adjustment_note_lines enable row level security;
alter table public.payments            enable row level security;
alter table public.payment_allocations enable row level security;
alter table public.reminder_queue      enable row level security;
alter table public.billing_job_log     enable row level security;

-- drafts are visible to admin and accountant only; issued invoices to their warehouse managers and their client
create policy invoices_select on public.invoices for select to authenticated
  using (public.is_admin() or public.is_accountant()
         or (status not in ('DRAFT', 'CANCELLED') and (public.manages_warehouse(warehouse_id) or public.is_my_client(client_id))));
create policy invoice_lines_select on public.invoice_lines for select to authenticated using (exists (select 1 from public.invoices i where i.id = invoice_id));
create policy invoice_tax_lines_select on public.invoice_tax_lines for select to authenticated using (exists (select 1 from public.invoices i where i.id = invoice_id));
create policy adjustment_notes_select on public.adjustment_notes for select to authenticated using (public.can_view_billing(warehouse_id, client_id));
create policy adjustment_note_lines_select on public.adjustment_note_lines for select to authenticated using (exists (select 1 from public.adjustment_notes n where n.id = note_id));
create policy payments_select on public.payments for select to authenticated using (public.can_view_billing(warehouse_id, client_id));
create policy payment_allocations_select on public.payment_allocations for select to authenticated using (exists (select 1 from public.payments p where p.id = payment_id));
create policy reminder_queue_select on public.reminder_queue for select to authenticated using (public.is_admin() or public.is_accountant());
create policy billing_job_log_select on public.billing_job_log for select to authenticated using (public.is_admin() or public.is_accountant());

-- ---------- private bucket for invoice PDFs (generated in the browser, e-mailed by an Edge Function) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('invoices', 'invoices', false, 5242880, array['application/pdf']) on conflict (id) do nothing;
create policy wms_invoices_insert on storage.objects for insert to authenticated with check (bucket_id = 'invoices' and (public.is_admin() or public.is_accountant()));
create policy wms_invoices_update on storage.objects for update to authenticated using (bucket_id = 'invoices' and public.is_admin()) with check (bucket_id = 'invoices' and public.is_admin());
create policy wms_invoices_select on storage.objects for select to authenticated using (bucket_id = 'invoices' and (public.is_admin() or public.is_accountant()
  or exists (select 1 from public.invoices i where i.pdf_path = name and (public.manages_warehouse(i.warehouse_id) or public.is_my_client(i.client_id)))));

-- ---------- audit: every create, update, issue and cancel ----------
do $$
declare t text;
begin
  foreach t in array array['client_groups', 'tax_rules', 'other_charges', 'rate_cards', 'rent_rates', 'labour_rates', 'invoices', 'invoice_lines',
                           'adjustment_notes', 'adjustment_note_lines', 'payments', 'payment_allocations'] loop
    execute format('create trigger audit_row_change after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end $$;

-- ---------- grants ----------
revoke all on all tables in schema public from anon;
revoke insert, update, delete on public.daily_occupancy, public.occupancy_runs, public.invoices, public.invoice_lines, public.invoice_tax_lines,
  public.adjustment_notes, public.adjustment_note_lines, public.payments, public.payment_allocations, public.reminder_queue, public.billing_job_log from authenticated;
revoke execute on all functions in schema public from anon, public;
do $$
declare f text;
begin
  foreach f in array array[
    'rates_guard()', 'invoices_guard()', 'invoice_children_guard()', 'notes_guard()', '_emit_rent_line(uuid, uuid, uuid, public.storage_type, numeric, numeric, date, date, integer, integer, numeric, uuid, public.rent_basis, bigint, text)',
    '_draft_rent_lines(uuid, uuid, uuid, date, date)', '_draft_labour_lines(uuid, uuid, uuid, date)', '_doc_outstanding(text, uuid)', '_allocate_to(uuid, text, uuid, bigint)', '_allocate_fifo(uuid)',
    'alloc_counts_on(date, date, date)', 'alloc_days(date, date)', 'free_days_for(uuid, uuid, date)', 'resolve_rate_terms(uuid, uuid, date)', 'resolve_tax_rule(public.invoice_section, public.storage_type, date)',
    'setting_json(text)', 'gst_split(bigint, integer, text, boolean)', 'supply_kind_for(uuid)', 'invoice_outstanding(uuid)', 'recalculate_invoice(uuid)', 'refresh_invoice_state(uuid)', 'apply_advances(uuid)'
  ] loop
    execute format('revoke execute on function public.%s from authenticated', f);
  end loop;
end $$;

-- >>> 20261117182348_phase3_hooks.sql
-- =====================================================================
-- Phase 3 hooks into Phase 2:
--  * labour facts can be flagged night / overtime
--  * optional credit block on new bookings and dispatch requests (WMS24)
--  * a receipt or challan that is on an invoice cannot be cancelled
-- =====================================================================
create or replace function public.confirm_inward_receipt(
  p_gate_entry_id uuid,
  p_lines         jsonb,
  p_placements    jsonb,
  p_labour        jsonb default '[]'::jsonb,
  p_remarks       text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  g          public.gate_entries;
  l          public.gate_entry_lines;
  c          jsonb;
  p          jsonb;
  x          jsonb;
  s          public.brigade_slots;
  v_receipt  uuid;
  v_no       text;
  v_line_id  uuid;
  v_item     uuid;
  v_today    date := public.today_ist();
  v_acc      numeric;
  v_dmg      numeric;
  v_short    numeric;
  v_unit_w   numeric;
  v_qty      numeric;
  v_cond     public.stock_condition;
  v_put_good numeric;
  v_put_dmg  numeric;
  v_codes    text[];
  v_used     integer := 0;
begin
  select * into g from public.gate_entries where id = p_gate_entry_id and deleted_at is null for update;
  if not found then
    raise exception 'Gate entry not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(g.warehouse_id) then
    raise exception 'Not allowed to receive goods in this warehouse' using errcode = '42501';
  end if;
  if g.direction <> 'INWARD' or g.status not in ('AT_GATE', 'UNLOADING') then
    raise exception 'Gate entry % is % and cannot be received', g.gate_pass_no, g.status using errcode = 'WMS03';
  end if;
  if not exists (select 1 from public.gate_entry_lines where gate_entry_id = g.id and deleted_at is null) then
    raise exception 'The gate entry has no load lines' using errcode = 'WMS06';
  end if;

  v_no := public.next_doc_number(g.warehouse_id, 'GRN');
  insert into public.inward_receipts (receipt_no, warehouse_id, client_id, gate_entry_id, company_id, remarks)
  values (v_no, g.warehouse_id, g.client_id, g.id, g.company_id, p_remarks)
  returning id into v_receipt;

  for l in select * from public.gate_entry_lines
           where gate_entry_id = g.id and deleted_at is null order by line_no for update loop
    c := (select e from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) e
          where e ->> 'gate_entry_line_id' = l.id::text limit 1);
    if c is null then
      raise exception 'Missing the unloading count for line %', l.line_no using errcode = 'WMS06';
    end if;
    v_acc := coalesce((c ->> 'accepted_qty')::numeric, 0);
    v_dmg := coalesce((c ->> 'damaged_qty')::numeric, 0);
    if v_acc < 0 or v_dmg < 0 then
      raise exception 'Counts cannot be negative (line %)', l.line_no using errcode = 'WMS06';
    end if;
    v_short := greatest(l.declared_qty - v_acc - v_dmg, 0);
    v_unit_w := case when l.declared_qty > 0 then l.weight_kg / l.declared_qty else 0 end;

    update public.gate_entry_lines
       set counted_qty = v_acc + v_dmg, accepted_qty = v_acc, damaged_qty = v_dmg, short_qty = v_short,
           condition = case when v_dmg > 0 then 'DAMAGED'::public.line_condition
                            when v_short > 0 then 'SHORT'::public.line_condition
                            else 'GOOD'::public.line_condition end,
           remarks = coalesce(nullif(c ->> 'remarks', ''), remarks)
     where id = l.id
     returning * into l;

    insert into public.inward_receipt_lines (
      receipt_id, warehouse_id, client_id, gate_entry_line_id, line_no, item_name, sku, batch_no, mfg_date,
      expiry_date, unit, packages, declared_qty, accepted_qty, short_qty, damaged_qty, weight_kg,
      storage_type, required_temp_c, condition, remarks)
    values (
      v_receipt, g.warehouse_id, g.client_id, l.id, l.line_no, l.item_name, l.sku, l.batch_no, l.mfg_date,
      l.expiry_date, l.unit, l.packages, l.declared_qty, v_acc, v_short, v_dmg,
      round((v_acc + v_dmg) * v_unit_w, 3), l.storage_type, l.required_temp_c, l.condition, l.remarks)
    returning id into v_line_id;

    v_put_good := 0; v_put_dmg := 0; v_codes := '{}';
    for p in select e from jsonb_array_elements(coalesce(p_placements, '[]'::jsonb)) e
             where e ->> 'gate_entry_line_id' = l.id::text loop
      v_used := v_used + 1;
      v_qty := (p ->> 'quantity')::numeric;
      v_cond := coalesce(nullif(p ->> 'condition', ''), 'GOOD')::public.stock_condition;
      if v_qty is null or v_qty <= 0 then
        raise exception 'Placement quantity must be positive (line %)', l.line_no using errcode = 'WMS06';
      end if;

      s := public.occupy_slot((p ->> 'slot_id')::uuid, g.client_id, g.warehouse_id, l.storage_type,
                              l.required_temp_c, round(v_qty * v_unit_w, 3), 'INWARD_RECEIPT', v_receipt, v_today);

      insert into public.stock_items (
        client_id, warehouse_id, zone_id, slot_id, slot_code, item_name, sku, batch_no, mfg_date, expiry_date,
        unit, quantity, packages, unit_weight_kg, weight_kg, condition, storage_type, required_temp_c,
        inward_receipt_id, inward_line_id, received_at)
      values (
        g.client_id, g.warehouse_id, s.zone_id, s.id, s.code, l.item_name, l.sku, l.batch_no, l.mfg_date,
        l.expiry_date, l.unit, v_qty,
        case when l.declared_qty > 0 then round(l.packages * v_qty / l.declared_qty)::integer else 0 end,
        v_unit_w, round(v_qty * v_unit_w, 3), v_cond, l.storage_type, l.required_temp_c,
        v_receipt, v_line_id, now())
      returning id into v_item;

      insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, to_slot_id,
                                          qty_delta, weight_delta, document_type, document_id, reason)
      values ('IN', v_item, g.client_id, g.warehouse_id, s.id, v_qty, round(v_qty * v_unit_w, 3),
              'INWARD_RECEIPT', v_receipt, 'Inward ' || v_no);

      if v_cond = 'GOOD' then v_put_good := v_put_good + v_qty; else v_put_dmg := v_put_dmg + v_qty; end if;
      if not (s.code = any (v_codes)) then v_codes := v_codes || s.code; end if;
    end loop;

    if v_put_good <> v_acc or v_put_dmg <> v_dmg then
      raise exception 'Line %: placed % good + % damaged, but counted % good + % damaged',
        l.line_no, v_put_good, v_put_dmg, v_acc, v_dmg using errcode = 'WMS06';
    end if;
    update public.inward_receipt_lines set slot_codes = v_codes where id = v_line_id;
  end loop;

  if v_used <> jsonb_array_length(coalesce(p_placements, '[]'::jsonb)) then
    raise exception 'Some placements refer to lines that are not on this gate entry' using errcode = 'WMS06';
  end if;

  for x in select e from jsonb_array_elements(coalesce(p_labour, '[]'::jsonb)) e loop
    insert into public.labour_entries (warehouse_id, client_id, document_type, document_id, activity,
                                       packages, tonnes, workers, hours, remarks, is_night, is_overtime)
    values (g.warehouse_id, g.client_id, 'INWARD_RECEIPT', v_receipt, (x ->> 'activity')::public.labour_activity,
            coalesce((x ->> 'packages')::integer, 0), coalesce((x ->> 'tonnes')::numeric, 0),
            (x ->> 'workers')::integer, coalesce((x ->> 'hours')::numeric, 0), nullif(x ->> 'remarks', ''),
            coalesce((x ->> 'is_night')::boolean, false), coalesce((x ->> 'is_overtime')::boolean, false));
  end loop;

  update public.gate_entries
     set status = 'RECEIVED',
         unloading_start_at = coalesce(unloading_start_at, gate_in_at),
         unloading_end_at = coalesce(unloading_end_at, now())
   where id = g.id;

  return v_receipt;
end;
$$;

create or replace function public.confirm_delivery_challan(
  p_request_id      uuid,
  p_gate_entry_id   uuid,
  p_dispatch_temp_c numeric default null,
  p_seal_number     text default null,
  p_receiver_name   text default null,
  p_signature_path  text default null,
  p_labour          jsonb default '[]'::jsonb,
  p_remarks         text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  r          public.dispatch_requests;
  g          public.gate_entries;
  pk         public.dispatch_picks;
  it         public.stock_items;
  x          jsonb;
  v_challan  uuid;
  v_no       text;
  v_line     integer := 0;
  v_w        numeric;
  v_pk       integer;
  v_today    date := public.today_ist();
begin
  select * into r from public.dispatch_requests where id = p_request_id and deleted_at is null for update;
  if not found then
    raise exception 'Dispatch request not found' using errcode = 'P0002';
  end if;
  if not public.can_operate_warehouse(r.warehouse_id) then
    raise exception 'Not allowed to dispatch from this warehouse' using errcode = '42501';
  end if;
  if r.status not in ('APPROVED', 'PICKING') then
    raise exception 'Dispatch request is %', r.status using errcode = 'WMS03';
  end if;
  if not exists (select 1 from public.dispatch_picks where request_id = r.id) then
    raise exception 'Nothing to dispatch' using errcode = 'WMS13';
  end if;
  if exists (select 1 from public.dispatch_picks where request_id = r.id and not picked) then
    raise exception 'Scan every pick before confirming the challan' using errcode = 'WMS13';
  end if;

  select * into g from public.gate_entries where id = p_gate_entry_id and deleted_at is null for update;
  if not found then
    raise exception 'Gate entry not found' using errcode = 'P0002';
  end if;
  if g.direction <> 'OUTWARD' or g.warehouse_id <> r.warehouse_id or g.client_id <> r.client_id
     or g.status not in ('AT_GATE', 'LOADING') then
    raise exception 'Gate entry % is not an open outward lorry for this client', g.gate_pass_no using errcode = 'WMS03';
  end if;

  v_no := public.next_doc_number(r.warehouse_id, 'DC');
  insert into public.delivery_challans (challan_no, warehouse_id, client_id, dispatch_request_id, gate_entry_id,
    to_company_id, dispatch_temp_c, seal_number, receiver_name, signature_path, pod_signed_at, remarks)
  values (v_no, r.warehouse_id, r.client_id, r.id, g.id, r.to_company_id, p_dispatch_temp_c,
          nullif(p_seal_number, ''), nullif(p_receiver_name, ''), nullif(p_signature_path, ''),
          case when nullif(p_signature_path, '') is not null then now() end, p_remarks)
  returning id into v_challan;

  for pk in select * from public.dispatch_picks where request_id = r.id order by pick_seq loop
    select * into it from public.stock_items where id = pk.stock_item_id for update;
    if it.quantity < pk.quantity then
      raise exception 'Insufficient stock in % for batch %: need %, have %',
        it.slot_code, coalesce(it.batch_no, '-'), pk.quantity, it.quantity using errcode = 'WMS04';
    end if;
    v_w := case when it.quantity = pk.quantity then it.weight_kg else round(pk.quantity * it.unit_weight_kg, 3) end;
    v_pk := case when it.quantity = pk.quantity then it.packages
                 else least(it.packages, round(it.packages * pk.quantity / it.quantity)::integer) end;

    update public.stock_items
       set quantity = quantity - pk.quantity,
           weight_kg = greatest(weight_kg - v_w, 0),
           packages = greatest(packages - v_pk, 0)
     where id = it.id;

    insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, from_slot_id,
                                        qty_delta, weight_delta, document_type, document_id, reason)
    values ('OUT', it.id, r.client_id, r.warehouse_id, it.slot_id, -pk.quantity, -v_w,
            'DELIVERY_CHALLAN', v_challan, 'Dispatch ' || v_no);

    v_line := v_line + 1;
    insert into public.delivery_challan_lines (challan_id, warehouse_id, client_id, pick_id, stock_item_id, slot_id,
      slot_code, line_no, item_name, sku, batch_no, mfg_date, expiry_date, unit, quantity, packages, weight_kg)
    values (v_challan, r.warehouse_id, r.client_id, pk.id, it.id, it.slot_id, it.slot_code, v_line, it.item_name,
            it.sku, it.batch_no, it.mfg_date, it.expiry_date, it.unit, pk.quantity, v_pk, v_w);

    perform public.release_slot_if_empty(it.slot_id, v_today, 'DELIVERY_CHALLAN', v_challan);
  end loop;

  for x in select e from jsonb_array_elements(coalesce(p_labour, '[]'::jsonb)) e loop
    insert into public.labour_entries (warehouse_id, client_id, document_type, document_id, activity,
                                       packages, tonnes, workers, hours, remarks, is_night, is_overtime)
    values (r.warehouse_id, r.client_id, 'DELIVERY_CHALLAN', v_challan, (x ->> 'activity')::public.labour_activity,
            coalesce((x ->> 'packages')::integer, 0), coalesce((x ->> 'tonnes')::numeric, 0),
            (x ->> 'workers')::integer, coalesce((x ->> 'hours')::numeric, 0), nullif(x ->> 'remarks', ''),
            coalesce((x ->> 'is_night')::boolean, false), coalesce((x ->> 'is_overtime')::boolean, false));
  end loop;

  update public.gate_entries
     set status = 'DISPATCHED', dispatch_request_id = r.id,
         seal_number_departure = coalesce(nullif(p_seal_number, ''), seal_number_departure),
         loading_start_at = coalesce(loading_start_at, gate_in_at),
         loading_end_at = coalesce(loading_end_at, now())
   where id = g.id;
  update public.dispatch_requests set status = 'DISPATCHED' where id = r.id;
  return v_challan;
end;
$$;

create or replace function public.space_bookings_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  new.status := 'REQUESTED';
  new.reserved_count := 0;
  new.decided_by := null;
  new.decided_at := null;
  new.decision_note := null;
  new.booking_no := null;
  new.requested_by := auth.uid();
  if not public.client_has_active_contract(new.client_id, new.warehouse_id, new.from_date) then
    raise exception 'Client has no active contract with this warehouse on %', new.from_date using errcode = 'WMS14';
  end if;
  if public.billing_block_reason(new.client_id) is not null then
    raise exception 'New requests are blocked: %', public.billing_block_reason(new.client_id) using errcode = 'WMS24';
  end if;
  return new;
end;
$$;

create or replace function public.dispatch_requests_guard()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  new.status := 'REQUESTED';
  new.request_no := null;
  new.decided_by := null; new.decided_at := null; new.decision_note := null;
  new.requested_by := auth.uid();
  if not (public.is_my_client(new.client_id) or public.can_write_warehouse(new.warehouse_id)) then
    raise exception 'Not allowed to raise dispatch requests for this client' using errcode = '42501';
  end if;
  if not public.client_has_active_contract(new.client_id, new.warehouse_id, public.today_ist()) then
    raise exception 'Client has no active contract with this warehouse' using errcode = 'WMS14';
  end if;
  if public.billing_block_reason(new.client_id) is not null then
    raise exception 'New requests are blocked: %', public.billing_block_reason(new.client_id) using errcode = 'WMS24';
  end if;
  if not public.company_belongs_to_client(new.to_company_id, new.client_id) then
    raise exception 'Company does not belong to this client' using errcode = '23514';
  end if;
  return new;
end;
$$;

create or replace function public.billed_document_guard()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.status = 'CANCELLED' and old.status <> 'CANCELLED' and old.billed_invoice_id is not null then
    raise exception 'This document is already on an invoice; issue a credit note instead of cancelling it' using errcode = 'WMS29';
  end if;
  return new;
end;
$$;
create trigger billed_document_guard before update on public.inward_receipts   for each row execute function public.billed_document_guard();
create trigger billed_document_guard before update on public.delivery_challans for each row execute function public.billed_document_guard();
revoke execute on function public.billed_document_guard() from authenticated;

-- >>> 20261118014907_phase4_sensors.sql
-- =====================================================================
-- Phase 4: cold-chain monitoring. Part 1: enums, settings, sensors, device keys, calibration, readings (partitioned), ingest.
-- Error codes: WMS40 bad device key, WMS41 bad batch, WMS42 not allowed here, WMS43 invalid reading.
-- Sensors never touch the database directly: the ingest-reading Edge Function calls ingest_readings() with the SHA-256 of the device key.
-- =====================================================================
create type public.sensor_type    as enum ('TEMPERATURE', 'HUMIDITY', 'DOOR', 'POWER', 'COMPRESSOR');
create type public.sensor_status  as enum ('ACTIVE', 'OFFLINE', 'FAULTY', 'RETIRED');
create type public.reading_source as enum ('SENSOR', 'MANUAL');
create type public.alert_kind     as enum ('TEMP_HIGH', 'TEMP_LOW', 'OFFLINE', 'DOOR_OPEN', 'POWER_FAILURE', 'COMPRESSOR_FAULT', 'HUMIDITY', 'CALIBRATION_DUE', 'BATTERY_LOW');
create type public.alert_severity as enum ('WARNING', 'CRITICAL');
create type public.alert_status   as enum ('OPEN', 'ACKNOWLEDGED', 'RESOLVED');
create type public.equipment_type as enum ('CHILLER', 'COMPRESSOR', 'GENERATOR', 'FORKLIFT', 'RACK', 'OTHER');
create type public.task_status    as enum ('OPEN', 'IN_PROGRESS', 'DONE', 'CANCELLED');

-- ---------- settings: every threshold, tolerance, delay and retention lives here (or in alert_rules per zone) ----------
insert into public.app_settings (key, value, description) values
 ('coldchain', $j${
   "raw_retention_days": 30, "hourly_retention_days": 730, "future_minutes": 10, "late_days": 7, "batch_max": 100,
   "temp_floor": -60, "temp_ceiling": 80, "evidence_before_min": 30, "gap_cap_min": 15, "calibration_interval_days": 365,
   "maintenance_reminder_days": [7, 1],
   "defaults": {"tolerance_deg": 2, "delay_min": 10, "critical_deviation_deg": 5, "critical_after_min": 30, "recovery_min": 5,
                "offline_after_min": 15, "door_open_after_min": 5, "humidity_delay_min": 10, "battery_low_pct": 20,
                "calibration_warn_days": 7, "critical_ack_min": 15}
 }$j$::jsonb, 'Cold-chain thresholds, retention and defaults for zone alert rules'),
 ('notifications', $j${
   "email": true, "whatsapp": false, "sms": false,
   "client_notice_subject": "Temperature event at {warehouse}",
   "client_notice_body": "Dear {client}, a temperature event was recorded in zone {zone} at {warehouse} starting {start}. We are checking the effect on your stock and will keep you informed."
 }$j$::jsonb, 'Which channels are on, and the default wording of client notices (a manager approves before anything is sent)')
on conflict (key) do nothing;

create table public.internal_secrets (key text primary key, value text not null);   -- RLS on, no policies: only definer functions read it
create or replace function public.set_internal_secret(p_key text, p_value text) returns void language sql security definer set search_path = ''
as $$ insert into public.internal_secrets (key, value) values (p_key, p_value) on conflict (key) do update set value = excluded.value $$;

create or replace function public.cc(p_key text, p_default numeric) returns numeric language sql stable security definer set search_path = ''
as $$ select coalesce((select (value ->> p_key)::numeric from public.app_settings where key = 'coldchain'), p_default) $$;
create or replace function public.is_client() returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce(public.current_app_role() = 'CLIENT', false) $$;

-- ---------- sensors ----------
create table public.sensors (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  zone_id uuid not null references public.zones(id),
  name text not null check (length(trim(name)) > 0),
  type public.sensor_type not null default 'TEMPERATURE',
  unit text not null default 'C',
  serial_no text not null unique check (length(trim(serial_no)) > 0),
  installed_on date, last_calibrated_at date, calibration_due_at date,
  status public.sensor_status not null default 'ACTIVE',
  is_manual boolean not null default false,              -- the per-zone virtual sensor that holds manual readings
  calibration_offset numeric(6,2) not null default 0,
  last_seen_at timestamptz, last_value numeric(6,2), last_raw_value numeric(6,2), battery_pct integer check (battery_pct between 0 and 100),
  notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz
);
create index sensors_zone_idx on public.sensors (zone_id);
create index sensors_warehouse_idx on public.sensors (warehouse_id);
create or replace function public.sensors_sync() returns trigger language plpgsql set search_path = '' as $$
begin
  select z.warehouse_id into new.warehouse_id from public.zones z where z.id = new.zone_id;
  if new.warehouse_id is null then raise exception 'Zone not found' using errcode = 'P0002'; end if;
  return new;
end $$;
create trigger sensors_sync before insert or update of zone_id on public.sensors for each row execute function public.sensors_sync();
create trigger set_updated_at before update on public.sensors for each row execute function public.set_updated_at();

-- ---------- device keys: shown once, only the hash is stored ----------
create table public.device_keys (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  sensor_id uuid references public.sensors(id),          -- null = a gateway key valid for every sensor of the warehouse
  label text not null,
  key_prefix text not null, key_hash text not null unique,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  revoked_at timestamptz, last_used_at timestamptz
);
create index device_keys_sensor_idx on public.device_keys (sensor_id);

create or replace function public.create_device_key(p_warehouse_id uuid, p_sensor_id uuid, p_label text)
returns text language plpgsql security definer set search_path = ''
as $$
declare v_key text; v_wh uuid := p_warehouse_id;
begin
  if not public.is_admin() then raise exception 'Only an administrator can create device keys' using errcode = '42501'; end if;
  if p_sensor_id is not null then
    select warehouse_id into v_wh from public.sensors where id = p_sensor_id and deleted_at is null;
    if v_wh is null then raise exception 'Sensor not found' using errcode = 'P0002'; end if;
  end if;
  if v_wh is null or not exists (select 1 from public.warehouses where id = v_wh) then raise exception 'Warehouse not found' using errcode = 'P0002'; end if;
  v_key := 'wms_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.device_keys (warehouse_id, sensor_id, label, key_prefix, key_hash)
  values (v_wh, p_sensor_id, coalesce(nullif(trim(p_label), ''), 'Device key'), left(v_key, 8), encode(extensions.digest(v_key, 'sha256'), 'hex'));
  return v_key;                                           -- the only time the plain key exists
end $$;

create or replace function public.rotate_device_key(p_key_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare k public.device_keys;
begin
  if not public.is_admin() then raise exception 'Only an administrator can rotate device keys' using errcode = '42501'; end if;
  select * into k from public.device_keys where id = p_key_id and revoked_at is null for update;
  if not found then raise exception 'Key not found or already revoked' using errcode = 'P0002'; end if;
  update public.device_keys set revoked_at = now() where id = k.id;
  return public.create_device_key(k.warehouse_id, k.sensor_id, k.label);
end $$;

create or replace function public.revoke_device_key(p_key_id uuid) returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Only an administrator can revoke device keys' using errcode = '42501'; end if;
  update public.device_keys set revoked_at = coalesce(revoked_at, now()) where id = p_key_id;
end $$;

-- ---------- calibration ----------
create table public.calibration_log (
  id uuid primary key default gen_random_uuid(),
  sensor_id uuid not null references public.sensors(id),
  warehouse_id uuid not null references public.warehouses(id),
  calibrated_on date not null,
  reference_value numeric(6,2) not null, sensor_value numeric(6,2) not null, offset_applied numeric(6,2) not null,
  certificate_path text, notes text,
  done_by uuid default auth.uid(), created_at timestamptz not null default now()
);
create index calibration_log_sensor_idx on public.calibration_log (sensor_id, calibrated_on desc);

create or replace function public.record_calibration(p_sensor_id uuid, p_date date, p_reference numeric, p_sensor_value numeric,
                                                      p_certificate_path text default null, p_notes text default null, p_next_due date default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare s public.sensors; v_id uuid; v_off numeric := round(p_reference - p_sensor_value, 2);
begin
  select * into s from public.sensors where id = p_sensor_id and deleted_at is null for update;
  if not found then raise exception 'Sensor not found' using errcode = 'P0002'; end if;
  if not public.can_write_warehouse(s.warehouse_id) then raise exception 'Only an administrator or the warehouse manager can calibrate sensors' using errcode = '42501'; end if;
  insert into public.calibration_log (sensor_id, warehouse_id, calibrated_on, reference_value, sensor_value, offset_applied, certificate_path, notes)
  values (s.id, s.warehouse_id, p_date, p_reference, p_sensor_value, v_off, p_certificate_path, p_notes) returning id into v_id;
  update public.sensors set calibration_offset = v_off, last_calibrated_at = p_date,
         calibration_due_at = coalesce(p_next_due, p_date + public.cc('calibration_interval_days', 365)::integer) where id = s.id;
  return v_id;
end $$;

-- ---------- readings: partitioned by month, lean rows; hourly roll-up after 30 days ----------
create table public.readings (
  sensor_id uuid not null references public.sensors(id),
  recorded_at timestamptz not null,
  value numeric(6,2) not null,            -- calibrated value shown everywhere
  raw_value numeric(6,2) not null,        -- exactly what the device sent
  source public.reading_source not null default 'SENSOR',
  recorded_by uuid, photo_path text, note text,
  primary key (sensor_id, recorded_at)
) partition by range (recorded_at);

create table public.readings_hourly (
  sensor_id uuid not null references public.sensors(id),
  hour timestamptz not null,
  min_value numeric(6,2) not null, max_value numeric(6,2) not null, avg_value numeric(6,2) not null, n integer not null,
  primary key (sensor_id, hour)
);

create or replace function public.ensure_reading_partitions(p_back integer default 2, p_ahead integer default 3)
returns integer language plpgsql security definer set search_path = ''
as $$
declare m integer; d0 timestamptz; d1 timestamptz; v_name text; v_n integer := 0;
begin
  for m in -p_back..p_ahead loop
    d0 := date_trunc('month', (now() at time zone 'UTC') + make_interval(months => m)) at time zone 'UTC';
    d1 := d0 + interval '1 month';
    v_name := format('readings_y%sm%s', to_char(d0 at time zone 'UTC', 'YYYY'), to_char(d0 at time zone 'UTC', 'MM'));
    if to_regclass('public.' || v_name) is null then
      execute format('create table public.%I partition of public.readings for values from (%L) to (%L)', v_name, d0, d1);
      execute format('alter table public.%I enable row level security', v_name);       -- partitions are reachable by name: no policies = no access
      execute format('revoke all on public.%I from anon, authenticated', v_name);
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end $$;
select public.ensure_reading_partitions(2, 3);

-- ---------- ingest: called only by the Edge Function (service role) ----------
create or replace function public.ingest_readings(p_key_hash text, p_readings jsonb, p_now timestamptz default now())
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare k public.device_keys; s public.sensors; e jsonb; i integer := 0; ts timestamptz; v numeric; v_raw numeric; v_ok integer := 0; v_dup integer := 0;
  v_rej jsonb := '[]'::jsonb; v_why text; v_rows integer; v_last record;
  v_future interval := make_interval(mins => public.cc('future_minutes', 10)::integer);
  v_late interval := make_interval(days => public.cc('late_days', 7)::integer);
  v_floor numeric := public.cc('temp_floor', -60); v_ceil numeric := public.cc('temp_ceiling', 80);
begin
  select * into k from public.device_keys where key_hash = p_key_hash and revoked_at is null;
  if not found then raise exception 'Invalid device key' using errcode = 'WMS40'; end if;
  if jsonb_typeof(p_readings) <> 'array' or jsonb_array_length(p_readings) = 0 or jsonb_array_length(p_readings) > public.cc('batch_max', 100) then
    raise exception 'Send between 1 and % readings', public.cc('batch_max', 100)::integer using errcode = 'WMS41';
  end if;
  update public.device_keys set last_used_at = p_now where id = k.id;

  for e in select x from jsonb_array_elements(p_readings) x loop
    i := i + 1; v_why := null; s := null;
    begin
      select * into s from public.sensors where serial_no = (e ->> 'sensor') and deleted_at is null;
      if not found then v_why := 'unknown_sensor';
      elsif s.warehouse_id <> k.warehouse_id or (k.sensor_id is not null and k.sensor_id <> s.id) then v_why := 'sensor_not_allowed';
      elsif s.status = 'RETIRED' then v_why := 'sensor_retired';
      elsif s.is_manual then v_why := 'sensor_not_allowed';
      elsif jsonb_typeof(e -> 'value') is distinct from 'number' then v_why := 'bad_value';
      elsif e ->> 'unit' is not null and upper(e ->> 'unit') <> upper(s.unit) then v_why := 'unit_mismatch';
      end if;
      if v_why is null then
        v_raw := (e ->> 'value')::numeric;
        ts := coalesce((e ->> 'timestamp')::timestamptz, p_now);
        if ts > p_now + v_future then v_why := 'future_timestamp';
        elsif ts < p_now - v_late then v_why := 'too_old';
        elsif s.type = 'TEMPERATURE' and (v_raw < v_floor or v_raw > v_ceil) then v_why := 'value_out_of_range';
        elsif s.type = 'HUMIDITY' and (v_raw < 0 or v_raw > 100) then v_why := 'value_out_of_range';
        elsif s.type in ('DOOR', 'POWER', 'COMPRESSOR') and v_raw not in (0, 1) then v_why := 'value_out_of_range';
        end if;
      end if;
      if v_why is null then
        v := case when s.type = 'TEMPERATURE' then round(v_raw + s.calibration_offset, 2) else v_raw end;
        insert into public.readings (sensor_id, recorded_at, value, raw_value, source) values (s.id, ts, v, v_raw, 'SENSOR') on conflict do nothing;
        get diagnostics v_rows = row_count;
        if v_rows = 0 then v_dup := v_dup + 1;
        else
          v_ok := v_ok + 1;
          update public.sensors set
            last_seen_at = greatest(coalesce(last_seen_at, ts), ts),
            last_value = case when last_seen_at is null or ts >= last_seen_at then v else last_value end,
            last_raw_value = case when last_seen_at is null or ts >= last_seen_at then v_raw else last_raw_value end,
            battery_pct = case when (e ->> 'battery') ~ '^[0-9]{1,3}$' and (e ->> 'battery')::integer <= 100 and (last_seen_at is null or ts >= last_seen_at)
                               then (e ->> 'battery')::integer else battery_pct end
          where id = s.id;
        end if;
      end if;
    exception when others then v_why := coalesce(v_why, case when sqlstate in ('22007', '22008', '22P02') then 'bad_timestamp' else 'storage_error' end);
    end;
    if v_why is not null then v_rej := v_rej || jsonb_build_object('index', i - 1, 'sensor', e ->> 'sensor', 'reason', v_why); end if;
  end loop;
  return jsonb_build_object('accepted', v_ok, 'duplicates', v_dup, 'rejected', v_rej);
end $$;

-- ---------- manual readings (staff fallback): feed alerts and reports like any sensor ----------
create or replace function public.manual_sensor_for_zone(p_zone_id uuid) returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; z public.zones;
begin
  select * into z from public.zones where id = p_zone_id and deleted_at is null;
  if not found then raise exception 'Zone not found' using errcode = 'P0002'; end if;
  select id into v_id from public.sensors where zone_id = p_zone_id and is_manual and deleted_at is null;
  if v_id is null then
    insert into public.sensors (zone_id, warehouse_id, name, type, unit, serial_no, is_manual, installed_on)
    values (z.id, z.warehouse_id, 'Manual readings ' || z.code, 'TEMPERATURE', 'C', 'MANUAL-' || z.id::text, true, public.today_ist()) returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function public.add_manual_reading(p_zone_id uuid, p_value numeric, p_photo_path text default null, p_note text default null)
returns timestamptz language plpgsql security definer set search_path = ''
as $$
declare z public.zones; v_s uuid; v_at timestamptz := clock_timestamp();
begin
  select * into z from public.zones where id = p_zone_id and deleted_at is null;
  if not found then raise exception 'Zone not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(z.warehouse_id) then raise exception 'Not allowed in this warehouse' using errcode = '42501'; end if;
  if p_value is null or p_value < public.cc('temp_floor', -60) or p_value > public.cc('temp_ceiling', 80) then
    raise exception 'The temperature is outside the possible range' using errcode = 'WMS43';
  end if;
  v_s := public.manual_sensor_for_zone(p_zone_id);
  insert into public.readings (sensor_id, recorded_at, value, raw_value, source, recorded_by, photo_path, note)
  values (v_s, v_at, round(p_value, 2), round(p_value, 2), 'MANUAL', auth.uid(), nullif(p_photo_path, ''), nullif(p_note, ''));
  update public.sensors set last_seen_at = v_at, last_value = round(p_value, 2), last_raw_value = round(p_value, 2) where id = v_s;
  return v_at;
end $$;

-- >>> 20261118015023_phase4_alerts.sql
-- =====================================================================
-- Phase 4 part 2: equipment, alert rules, defrost windows, alerts, evidence, affected stock, notifications, client notices,
-- the alert engine (evaluate_alerts, run every minute by pg_cron) and the lifecycle functions.
-- =====================================================================
create table public.equipment (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  zone_id uuid references public.zones(id),
  type public.equipment_type not null default 'OTHER',
  name text not null check (length(trim(name)) > 0), code text,
  vendor text, vendor_phone text, warranty_end date,
  service_interval_days integer check (service_interval_days is null or service_interval_days > 0),
  last_service_on date, next_service_due date,
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'FAULTY', 'RETIRED')),
  notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz
);
create index equipment_warehouse_idx on public.equipment (warehouse_id);

create table public.maintenance_tasks (
  id uuid primary key default gen_random_uuid(),
  equipment_id uuid not null references public.equipment(id),
  warehouse_id uuid not null references public.warehouses(id),
  title text not null default 'Service',
  due_date date not null,
  assigned_to uuid references public.profiles(id),
  status public.task_status not null default 'OPEN',
  notes text, photos text[] not null default '{}',
  completed_at timestamptz, completed_by uuid,
  alert_id uuid,
  reminded_7 boolean not null default false, reminded_1 boolean not null default false,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index maintenance_tasks_equipment_idx on public.maintenance_tasks (equipment_id, due_date);
create or replace function public.equipment_children_sync() returns trigger language plpgsql set search_path = '' as $$
begin
  select e.warehouse_id into new.warehouse_id from public.equipment e where e.id = new.equipment_id;
  return new;
end $$;
create trigger maintenance_tasks_sync before insert or update of equipment_id on public.maintenance_tasks for each row execute function public.equipment_children_sync();
create trigger set_updated_at before update on public.equipment for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.maintenance_tasks for each row execute function public.set_updated_at();

-- ---------- zone alert rules (null column = default from settings; null limits = the zone's own temp_min / temp_max) ----------
create table public.alert_rules (
  zone_id uuid primary key references public.zones(id),
  warehouse_id uuid not null references public.warehouses(id),
  enabled boolean not null default true,
  min_temp numeric(5,2), max_temp numeric(5,2),
  tolerance_deg numeric(4,1) check (tolerance_deg is null or tolerance_deg >= 0),
  delay_min integer check (delay_min is null or delay_min >= 0),
  critical_deviation_deg numeric(4,1), critical_after_min integer,
  recovery_min integer, offline_after_min integer, door_open_after_min integer,
  humidity_min numeric(5,1), humidity_max numeric(5,1), humidity_delay_min integer,
  battery_low_pct integer, calibration_warn_days integer, critical_ack_min integer,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.defrost_windows (
  id uuid primary key default gen_random_uuid(),
  zone_id uuid not null references public.zones(id),
  warehouse_id uuid not null references public.warehouses(id),
  name text not null default 'Defrost',
  start_time time not null, end_time time not null,       -- India time; a window may cross midnight
  days integer[],                                          -- ISO weekdays 1-7, null = every day
  is_active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check (start_time <> end_time)
);
create index defrost_windows_zone_idx on public.defrost_windows (zone_id);
create or replace function public.zone_children_sync() returns trigger language plpgsql set search_path = '' as $$
begin
  select z.warehouse_id into new.warehouse_id from public.zones z where z.id = new.zone_id;
  return new;
end $$;
create trigger alert_rules_sync before insert or update of zone_id on public.alert_rules for each row execute function public.zone_children_sync();
create trigger defrost_windows_sync before insert or update of zone_id on public.defrost_windows for each row execute function public.zone_children_sync();
create trigger set_updated_at before update on public.alert_rules for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.defrost_windows for each row execute function public.set_updated_at();

create type public.effective_rule as (enabled boolean, min_temp numeric, max_temp numeric, tolerance_deg numeric, delay_min integer,
  critical_deviation_deg numeric, critical_after_min integer, recovery_min integer, offline_after_min integer, door_open_after_min integer,
  humidity_min numeric, humidity_max numeric, humidity_delay_min integer, battery_low_pct integer, calibration_warn_days integer, critical_ack_min integer);

create or replace function public.effective_rule(p_zone_id uuid) returns public.effective_rule language plpgsql stable security definer set search_path = ''
as $$
declare r public.alert_rules; d jsonb := coalesce((select value -> 'defaults' from public.app_settings where key = 'coldchain'), '{}'::jsonb); o public.effective_rule;
begin
  select * into r from public.alert_rules where zone_id = p_zone_id;
  o.enabled := coalesce(r.enabled, true); o.min_temp := r.min_temp; o.max_temp := r.max_temp;
  o.tolerance_deg := coalesce(r.tolerance_deg, (d ->> 'tolerance_deg')::numeric, 2);
  o.delay_min := coalesce(r.delay_min, (d ->> 'delay_min')::integer, 10);
  o.critical_deviation_deg := coalesce(r.critical_deviation_deg, (d ->> 'critical_deviation_deg')::numeric, 5);
  o.critical_after_min := coalesce(r.critical_after_min, (d ->> 'critical_after_min')::integer, 30);
  o.recovery_min := coalesce(r.recovery_min, (d ->> 'recovery_min')::integer, 5);
  o.offline_after_min := coalesce(r.offline_after_min, (d ->> 'offline_after_min')::integer, 15);
  o.door_open_after_min := coalesce(r.door_open_after_min, (d ->> 'door_open_after_min')::integer, 5);
  o.humidity_min := r.humidity_min; o.humidity_max := r.humidity_max;
  o.humidity_delay_min := coalesce(r.humidity_delay_min, (d ->> 'humidity_delay_min')::integer, 10);
  o.battery_low_pct := coalesce(r.battery_low_pct, (d ->> 'battery_low_pct')::integer, 20);
  o.calibration_warn_days := coalesce(r.calibration_warn_days, (d ->> 'calibration_warn_days')::integer, 7);
  o.critical_ack_min := coalesce(r.critical_ack_min, (d ->> 'critical_ack_min')::integer, 15);
  return o;
end $$;

create or replace function public.in_defrost(p_zone_id uuid, p_ts timestamptz) returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.defrost_windows w,
    lateral (select (p_ts at time zone 'Asia/Kolkata')::time t, extract(isodow from (p_ts at time zone 'Asia/Kolkata'))::integer dow) x
    where w.zone_id = p_zone_id and w.is_active and (w.days is null or x.dow = any (w.days))
      and ((w.start_time < w.end_time and x.t >= w.start_time and x.t < w.end_time)
        or (w.start_time > w.end_time and (x.t >= w.start_time or x.t < w.end_time))))
$$;

-- degrees beyond the limit when a reading breaches (limit +/- tolerance), else null. High readings inside a defrost window are ignored.
create or replace function public.temp_dev(p_value numeric, p_lo numeric, p_hi numeric, p_tol numeric, p_zone uuid, p_ts timestamptz)
returns numeric language sql stable security definer set search_path = ''
as $$
  select case
    when p_hi is not null and p_value > p_hi + p_tol then case when public.in_defrost(p_zone, p_ts) then null else p_value - p_hi end
    when p_lo is not null and p_value < p_lo - p_tol then p_lo - p_value
  end
$$;

-- ---------- alerts ----------
create table public.alerts (
  id uuid primary key default gen_random_uuid(),
  kind public.alert_kind not null, severity public.alert_severity not null, status public.alert_status not null default 'OPEN',
  warehouse_id uuid not null references public.warehouses(id), zone_id uuid not null references public.zones(id),
  sensor_id uuid references public.sensors(id), equipment_id uuid references public.equipment(id), maintenance_task_id uuid references public.maintenance_tasks(id),
  opened_at timestamptz not null, event_start timestamptz not null, recovered_at timestamptz,
  limit_value numeric(6,2), peak_value numeric(6,2), peak_deviation numeric(6,2) not null default 0, duration_min integer not null default 0,
  acknowledged_by uuid, acknowledged_at timestamptz,
  resolved_by uuid, resolved_at timestamptz, cause text, action_taken text,
  escalation_level integer not null default 0, escalated_at timestamptz,
  details jsonb,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  constraint alerts_resolution check (status <> 'RESOLVED' or (coalesce(trim(cause), '') <> '' and coalesce(trim(action_taken), '') <> ''))
);
-- one live alert per sensor and kind: the same breach can never open twice
create unique index alerts_one_live on public.alerts (sensor_id, kind) where recovered_at is null;
create index alerts_wh_idx on public.alerts (warehouse_id, opened_at desc);
create index alerts_zone_idx on public.alerts (zone_id, opened_at desc);
alter table public.maintenance_tasks add constraint maintenance_tasks_alert_fk foreign key (alert_id) references public.alerts(id);
create trigger set_updated_at before update on public.alerts for each row execute function public.set_updated_at();

create table public.alert_evidence (
  alert_id uuid not null references public.alerts(id), sensor_id uuid not null references public.sensors(id), recorded_at timestamptz not null,
  value numeric(6,2) not null, raw_value numeric(6,2) not null, source public.reading_source not null,
  primary key (alert_id, sensor_id, recorded_at)
);
create table public.alert_stock (
  id uuid primary key default gen_random_uuid(),
  alert_id uuid not null references public.alerts(id), client_id uuid not null references public.clients(id), client_name text not null,
  zone_id uuid not null references public.zones(id), slot_id uuid, slot_code text,
  stock_item_id uuid, item_name text, batch_no text, expiry_date date, quantity numeric(14,3), unit text
);
create index alert_stock_alert_idx on public.alert_stock (alert_id);
create index alert_stock_client_idx on public.alert_stock (client_id);

create table public.notifications (
  id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id),
  kind text not null, title text not null, body text, alert_id uuid references public.alerts(id), task_id uuid references public.maintenance_tasks(id),
  read_at timestamptz, created_at timestamptz not null default now()
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);
create table public.notification_outbox (
  id uuid primary key default gen_random_uuid(), channel text not null check (channel in ('EMAIL', 'WHATSAPP', 'SMS')),
  to_address text not null, subject text, body text not null,
  alert_id uuid references public.alerts(id), task_id uuid references public.maintenance_tasks(id),
  status text not null default 'PENDING' check (status in ('PENDING', 'SENT', 'FAILED', 'SKIPPED')),
  error text, attempts integer not null default 0, created_at timestamptz not null default now(), sent_at timestamptz
);
create index outbox_pending_idx on public.notification_outbox (created_at) where status = 'PENDING';

create table public.client_notices (
  id uuid primary key default gen_random_uuid(),
  alert_id uuid not null references public.alerts(id), client_id uuid not null references public.clients(id), warehouse_id uuid not null references public.warehouses(id),
  subject text not null, body text not null,
  status text not null default 'DRAFT' check (status in ('DRAFT', 'APPROVED', 'REJECTED')),
  approved_by uuid, approved_at timestamptz, created_at timestamptz not null default now(),
  unique (alert_id, client_id)
);

-- ---------- evidence, affected stock ----------
create or replace function public.copy_alert_evidence(p_alert_id uuid, p_now timestamptz default now()) returns integer language plpgsql security definer set search_path = ''
as $$
declare a public.alerts; v_n integer;
begin
  select * into a from public.alerts where id = p_alert_id;
  if not found or a.sensor_id is null then return 0; end if;
  insert into public.alert_evidence (alert_id, sensor_id, recorded_at, value, raw_value, source)
  select a.id, r.sensor_id, r.recorded_at, r.value, r.raw_value, r.source from public.readings r
  where r.sensor_id = a.sensor_id and r.recorded_at >= a.event_start - make_interval(mins => public.cc('evidence_before_min', 30)::integer)
    and r.recorded_at <= coalesce(a.recovered_at, p_now)
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- clients, batches and Brigades in a zone during [p_from, p_to] (allocation dates are India calendar days; stock must have arrived by the end and not left before the start)
create or replace function public.affected_stock(p_zone_id uuid, p_from timestamptz, p_to timestamptz)
returns table (client_id uuid, client_name text, slot_id uuid, slot_code text, stock_item_id uuid, item_name text, batch_no text, expiry_date date, quantity numeric, unit text)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.company_name, s.id, s.code, si.id, si.item_name, si.batch_no, si.expiry_date, si.quantity, si.unit
  from public.slot_allocations a
  join public.clients c on c.id = a.client_id
  join public.brigade_slots s on s.id = a.slot_id
  left join public.stock_items si on si.slot_id = a.slot_id and si.client_id = a.client_id and si.deleted_at is null and si.received_at <= p_to
       and (si.quantity > 0 or exists (select 1 from public.stock_movements m where m.stock_item_id = si.id and m.movement_type = 'OUT' and m.created_at >= p_from))
  where a.zone_id = p_zone_id and not a.cancelled
    and a.start_date <= (p_to at time zone 'Asia/Kolkata')::date
    and (a.end_date is null or a.end_date >= (p_from at time zone 'Asia/Kolkata')::date)
  order by c.company_name, s.code, si.batch_no
$$;

create or replace function public.snapshot_alert_stock(p_alert_id uuid, p_now timestamptz default now()) returns integer language plpgsql security definer set search_path = ''
as $$
declare a public.alerts; v_n integer; n jsonb := coalesce((select value from public.app_settings where key = 'notifications'), '{}'::jsonb);
  w public.warehouses; z public.zones; r record; v_title text;
begin
  select * into a from public.alerts where id = p_alert_id;
  if not found or a.status = 'RESOLVED' or a.kind in ('OFFLINE', 'CALIBRATION_DUE', 'BATTERY_LOW') then return 0; end if;
  delete from public.alert_stock where alert_id = a.id;
  insert into public.alert_stock (alert_id, client_id, client_name, zone_id, slot_id, slot_code, stock_item_id, item_name, batch_no, expiry_date, quantity, unit)
  select a.id, x.client_id, x.client_name, a.zone_id, x.slot_id, x.slot_code, x.stock_item_id, x.item_name, x.batch_no, x.expiry_date, x.quantity, x.unit
  from public.affected_stock(a.zone_id, a.event_start, coalesce(a.recovered_at, p_now)) x;
  get diagnostics v_n = row_count;
  select * into w from public.warehouses where id = a.warehouse_id; select * into z from public.zones where id = a.zone_id;
  -- one draft notice per affected client: nothing is sent until a manager approves the wording
  for r in select distinct s.client_id, s.client_name from public.alert_stock s where s.alert_id = a.id loop
    insert into public.client_notices (alert_id, client_id, warehouse_id, subject, body)
    values (a.id, r.client_id, a.warehouse_id,
      replace(replace(coalesce(n ->> 'client_notice_subject', 'Temperature event at {warehouse}'), '{warehouse}', w.name), '{zone}', z.code),
      replace(replace(replace(replace(replace(coalesce(n ->> 'client_notice_body', 'A temperature event was recorded in zone {zone}.'), '{client}', r.client_name),
        '{zone}', z.code || ' ' || z.name), '{warehouse}', w.name), '{start}', to_char(a.event_start at time zone 'Asia/Kolkata', 'DD Mon YYYY HH12:MI AM')), '{peak}', coalesce(a.peak_value::text, '')))
    on conflict (alert_id, client_id) do nothing;
    if found then
      insert into public.notifications (user_id, kind, title, body, alert_id)
      select p.id, 'NOTICE_PENDING', format('Client notice to approve: %s', r.client_name), format('Zone %s alert affects %s.', z.code, r.client_name), a.id
      from public.profiles p where p.role = 'WAREHOUSE_MANAGER' and p.is_active and p.deleted_at is null
        and exists (select 1 from public.warehouse_managers m where m.user_id = p.id and m.warehouse_id = a.warehouse_id and m.deleted_at is null);
    end if;
  end loop;
  return v_n;
end $$;

-- ---------- notifications ----------
create or replace function public.alert_recipients(p_warehouse_id uuid, p_level integer)
returns table (user_id uuid, email text, phone text) language plpgsql stable security definer set search_path = ''
as $$
declare v_lvl integer := p_level;
begin
  loop
    return query
      select p.id, p.email, p.phone from public.profiles p where p.is_active and p.deleted_at is null and (
        (v_lvl = 0 and p.role = 'STAFF' and p.warehouse_id = p_warehouse_id)
        or (v_lvl = 1 and p.role = 'WAREHOUSE_MANAGER' and exists (select 1 from public.warehouse_managers m where m.user_id = p.id and m.warehouse_id = p_warehouse_id and m.deleted_at is null))
        or (v_lvl >= 2 and p.role = 'SUPER_ADMIN'));
    if found or v_lvl >= 2 then return; end if;
    v_lvl := v_lvl + 1;                                   -- nobody at this level: the next person up gets it
  end loop;
end $$;

create or replace function public.queue_message(p_user uuid, p_email text, p_phone text, p_kind text, p_title text, p_body text, p_alert uuid default null, p_task uuid default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare n jsonb := coalesce((select value from public.app_settings where key = 'notifications'), '{}'::jsonb);
begin
  if p_user is not null then insert into public.notifications (user_id, kind, title, body, alert_id, task_id) values (p_user, p_kind, p_title, p_body, p_alert, p_task); end if;
  if coalesce((n ->> 'email')::boolean, true) and p_email is not null then
    insert into public.notification_outbox (channel, to_address, subject, body, alert_id, task_id) values ('EMAIL', p_email, p_title, p_body, p_alert, p_task); end if;
  if coalesce((n ->> 'whatsapp')::boolean, false) and p_phone is not null then
    insert into public.notification_outbox (channel, to_address, subject, body, alert_id, task_id) values ('WHATSAPP', p_phone, p_title, p_body, p_alert, p_task); end if;
  if coalesce((n ->> 'sms')::boolean, false) and p_phone is not null then
    insert into public.notification_outbox (channel, to_address, subject, body, alert_id, task_id) values ('SMS', p_phone, p_title, p_body, p_alert, p_task); end if;
end $$;

create or replace function public.notify_alert(p_alert_id uuid, p_level integer, p_headline text) returns integer language plpgsql security definer set search_path = ''
as $$
declare a public.alerts; z public.zones; w public.warehouses; r record; v_n integer := 0; v_title text; v_body text;
begin
  select * into a from public.alerts where id = p_alert_id; select * into z from public.zones where id = a.zone_id; select * into w from public.warehouses where id = a.warehouse_id;
  v_title := format('%s %s: %s - zone %s (%s)', a.severity, replace(lower(a.kind::text), '_', ' '), p_headline, z.code, w.code);
  v_body := format('%s alert in zone %s %s at %s since %s India time.%s', a.severity, z.code, z.name, w.name, to_char(a.event_start at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'),
                   case when a.peak_value is not null then format(' Peak %s C (%s C beyond the limit).', a.peak_value, a.peak_deviation) else '' end);
  for r in select * from public.alert_recipients(a.warehouse_id, p_level) loop
    perform public.queue_message(r.user_id, r.email, r.phone, 'ALERT', v_title, v_body, a.id); v_n := v_n + 1;
  end loop;
  update public.alerts set details = coalesce(details, '{}'::jsonb) || jsonb_build_object('last_notified_level', p_level, 'last_notified_at', now()) where id = a.id;
  return v_n;
end $$;

-- ---------- opening and closing ----------
create or replace function public.open_alert(p_kind public.alert_kind, p_sev public.alert_severity, p_sensor uuid, p_zone uuid, p_start timestamptz,
  p_limit numeric, p_peak numeric, p_dev numeric, p_now timestamptz, p_headline text) returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_wh uuid;
begin
  select warehouse_id into v_wh from public.zones where id = p_zone;
  insert into public.alerts (kind, severity, warehouse_id, zone_id, sensor_id, opened_at, event_start, limit_value, peak_value, peak_deviation, duration_min, escalated_at)
  values (p_kind, p_sev, v_wh, p_zone, p_sensor, p_now, p_start, p_limit, p_peak, coalesce(p_dev, 0), greatest(floor(extract(epoch from p_now - p_start) / 60), 0)::integer, p_now)
  on conflict (sensor_id, kind) where recovered_at is null do nothing returning id into v_id;
  if v_id is null then return null; end if;
  perform public.copy_alert_evidence(v_id, p_now);
  perform public.snapshot_alert_stock(v_id, p_now);
  perform public.notify_alert(v_id, 0, p_headline);
  return v_id;
end $$;

create or replace function public.close_alert(p_alert_id uuid, p_recovered timestamptz, p_now timestamptz) returns void language plpgsql security definer set search_path = ''
as $$
begin
  update public.alerts set recovered_at = p_recovered, duration_min = greatest(floor(extract(epoch from p_recovered - event_start) / 60), 0)::integer where id = p_alert_id and recovered_at is null;
  perform public.copy_alert_evidence(p_alert_id, p_now);
  perform public.snapshot_alert_stock(p_alert_id, p_now);
end $$;

-- ---------- the engine ----------
create or replace function public.evaluate_alerts(p_now timestamptz default now()) returns integer language plpgsql security definer set search_path = ''
as $$
declare s record; r public.effective_rule; a public.alerts; l record; zmin numeric; zmax numeric; lo numeric; hi numeric; dev numeric;
  last_ok timestamptz; v_start timestamptz; v_peak numeric; v_peak_val numeric; dur integer; delay integer; sev public.alert_severity; v_kind public.alert_kind;
  lb timestamptz; v_rec timestamptz; v_opened integer := 0; v_id uuid; v_bad numeric; v_win timestamptz := p_now - interval '24 hours'; lim numeric;
begin
  -- 1. temperature sensors (sensor and manual readings alike)
  for s in select * from public.sensors where type = 'TEMPERATURE' and status <> 'RETIRED' and deleted_at is null and last_seen_at is not null loop
    r := public.effective_rule(s.zone_id);
    continue when not r.enabled;
    select temp_min, temp_max into zmin, zmax from public.zones where id = s.zone_id;
    lo := coalesce(r.min_temp, zmin); hi := coalesce(r.max_temp, zmax);
    continue when lo is null and hi is null;
    select recorded_at, value into l from public.readings where sensor_id = s.id and recorded_at <= p_now order by recorded_at desc limit 1;
    continue when not found;
    continue when not s.is_manual and p_now - l.recorded_at > make_interval(mins => r.offline_after_min);   -- silent sensors raise OFFLINE instead
    dev := public.temp_dev(l.value, lo, hi, r.tolerance_deg, s.zone_id, l.recorded_at);
    if dev is not null then
      select max(recorded_at) into last_ok from public.readings where sensor_id = s.id and recorded_at > v_win and recorded_at <= p_now
         and public.temp_dev(value, lo, hi, r.tolerance_deg, s.zone_id, recorded_at) is null;
      select min(recorded_at), max(public.temp_dev(value, lo, hi, r.tolerance_deg, s.zone_id, recorded_at)) into v_start, v_peak from public.readings
       where sensor_id = s.id and recorded_at > coalesce(last_ok, v_win) and recorded_at <= p_now;
      select value into v_peak_val from public.readings where sensor_id = s.id and recorded_at > coalesce(last_ok, v_win) and recorded_at <= p_now
         and public.temp_dev(value, lo, hi, r.tolerance_deg, s.zone_id, recorded_at) = v_peak order by recorded_at limit 1;
      v_kind := case when l.value > coalesce(hi, 1e9) then 'TEMP_HIGH' else 'TEMP_LOW' end;
      lim := case when v_kind = 'TEMP_HIGH' then hi else lo end;
      dur := greatest(floor(extract(epoch from p_now - v_start) / 60), 0)::integer;
      delay := case when s.is_manual then 0 else r.delay_min end;
      sev := case when v_peak > r.critical_deviation_deg or dur >= r.critical_after_min then 'CRITICAL' else 'WARNING' end;
      select * into a from public.alerts where sensor_id = s.id and kind = v_kind and recovered_at is null;
      if found then
        update public.alerts set duration_min = dur, peak_deviation = greatest(peak_deviation, v_peak),
               peak_value = case when v_peak > peak_deviation then v_peak_val else peak_value end
         where id = a.id and (duration_min is distinct from dur or v_peak > peak_deviation);
        if a.severity = 'WARNING' and sev = 'CRITICAL' then
          update public.alerts set severity = 'CRITICAL', escalated_at = p_now where id = a.id;
          perform public.copy_alert_evidence(a.id, p_now);
          perform public.notify_alert(a.id, 0, 'now CRITICAL');
        end if;
      elsif dur >= delay then
        v_id := public.open_alert(v_kind, sev, s.id, s.zone_id, v_start, lim, v_peak_val, v_peak, p_now, 'temperature out of range');
        if v_id is not null then v_opened := v_opened + 1; end if;
      end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind in ('TEMP_HIGH', 'TEMP_LOW') and recovered_at is null loop
        select max(recorded_at) into lb from public.readings where sensor_id = s.id and recorded_at >= a.event_start and recorded_at <= p_now
           and public.temp_dev(value, lo, hi, r.tolerance_deg, s.zone_id, recorded_at) is not null;
        lb := coalesce(lb, a.event_start);
        if l.recorded_at - lb >= make_interval(mins => r.recovery_min) then
          select min(recorded_at) into v_rec from public.readings where sensor_id = s.id and recorded_at > lb and recorded_at <= p_now;
          perform public.close_alert(a.id, coalesce(v_rec, l.recorded_at), p_now);
        end if;
      end loop;
    end if;
  end loop;

  -- 2. sensors that went silent
  for s in select * from public.sensors where status in ('ACTIVE', 'OFFLINE') and not is_manual and deleted_at is null and last_seen_at is not null loop
    r := public.effective_rule(s.zone_id);
    continue when not r.enabled;
    if p_now - s.last_seen_at > make_interval(mins => r.offline_after_min) then
      v_id := public.open_alert('OFFLINE', 'WARNING', s.id, s.zone_id, s.last_seen_at, null, null, 0, p_now, 'no readings');
      if v_id is not null then v_opened := v_opened + 1; end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind = 'OFFLINE' and recovered_at is null loop perform public.close_alert(a.id, s.last_seen_at, p_now); end loop;
    end if;
  end loop;

  -- 3. door, power and compressor state sensors (door: 1 = open; power: 1 = mains on; compressor: 1 = running)
  for s in select * from public.sensors where type in ('DOOR', 'POWER', 'COMPRESSOR') and status <> 'RETIRED' and not is_manual and deleted_at is null and last_seen_at is not null loop
    r := public.effective_rule(s.zone_id);
    continue when not r.enabled;
    v_bad := case when s.type = 'DOOR' then 1 else 0 end;
    v_kind := case s.type when 'DOOR' then 'DOOR_OPEN' when 'POWER' then 'POWER_FAILURE' else 'COMPRESSOR_FAULT' end;
    select recorded_at, value into l from public.readings where sensor_id = s.id and recorded_at <= p_now order by recorded_at desc limit 1;
    continue when not found or p_now - l.recorded_at > make_interval(mins => r.offline_after_min);
    if l.value = v_bad then
      select max(recorded_at) into last_ok from public.readings where sensor_id = s.id and recorded_at > v_win and recorded_at <= p_now and value <> v_bad;
      select min(recorded_at) into v_start from public.readings where sensor_id = s.id and recorded_at > coalesce(last_ok, v_win) and recorded_at <= p_now;
      dur := greatest(floor(extract(epoch from p_now - v_start) / 60), 0)::integer;
      delay := case when s.type = 'DOOR' then r.door_open_after_min else 0 end;
      select * into a from public.alerts where sensor_id = s.id and kind = v_kind and recovered_at is null;
      if found then
        update public.alerts set duration_min = dur where id = a.id and duration_min is distinct from dur;
      elsif dur >= delay then
        v_id := public.open_alert(v_kind, (case when s.type = 'DOOR' then 'WARNING' else 'CRITICAL' end)::public.alert_severity, s.id, s.zone_id, v_start, null, null, 0, p_now,
                                  case s.type when 'DOOR' then 'door left open' when 'POWER' then 'power failure' else 'compressor fault' end);
        if v_id is not null then v_opened := v_opened + 1; end if;
      end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind = v_kind and recovered_at is null loop perform public.close_alert(a.id, l.recorded_at, p_now); end loop;
    end if;
  end loop;

  -- 4. humidity
  for s in select * from public.sensors where type = 'HUMIDITY' and status <> 'RETIRED' and not is_manual and deleted_at is null and last_seen_at is not null loop
    r := public.effective_rule(s.zone_id);
    continue when not r.enabled or (r.humidity_min is null and r.humidity_max is null);
    select recorded_at, value into l from public.readings where sensor_id = s.id and recorded_at <= p_now order by recorded_at desc limit 1;
    continue when not found or p_now - l.recorded_at > make_interval(mins => r.offline_after_min);
    if l.value < coalesce(r.humidity_min, -1) or l.value > coalesce(r.humidity_max, 101) then
      select max(recorded_at) into last_ok from public.readings where sensor_id = s.id and recorded_at > v_win and recorded_at <= p_now
         and value >= coalesce(r.humidity_min, -1) and value <= coalesce(r.humidity_max, 101);
      select min(recorded_at) into v_start from public.readings where sensor_id = s.id and recorded_at > coalesce(last_ok, v_win) and recorded_at <= p_now;
      dur := greatest(floor(extract(epoch from p_now - v_start) / 60), 0)::integer;
      select * into a from public.alerts where sensor_id = s.id and kind = 'HUMIDITY' and recovered_at is null;
      if found then update public.alerts set duration_min = dur where id = a.id and duration_min is distinct from dur;
      elsif dur >= r.humidity_delay_min then
        v_id := public.open_alert('HUMIDITY', 'WARNING', s.id, s.zone_id, v_start, case when l.value > coalesce(r.humidity_max, 101) then r.humidity_max else r.humidity_min end, l.value, 0, p_now, 'humidity out of range');
        if v_id is not null then v_opened := v_opened + 1; end if;
      end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind = 'HUMIDITY' and recovered_at is null loop perform public.close_alert(a.id, l.recorded_at, p_now); end loop;
    end if;
  end loop;

  -- 5. calibration due and battery low
  for s in select * from public.sensors where status <> 'RETIRED' and not is_manual and deleted_at is null loop
    r := public.effective_rule(s.zone_id);
    continue when not r.enabled;
    if s.calibration_due_at is not null and s.calibration_due_at <= (p_now at time zone 'Asia/Kolkata')::date + r.calibration_warn_days then
      v_id := public.open_alert('CALIBRATION_DUE', 'WARNING', s.id, s.zone_id, p_now, null, null, 0, p_now, 'calibration due ' || s.calibration_due_at);
      if v_id is not null then v_opened := v_opened + 1; end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind = 'CALIBRATION_DUE' and recovered_at is null loop perform public.close_alert(a.id, p_now, p_now); end loop;
    end if;
    if s.battery_pct is not null and s.battery_pct < r.battery_low_pct then
      v_id := public.open_alert('BATTERY_LOW', 'WARNING', s.id, s.zone_id, p_now, null, s.battery_pct, 0, p_now, 'battery ' || s.battery_pct || '%');
      if v_id is not null then v_opened := v_opened + 1; end if;
    else
      for a in select * from public.alerts where sensor_id = s.id and kind = 'BATTERY_LOW' and recovered_at is null loop perform public.close_alert(a.id, p_now, p_now); end loop;
    end if;
  end loop;

  -- 6. CRITICAL alerts nobody acknowledged go to the next person: staff -> manager -> administrator
  for a in select * from public.alerts where severity = 'CRITICAL' and status = 'OPEN' and escalation_level < 2 loop
    r := public.effective_rule(a.zone_id);
    if p_now - coalesce(a.escalated_at, a.opened_at) >= make_interval(mins => r.critical_ack_min) then
      update public.alerts set escalation_level = escalation_level + 1, escalated_at = p_now where id = a.id;
      perform public.notify_alert(a.id, a.escalation_level + 1, format('NOT ACKNOWLEDGED (escalation %s)', a.escalation_level + 1));
    end if;
  end loop;
  return v_opened;
end $$;

-- ---------- lifecycle: OPEN -> ACKNOWLEDGED -> RESOLVED ----------
create or replace function public.acknowledge_alert(p_alert_id uuid) returns void language plpgsql security definer set search_path = ''
as $$
declare a public.alerts;
begin
  select * into a from public.alerts where id = p_alert_id for update;
  if not found then raise exception 'Alert not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(a.warehouse_id) then raise exception 'Not allowed in this warehouse' using errcode = '42501'; end if;
  if a.status <> 'OPEN' then raise exception 'Alert is already %', a.status using errcode = 'WMS03'; end if;
  update public.alerts set status = 'ACKNOWLEDGED', acknowledged_by = auth.uid(), acknowledged_at = now() where id = a.id;
end $$;

create or replace function public.resolve_alert(p_alert_id uuid, p_cause text, p_action text, p_equipment_id uuid default null, p_create_task boolean default false, p_task_due date default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare a public.alerts; v_task uuid;
begin
  select * into a from public.alerts where id = p_alert_id for update;
  if not found then raise exception 'Alert not found' using errcode = 'P0002'; end if;
  if not public.can_write_warehouse(a.warehouse_id) then raise exception 'Only an administrator or the warehouse manager can resolve alerts' using errcode = '42501'; end if;
  if a.status = 'RESOLVED' then raise exception 'Alert is already resolved' using errcode = 'WMS03'; end if;
  if coalesce(trim(p_cause), '') = '' or coalesce(trim(p_action), '') = '' then raise exception 'The cause and the action taken are required' using errcode = 'WMS08'; end if;
  if p_equipment_id is not null then
    if not exists (select 1 from public.equipment where id = p_equipment_id and warehouse_id = a.warehouse_id) then raise exception 'Equipment is not in this warehouse' using errcode = '22023'; end if;
    if p_create_task then
      insert into public.maintenance_tasks (equipment_id, title, due_date, alert_id) values (p_equipment_id, 'Repair after alert', coalesce(p_task_due, public.today_ist()), a.id) returning id into v_task;
    end if;
  end if;
  perform public.copy_alert_evidence(a.id, now());
  perform public.snapshot_alert_stock(a.id, now());
  update public.alerts set status = 'RESOLVED', resolved_by = auth.uid(), resolved_at = now(), cause = p_cause, action_taken = p_action,
         acknowledged_by = coalesce(acknowledged_by, auth.uid()), acknowledged_at = coalesce(acknowledged_at, now()),
         equipment_id = coalesce(p_equipment_id, equipment_id), maintenance_task_id = coalesce(v_task, maintenance_task_id) where id = a.id;
end $$;

create or replace function public.approve_client_notice(p_notice_id uuid, p_subject text default null, p_body text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare n public.client_notices; c public.clients; r record;
begin
  select * into n from public.client_notices where id = p_notice_id for update;
  if not found then raise exception 'Notice not found' using errcode = 'P0002'; end if;
  if not public.can_write_warehouse(n.warehouse_id) then raise exception 'Only an administrator or the warehouse manager can approve client notices' using errcode = '42501'; end if;
  if n.status <> 'DRAFT' then raise exception 'Notice is already %', n.status using errcode = 'WMS03'; end if;
  update public.client_notices set status = 'APPROVED', approved_by = auth.uid(), approved_at = now(),
         subject = coalesce(nullif(trim(p_subject), ''), subject), body = coalesce(nullif(trim(p_body), ''), body) where id = n.id returning * into n;
  select * into c from public.clients where id = n.client_id;
  perform public.queue_message(null, c.email, c.phone, 'CLIENT_NOTICE', n.subject, n.body, n.alert_id);
  for r in select id from public.profiles where role = 'CLIENT' and client_id = n.client_id and is_active and deleted_at is null loop
    perform public.queue_message(r.id, null, null, 'CLIENT_NOTICE', n.subject, n.body, n.alert_id);
  end loop;
end $$;

create or replace function public.reject_client_notice(p_notice_id uuid) returns void language plpgsql security definer set search_path = ''
as $$
declare n public.client_notices;
begin
  select * into n from public.client_notices where id = p_notice_id for update;
  if not found or not public.can_write_warehouse(n.warehouse_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  update public.client_notices set status = 'REJECTED', approved_by = auth.uid(), approved_at = now() where id = n.id and status = 'DRAFT';
end $$;

create or replace function public.mark_notifications_read(p_ids uuid[] default null) returns void language sql security definer set search_path = ''
as $$ update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null and (p_ids is null or id = any (p_ids)) $$;

-- >>> 20261118015103_phase4_reports.sql
-- =====================================================================
-- Phase 4 part 3: roll-up, live overview, series, client compliance report, maintenance, notification dispatch.
-- =====================================================================
create extension if not exists pg_net;

-- ---------- roll-up: raw readings older than the retention window become hourly min / max / avg; alert evidence is copied first ----------
create or replace function public.rollup_readings(p_now timestamptz default now()) returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_days integer := greatest(public.cc('raw_retention_days', 30)::integer, public.cc('late_days', 7)::integer + 1); v_cut timestamptz; a record; v_ev integer := 0;
  v_hourly integer; v_del bigint := 0; v_old integer; p record; v_up timestamptz; v_parts integer := 0;
begin
  perform public.ensure_reading_partitions(2, 3);
  v_cut := date_trunc('hour', p_now - make_interval(days => v_days));
  -- evidence first: any alert whose evidence window reaches back before the cut-off keeps its raw rows forever
  for a in select id from public.alerts where event_start - make_interval(mins => public.cc('evidence_before_min', 30)::integer) < v_cut loop
    v_ev := v_ev + public.copy_alert_evidence(a.id, p_now);
  end loop;
  insert into public.readings_hourly (sensor_id, hour, min_value, max_value, avg_value, n)
  select sensor_id, date_trunc('hour', recorded_at), min(value), max(value), round(avg(value), 2), count(*)::integer
    from public.readings where recorded_at < v_cut group by sensor_id, date_trunc('hour', recorded_at)
  on conflict (sensor_id, hour) do update set min_value = least(public.readings_hourly.min_value, excluded.min_value),
    max_value = greatest(public.readings_hourly.max_value, excluded.max_value),
    avg_value = round((public.readings_hourly.avg_value * public.readings_hourly.n + excluded.avg_value * excluded.n) / (public.readings_hourly.n + excluded.n), 2),
    n = public.readings_hourly.n + excluded.n;
  get diagnostics v_hourly = row_count;
  delete from public.readings where recorded_at < v_cut;
  get diagnostics v_del = row_count;
  for p in select c.relname from pg_inherits i join pg_class c on c.oid = i.inhrelid join pg_class pa on pa.oid = i.inhparent
           where pa.relname = 'readings' and pa.relnamespace = 'public'::regnamespace loop
    v_up := (make_date(substring(p.relname from 'y(\d{4})m')::integer, substring(p.relname from 'm(\d{2})$')::integer, 1) + interval '1 month')::timestamp at time zone 'UTC';
    if v_up <= v_cut then execute format('drop table public.%I', p.relname); v_parts := v_parts + 1; end if;
  end loop;
  delete from public.readings_hourly where hour < p_now - make_interval(days => public.cc('hourly_retention_days', 730)::integer);
  get diagnostics v_old = row_count;
  return jsonb_build_object('cutoff', v_cut, 'hourly_rows', v_hourly, 'raw_deleted', v_del, 'evidence_rows', v_ev, 'partitions_dropped', v_parts, 'hourly_expired', v_old);
end $$;

-- ---------- live overview: one row per zone ----------
create or replace function public.cold_chain_overview(p_warehouse_id uuid)
returns table (zone_id uuid, zone_code text, zone_name text, storage_type public.storage_type, temp_min numeric, temp_max numeric, current_value numeric, last_at timestamptz,
               sensor_count integer, manual_only boolean, offline_after_min integer, open_alerts integer, worst_severity text, spark jsonb)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.can_read_warehouse(p_warehouse_id) then raise exception 'Not allowed in this warehouse' using errcode = '42501'; end if;
  return query
  select z.id, z.code, z.name, z.storage_type, z.temp_min, z.temp_max,
    (select s.last_value from public.sensors s where s.zone_id = z.id and s.type = 'TEMPERATURE' and s.deleted_at is null and s.status <> 'RETIRED' and s.last_seen_at is not null order by s.last_seen_at desc limit 1),
    (select max(s.last_seen_at) from public.sensors s where s.zone_id = z.id and s.type = 'TEMPERATURE' and s.deleted_at is null and s.status <> 'RETIRED'),
    (select count(*)::integer from public.sensors s where s.zone_id = z.id and s.deleted_at is null and s.status <> 'RETIRED'),
    not exists (select 1 from public.sensors s where s.zone_id = z.id and s.deleted_at is null and s.status <> 'RETIRED' and not s.is_manual and s.type = 'TEMPERATURE'),
    (public.effective_rule(z.id)).offline_after_min,
    (select count(*)::integer from public.alerts a where a.zone_id = z.id and a.recovered_at is null and a.status <> 'RESOLVED'),
    (select case when count(*) = 0 then null when bool_or(a.severity = 'CRITICAL') then 'CRITICAL' else 'WARNING' end from public.alerts a where a.zone_id = z.id and a.recovered_at is null and a.status <> 'RESOLVED'
        and a.kind in ('TEMP_HIGH', 'TEMP_LOW', 'POWER_FAILURE', 'COMPRESSOR_FAULT', 'HUMIDITY', 'DOOR_OPEN')),
    (select jsonb_agg(jsonb_build_object('t', x.b, 'v', x.v) order by x.b) from (
        select date_bin('30 minutes', r.recorded_at, timestamptz 'epoch') b, round(avg(r.value), 1) v from public.readings r join public.sensors s on s.id = r.sensor_id
         where s.zone_id = z.id and s.type = 'TEMPERATURE' and r.recorded_at >= now() - interval '24 hours' group by 1) x)
  from public.zones z where z.warehouse_id = p_warehouse_id and z.deleted_at is null and z.is_active order by z.code;
end $$;

-- ---------- chart series (raw, or hourly once the raw rows were rolled up) ----------
create or replace function public.zone_series(p_zone_id uuid, p_from timestamptz, p_to timestamptz, p_bucket_min integer default 15)
returns table (bucket timestamptz, min_v numeric, max_v numeric, avg_v numeric, n integer)
language plpgsql stable security definer set search_path = ''
as $$
declare z public.zones; v_wh boolean; v_bin interval := make_interval(mins => greatest(p_bucket_min, 1)); v_hbin interval := make_interval(mins => greatest(p_bucket_min, 60));
begin
  select * into z from public.zones where id = p_zone_id and deleted_at is null;
  if not found then raise exception 'Zone not found' using errcode = 'P0002'; end if;
  v_wh := public.can_read_warehouse(z.warehouse_id);
  if not v_wh and not (public.is_client() and exists (select 1 from public.slot_allocations a where a.zone_id = p_zone_id and a.client_id = public.current_client_id() and not a.cancelled)) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query
  with win as (select (a.start_date::timestamp at time zone 'Asia/Kolkata') t0, ((least(coalesce(a.end_date, date '9998-12-31'), date '9998-12-31') + 1)::timestamp at time zone 'Asia/Kolkata') t1
                 from public.slot_allocations a where not v_wh and a.zone_id = p_zone_id and a.client_id = public.current_client_id() and not a.cancelled),
  ss as (select s.id from public.sensors s where s.zone_id = p_zone_id and s.type = 'TEMPERATURE' and s.deleted_at is null),
  raw as (select date_bin(v_bin, r.recorded_at, timestamptz 'epoch') b, r.value v from public.readings r
           where r.sensor_id in (select id from ss) and r.recorded_at >= p_from and r.recorded_at < p_to
             and (v_wh or exists (select 1 from win w where r.recorded_at >= w.t0 and r.recorded_at < w.t1))),
  hr as (select date_bin(v_hbin, h.hour, timestamptz 'epoch') b, h.min_value mn, h.max_value mx, h.avg_value av, h.n from public.readings_hourly h
          where h.sensor_id in (select id from ss) and h.hour >= p_from and h.hour < p_to
            and (v_wh or exists (select 1 from win w where h.hour >= w.t0 and h.hour < w.t1)))
  select x.b, x.mn, x.mx, x.av, x.n from (
    select raw.b, min(raw.v) mn, max(raw.v) mx, round(avg(raw.v), 2) av, count(*)::integer n from raw group by raw.b
    union all
    select hr.b, min(hr.mn), max(hr.mx), round(sum(hr.av * hr.n) / sum(hr.n), 2), sum(hr.n)::integer from hr group by hr.b) x order by x.b;
end $$;

-- ---------- client compliance: min / max / average / time out of range for exactly the periods and places their stock was there ----------
create or replace function public.client_temperature_report(p_client_id uuid, p_from date, p_to date)
returns table (zone_id uuid, zone_code text, zone_name text, temp_min numeric, temp_max numeric, slots text[], brigades integer, from_date date, to_date date,
               min_c numeric, max_c numeric, avg_c numeric, readings integer, minutes_out numeric, minutes_covered numeric, minutes_period numeric, approx boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare v_gap numeric := public.cc('gap_cap_min', 15);
begin
  if public.is_accountant() or not public.can_see_client(p_client_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
  with per as (
    select a.zone_id zid, a.start_date, a.end_date, array_agg(distinct s.code order by s.code) slots, count(*)::integer brigades
      from public.slot_allocations a join public.brigade_slots s on s.id = a.slot_id
     where a.client_id = p_client_id and not a.cancelled and a.start_date <= p_to and coalesce(a.end_date, p_to) >= p_from
       and (not public.is_client() or public.is_my_client(p_client_id))
     group by a.zone_id, a.start_date, a.end_date),
  p2 as (
    select row_number() over () pk, per.*, z.code zc, z.name zn, z.temp_min zmin, z.temp_max zmax,
           greatest(per.start_date, p_from) d0, least(coalesce(per.end_date, p_to), p_to) d1,
           (greatest(per.start_date, p_from)::timestamp at time zone 'Asia/Kolkata') t0,
           ((least(coalesce(per.end_date, p_to), p_to) + 1)::timestamp at time zone 'Asia/Kolkata') t1
      from per join public.zones z on z.id = per.zid),
  obs as (
    select p2.pk, rd.sensor_id, rd.value, rd.recorded_at,
           least(coalesce(extract(epoch from lead(rd.recorded_at) over (partition by p2.pk, rd.sensor_id order by rd.recorded_at) - rd.recorded_at) / 60, v_gap), v_gap) dur,
           (rd.value > p2.zmax or rd.value < p2.zmin) is true as is_out
      from p2 join public.sensors se on se.zone_id = p2.zid and se.type = 'TEMPERATURE' and se.deleted_at is null
      join public.readings rd on rd.sensor_id = se.id and rd.recorded_at >= p2.t0 and rd.recorded_at < p2.t1),
  ra as (select pk, min(value) mn, max(value) mx, sum(value) sm, count(*) c, sum(case when is_out then dur else 0 end) mo, sum(dur) mc from obs group by pk),
  ha as (select p2.pk, min(h.min_value) mn, max(h.max_value) mx, sum(h.avg_value * h.n) sm, sum(h.n) c,
                sum(case when h.avg_value > p2.zmax or h.avg_value < p2.zmin then 60 else 0 end) mo, count(*) * 60 mc
           from p2 join public.sensors se on se.zone_id = p2.zid and se.type = 'TEMPERATURE' and se.deleted_at is null
           join public.readings_hourly h on h.sensor_id = se.id and h.hour >= p2.t0 and h.hour < p2.t1 group by p2.pk)
  select p2.zid, p2.zc, p2.zn, p2.zmin, p2.zmax, p2.slots, p2.brigades, p2.d0, p2.d1,
         least(ra.mn, ha.mn), greatest(ra.mx, ha.mx),
         case when coalesce(ra.c, 0) + coalesce(ha.c, 0) = 0 then null else round((coalesce(ra.sm, 0) + coalesce(ha.sm, 0)) / (coalesce(ra.c, 0) + coalesce(ha.c, 0)), 2) end,
         (coalesce(ra.c, 0) + coalesce(ha.c, 0))::integer, round(coalesce(ra.mo, 0) + coalesce(ha.mo, 0), 1), round(coalesce(ra.mc, 0) + coalesce(ha.mc, 0), 1),
         round(extract(epoch from p2.t1 - p2.t0) / 60, 0), ha.pk is not null
    from p2 left join ra on ra.pk = p2.pk left join ha on ha.pk = p2.pk order by p2.zc, p2.d0;
end $$;

create or replace function public.client_lorry_temps(p_client_id uuid, p_from date, p_to date)
returns table (doc_type text, doc_no text, at timestamptz, lorry_number text, temp_c numeric)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if public.is_accountant() or not public.can_see_client(p_client_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
  select 'INWARD_RECEIPT', r.receipt_no, r.received_at, g.lorry_number, g.lorry_temp_c from public.inward_receipts r join public.gate_entries g on g.id = r.gate_entry_id
   where r.client_id = p_client_id and r.status = 'CONFIRMED' and (r.received_at at time zone 'Asia/Kolkata')::date between p_from and p_to
  union all
  select 'DELIVERY_CHALLAN', c.challan_no, c.dispatched_at, g.lorry_number, c.dispatch_temp_c from public.delivery_challans c join public.gate_entries g on g.id = c.gate_entry_id
   where c.client_id = p_client_id and c.status = 'CONFIRMED' and (c.dispatched_at at time zone 'Asia/Kolkata')::date between p_from and p_to
  order by 3;
end $$;

-- ---------- maintenance ----------
create or replace function public.complete_maintenance_task(p_task_id uuid, p_notes text default null, p_photos text[] default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.maintenance_tasks; e public.equipment; v_today date := public.today_ist();
begin
  select * into t from public.maintenance_tasks where id = p_task_id for update;
  if not found then raise exception 'Task not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(t.warehouse_id) then raise exception 'Not allowed in this warehouse' using errcode = '42501'; end if;
  if t.status in ('DONE', 'CANCELLED') then raise exception 'Task is already %', t.status using errcode = 'WMS03'; end if;
  update public.maintenance_tasks set status = 'DONE', completed_at = now(), completed_by = auth.uid(), notes = coalesce(p_notes, notes), photos = coalesce(p_photos, photos) where id = t.id;
  select * into e from public.equipment where id = t.equipment_id for update;
  update public.equipment set last_service_on = v_today where id = e.id;
  if e.service_interval_days is not null and not exists (select 1 from public.maintenance_tasks m where m.equipment_id = e.id and m.status in ('OPEN', 'IN_PROGRESS') and m.id <> t.id and m.alert_id is null) then
    insert into public.maintenance_tasks (equipment_id, title, due_date, assigned_to) values (e.id, 'Scheduled service', v_today + e.service_interval_days, t.assigned_to);
    update public.equipment set next_service_due = v_today + e.service_interval_days where id = e.id;
  end if;
end $$;

create or replace function public.update_maintenance_task(p_task_id uuid, p_status public.task_status, p_notes text default null, p_photos text[] default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.maintenance_tasks;
begin
  select * into t from public.maintenance_tasks where id = p_task_id for update;
  if not found then raise exception 'Task not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(t.warehouse_id) then raise exception 'Not allowed in this warehouse' using errcode = '42501'; end if;
  if p_status = 'DONE' then perform public.complete_maintenance_task(p_task_id, p_notes, p_photos); return; end if;
  if p_status = 'CANCELLED' and not public.can_write_warehouse(t.warehouse_id) then raise exception 'Only a manager can cancel a task' using errcode = '42501'; end if;
  update public.maintenance_tasks set status = p_status, notes = coalesce(p_notes, notes), photos = coalesce(p_photos, photos) where id = t.id;
end $$;

-- 7 days and 1 day before the due date: in-app notice and email to the assignee and the warehouse managers
create or replace function public.maintenance_reminders(p_now timestamptz default now()) returns integer language plpgsql security definer set search_path = ''
as $$
declare t record; v_today date := (p_now at time zone 'Asia/Kolkata')::date; v_n integer := 0; r record; v_days integer; v_title text;
begin
  for t in select m.*, e.name ename from public.maintenance_tasks m join public.equipment e on e.id = m.equipment_id
            where m.status in ('OPEN', 'IN_PROGRESS') and m.due_date - v_today between 0 and 7 and (not m.reminded_7 or not m.reminded_1) loop
    v_days := t.due_date - v_today;
    if (v_days <= 1 and not t.reminded_1) or (v_days > 1 and not t.reminded_7) then
      v_title := format('Maintenance due %s: %s - %s', case v_days when 0 then 'today' when 1 then 'tomorrow' else 'in ' || v_days || ' days' end, t.ename, t.title);
      for r in select p.id, p.email, p.phone from public.profiles p where p.is_active and p.deleted_at is null and (p.id = t.assigned_to or (p.role = 'WAREHOUSE_MANAGER'
                 and exists (select 1 from public.warehouse_managers w where w.user_id = p.id and w.warehouse_id = t.warehouse_id and w.deleted_at is null))) loop
        perform public.queue_message(r.id, r.email, r.phone, 'MAINTENANCE', v_title, format('Due %s.', t.due_date), null, t.id); v_n := v_n + 1;
      end loop;
      update public.maintenance_tasks set reminded_7 = reminded_7 or v_days <= 7, reminded_1 = reminded_1 or v_days <= 1 where id = t.id;
    end if;
  end loop;
  return v_n;
end $$;

-- ---------- hand the outbox to the notify-alert Edge Function (needs functions_url and cron_secret in internal_secrets) ----------
create or replace function public.dispatch_notifications() returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_url text := (select value from public.internal_secrets where key = 'functions_url'); v_sec text := (select value from public.internal_secrets where key = 'cron_secret');
begin
  if v_url is null or v_sec is null or not exists (select 1 from public.notification_outbox where status = 'PENDING') then return false; end if;
  perform net.http_post(url := v_url || '/notify-alert', headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_sec), body := '{}'::jsonb);
  return true;
exception when others then return false;
end $$;

-- >>> 20261118015132_phase4_security.sql
-- =====================================================================
-- Phase 4 part 4: RLS, grants, storage, audit, realtime and the cron schedule.
-- Admin sees everything; managers and staff their warehouses; staff cannot change rules, keys or calibration; a client sees only
-- readings of zones during the days its stock was there. The ingest function is the only writer of sensor readings. No accountant access.
-- =====================================================================
alter table public.sensors enable row level security;
alter table public.device_keys enable row level security;
alter table public.calibration_log enable row level security;
alter table public.readings enable row level security;
alter table public.readings_hourly enable row level security;
alter table public.equipment enable row level security;
alter table public.maintenance_tasks enable row level security;
alter table public.alert_rules enable row level security;
alter table public.defrost_windows enable row level security;
alter table public.alerts enable row level security;
alter table public.alert_evidence enable row level security;
alter table public.alert_stock enable row level security;
alter table public.notifications enable row level security;
alter table public.notification_outbox enable row level security;
alter table public.client_notices enable row level security;
alter table public.internal_secrets enable row level security;

-- may this client see a reading? Only inside the India calendar days of its allocations in that zone
create or replace function public.reading_visible_to_client(p_sensor_id uuid, p_ts timestamptz) returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_client() and exists (
    select 1 from public.slot_allocations a join public.sensors s on s.zone_id = a.zone_id
     where s.id = p_sensor_id and a.client_id = public.current_client_id() and not a.cancelled
       and (p_ts at time zone 'Asia/Kolkata')::date between a.start_date and coalesce(a.end_date, date '9998-12-31'))
$$;

-- sensors, rules, calibration: admin and the warehouse manager write; managers and staff read their warehouses
create policy sensors_select on public.sensors for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy sensors_insert on public.sensors for insert to authenticated with check (public.can_write_warehouse(warehouse_id) and not is_manual);
create policy sensors_update on public.sensors for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy device_keys_select on public.device_keys for select to authenticated using (public.is_admin());
create policy calibration_log_select on public.calibration_log for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy readings_select_staff on public.readings for select to authenticated using (exists (select 1 from public.sensors s where s.id = sensor_id));
create policy readings_select_client on public.readings for select to authenticated using (public.reading_visible_to_client(sensor_id, recorded_at));
create policy readings_hourly_select_staff on public.readings_hourly for select to authenticated using (exists (select 1 from public.sensors s where s.id = sensor_id));
create policy readings_hourly_select_client on public.readings_hourly for select to authenticated using (public.reading_visible_to_client(sensor_id, hour));
create policy alert_rules_select on public.alert_rules for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy alert_rules_insert on public.alert_rules for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy alert_rules_update on public.alert_rules for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy defrost_select on public.defrost_windows for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy defrost_insert on public.defrost_windows for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy defrost_update on public.defrost_windows for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy defrost_delete on public.defrost_windows for delete to authenticated using (public.can_write_warehouse(warehouse_id));
create policy equipment_select on public.equipment for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy equipment_insert on public.equipment for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy equipment_update on public.equipment for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy tasks_select on public.maintenance_tasks for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy tasks_insert on public.maintenance_tasks for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy tasks_update on public.maintenance_tasks for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));

-- alerts: warehouse people see theirs; a client sees an alert only when its own stock was affected
create or replace function public.client_affected_by_alert(p_alert_id uuid) returns boolean language sql stable security definer set search_path = ''
as $$ select public.is_client() and exists (select 1 from public.alert_stock s where s.alert_id = p_alert_id and s.client_id = public.current_client_id()) $$;
create policy alerts_select on public.alerts for select to authenticated using (public.can_read_warehouse(warehouse_id) or public.client_affected_by_alert(id));
create policy alert_evidence_select on public.alert_evidence for select to authenticated using (exists (select 1 from public.alerts a where a.id = alert_id and public.can_read_warehouse(a.warehouse_id)));
create policy alert_stock_select on public.alert_stock for select to authenticated using (public.is_my_client(client_id)
  or exists (select 1 from public.alerts a where a.id = alert_id and public.can_read_warehouse(a.warehouse_id)));
create policy client_notices_select on public.client_notices for select to authenticated using (public.can_read_warehouse(warehouse_id) or (public.is_my_client(client_id) and status = 'APPROVED'));
create policy notifications_select on public.notifications for select to authenticated using (user_id = auth.uid());
create policy outbox_select on public.notification_outbox for select to authenticated using (public.is_admin());

-- table grants: writes go through the functions above (or the policies for sensors, rules, equipment)
revoke all on public.internal_secrets, public.notification_outbox from anon, authenticated;
grant select on public.notification_outbox to authenticated;
revoke insert, update, delete on public.device_keys, public.calibration_log, public.readings, public.readings_hourly, public.alerts, public.alert_evidence, public.alert_stock,
  public.notifications, public.client_notices from authenticated;
revoke all on public.readings, public.readings_hourly, public.sensors, public.device_keys, public.calibration_log, public.alert_rules, public.defrost_windows, public.equipment,
  public.maintenance_tasks, public.alerts, public.alert_evidence, public.alert_stock, public.notifications, public.client_notices from anon;
revoke delete on public.sensors, public.alert_rules, public.equipment, public.maintenance_tasks from authenticated;
-- staff never write rules, sensors, equipment: the policies above already require can_write_warehouse (admin or the warehouse's manager)

-- storage: calibration certificates, manual-reading photos and maintenance photos live in one private bucket, first folder = warehouse id
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('coldchain', 'coldchain', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']) on conflict (id) do nothing;
create policy wms_coldchain_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'coldchain' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$' and public.can_operate_warehouse(((storage.foldername(name))[1])::uuid));
create policy wms_coldchain_select on storage.objects for select to authenticated
  using (bucket_id = 'coldchain' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$' and public.can_read_warehouse(((storage.foldername(name))[1])::uuid));

-- audit: rules, keys, calibration, sensors, equipment, alert changes (including resolutions) and client notices
do $$
declare t text;
begin
  foreach t in array array['sensors', 'device_keys', 'calibration_log', 'alert_rules', 'defrost_windows', 'alerts', 'equipment', 'maintenance_tasks', 'client_notices'] loop
    execute format('create trigger audit_row_change after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end $$;

-- realtime: the dashboard refreshes when sensors (last value) or alerts change
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.sensors, public.alerts, public.notifications;
  end if;
end $$;

-- ---------- function privileges ----------
revoke execute on all functions in schema public from anon, public;
do $$
declare f text;
begin
  foreach f in array array[
    'ingest_readings(text, jsonb, timestamptz)', 'evaluate_alerts(timestamptz)', 'rollup_readings(timestamptz)', 'ensure_reading_partitions(integer, integer)',
    'maintenance_reminders(timestamptz)', 'dispatch_notifications()', 'open_alert(public.alert_kind, public.alert_severity, uuid, uuid, timestamptz, numeric, numeric, numeric, timestamptz, text)',
    'close_alert(uuid, timestamptz, timestamptz)', 'copy_alert_evidence(uuid, timestamptz)', 'snapshot_alert_stock(uuid, timestamptz)', 'notify_alert(uuid, integer, text)',
    'queue_message(uuid, text, text, text, text, text, uuid, uuid)', 'alert_recipients(uuid, integer)', 'set_internal_secret(text, text)', 'manual_sensor_for_zone(uuid)',
    'sensors_sync()', 'zone_children_sync()', 'equipment_children_sync()', 'cc(text, numeric)', 'effective_rule(uuid)', 'in_defrost(uuid, timestamptz)',
    'temp_dev(numeric, numeric, numeric, numeric, uuid, timestamptz)', 'affected_stock(uuid, timestamptz, timestamptz)'
  ] loop
    execute format('revoke execute on function public.%s from authenticated', f);
  end loop;
end $$;

-- ---------- schedule (pg_cron runs in UTC; India time = UTC + 5:30) ----------
do $$ begin perform cron.unschedule('wms-evaluate-alerts'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('wms-readings-rollup'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('wms-maintenance-reminders'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('wms-notify-dispatch'); exception when others then null; end $$;
select cron.schedule('wms-evaluate-alerts', '* * * * *', $cron$select public.evaluate_alerts()$cron$);
select cron.schedule('wms-notify-dispatch', '* * * * *', $cron$select public.dispatch_notifications()$cron$);
select cron.schedule('wms-readings-rollup', '30 20 * * *', $cron$select public.rollup_readings()$cron$);           -- 02:00 India time
select cron.schedule('wms-maintenance-reminders', '30 2 * * *', $cron$select public.maintenance_reminders()$cron$);   -- 08:00 India time

-- >>> 20261119000001_phase5_enums.sql
-- Phase 5 enums. Separate migration: a value added to an existing enum cannot be used in the same transaction.
alter type public.applicant_status add value if not exists 'SHORTLISTED' before 'INTERVIEW';

create type public.job_role          as enum ('MANAGER', 'PICKER', 'LOADER', 'SECURITY', 'ACCOUNTANT');
create type public.employee_status   as enum ('ACTIVE', 'ON_LEAVE', 'EXITED');
create type public.correction_status as enum ('NONE', 'PENDING', 'APPROVED', 'REJECTED');
create type public.ticket_status     as enum ('OPEN', 'IN_PROGRESS', 'WAITING_CLIENT', 'RESOLVED', 'CLOSED');
create type public.request_status    as enum ('PENDING', 'APPROVED', 'REJECTED');

-- >>> 20261119000002_phase5_hr.sql
-- =====================================================================
-- Phase 5 / 1: hiring, employees, shifts, attendance, manager assignment, crew log.
-- Sensitive HR data (salary, ID proof, bank details) lives in admin-only tables and never in lists or logs.
-- =====================================================================

-- ---------- redact sensitive keys in the audit log (value replaced, change still recorded) ----------
create or replace function public.audit_row_change()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_old jsonb; v_new jsonb; v_id uuid; v_wh uuid; k text;
  sensitive text[] := array['bank_account_no', 'bank_ifsc', 'bank_account_holder', 'bank_name', 'id_proof_path', 'key_hash', 'password'];
begin
  if tg_op in ('UPDATE', 'DELETE') then v_old := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_new := to_jsonb(new); end if;
  if tg_op = 'UPDATE' and (v_old - 'updated_at') = (v_new - 'updated_at') then return null; end if;
  v_id := coalesce(v_new ->> 'id', v_old ->> 'id')::uuid;
  if tg_table_name = 'warehouses' then v_wh := v_id;
  else v_wh := nullif(coalesce(v_new ->> 'warehouse_id', v_old ->> 'warehouse_id'), '')::uuid; end if;
  foreach k in array sensitive loop
    if v_old ? k and v_old ->> k is not null then v_old := jsonb_set(v_old, array[k], '"***"'); end if;
    if v_new ? k and v_new ->> k is not null then v_new := jsonb_set(v_new, array[k], '"***"'); end if;
  end loop;
  insert into public.audit_logs (table_name, record_id, warehouse_id, action, old_data, new_data, changed_by)
  values (tg_table_name, v_id, v_wh, tg_op::public.audit_action, v_old, v_new, auth.uid());
  return null;
end;
$$;

-- ---------- vacancies / applicants ----------
alter table public.vacancies drop constraint if exists vacancies_role_to_hire_check;
alter table public.vacancies add constraint vacancies_role_to_hire_check check (role_to_hire in ('WAREHOUSE_MANAGER', 'STAFF', 'ACCOUNTANT'));
alter table public.vacancies add column job_role public.job_role not null default 'LOADER';

create table public.vacancy_salaries (            -- admin-only
  vacancy_id  uuid primary key references public.vacancies(id) on delete cascade,
  min_paise   bigint not null check (min_paise >= 0),
  max_paise   bigint not null check (max_paise >= min_paise),
  updated_at  timestamptz not null default now()
);

alter table public.applicants
  add column source text,
  add column resume_path text,
  add column offer_letter_path text,
  add column offer_issued_at timestamptz,
  add column expected_joining date;

create or replace function public.applicant_status_guard() returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.status = 'JOINED' and new.user_id is null then
    raise exception 'An applicant can only be marked JOINED when their login is created' using errcode = 'WMS50';
  end if;
  return new;
end $$;
create trigger applicant_status_guard before insert or update on public.applicants for each row execute function public.applicant_status_guard();

create table public.interview_rounds (
  id            uuid primary key default gen_random_uuid(),
  applicant_id  uuid not null references public.applicants(id),
  warehouse_id  uuid references public.warehouses(id),
  round_no      integer not null check (round_no > 0),
  scheduled_at  timestamptz not null,
  interviewer   text not null check (length(trim(interviewer)) > 0),
  notes         text,
  score         integer check (score between 0 and 10),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (applicant_id, round_no)
);
create index interview_rounds_applicant_idx on public.interview_rounds (applicant_id);
create or replace function public.round_sync_warehouse() returns trigger language plpgsql set search_path = ''
as $$ begin select a.warehouse_id into new.warehouse_id from public.applicants a where a.id = new.applicant_id; return new; end $$;
create trigger round_sync_warehouse before insert or update on public.interview_rounds for each row execute function public.round_sync_warehouse();

-- ---------- employees ----------
create sequence public.employee_code_seq;
create table public.employees (
  id                      uuid primary key default gen_random_uuid(),
  code                    text not null unique default ('E' || lpad(nextval('public.employee_code_seq')::text, 4, '0')),
  user_id                 uuid not null unique references public.profiles(id) on delete cascade,
  warehouse_id            uuid references public.warehouses(id),
  applicant_id            uuid references public.applicants(id),
  job_role                public.job_role not null default 'LOADER',
  joining_date            date not null default current_date,
  emergency_contact_name  text,
  emergency_contact_phone text,
  status                  public.employee_status not null default 'ACTIVE',
  exit_date               date,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  deleted_at              timestamptz,
  check (exit_date is null or exit_date >= joining_date)
);
create index employees_warehouse_idx on public.employees (warehouse_id);

create table public.employee_private (             -- admin-only; never listed, audit-logged with values masked
  employee_id         uuid primary key references public.employees(id) on delete cascade,
  warehouse_id        uuid,
  id_proof_type       text,
  id_proof_path       text,
  bank_account_holder text,
  bank_name           text,
  bank_account_no     text,
  bank_ifsc           text check (bank_ifsc is null or bank_ifsc ~ '^[A-Z]{4}0[A-Z0-9]{6}$'),
  updated_at          timestamptz not null default now()
);
create unique index employee_private_id_uq on public.employee_private (employee_id);

-- every staff / manager / accountant profile gets an employee record
create or replace function public.profile_employee_sync() returns trigger language plpgsql security definer set search_path = ''
as $$
declare r public.job_role;
begin
  if new.role in ('STAFF', 'WAREHOUSE_MANAGER', 'ACCOUNTANT') then
    r := case new.role when 'WAREHOUSE_MANAGER' then 'MANAGER' when 'ACCOUNTANT' then 'ACCOUNTANT' else 'LOADER' end;
    insert into public.employees (user_id, warehouse_id, job_role) values (new.id, new.warehouse_id, r)
    on conflict (user_id) do update set warehouse_id = coalesce(excluded.warehouse_id, public.employees.warehouse_id);
  end if;
  return null;
end $$;
create trigger profile_employee_sync after insert or update of role, warehouse_id on public.profiles for each row execute function public.profile_employee_sync();

-- a JOINED applicant fills the employee record (login and employee in one step, via create-user)
create or replace function public.applicant_joined() returns trigger language plpgsql security definer set search_path = ''
as $$
declare v public.vacancies;
begin
  if new.status = 'JOINED' and new.user_id is not null and (tg_op = 'INSERT' or old.status is distinct from 'JOINED') then
    select * into v from public.vacancies where id = new.vacancy_id;
    insert into public.employees (user_id, warehouse_id, applicant_id, job_role, joining_date)
    values (new.user_id, new.warehouse_id, new.id, coalesce(v.job_role, 'LOADER'), coalesce(new.expected_joining, current_date))
    on conflict (user_id) do update set applicant_id = excluded.applicant_id, job_role = excluded.job_role,
      joining_date = excluded.joining_date, warehouse_id = coalesce(excluded.warehouse_id, public.employees.warehouse_id);
  end if;
  return null;
end $$;
create trigger applicant_joined after insert or update on public.applicants for each row execute function public.applicant_joined();

-- exit: deactivates the login, keeps every record
create or replace function public.exit_employee(p_employee_id uuid, p_exit_date date default current_date) returns void
language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  select * into e from public.employees where id = p_employee_id and deleted_at is null;
  if e.id is null then raise exception 'Employee not found' using errcode = 'P0002'; end if;
  if not (public.is_admin() or public.manages_warehouse(e.warehouse_id)) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if e.user_id = auth.uid() then raise exception 'You cannot exit yourself' using errcode = 'WMS51'; end if;
  update public.employees set status = 'EXITED', exit_date = greatest(p_exit_date, joining_date) where id = e.id;
  update public.profiles set is_active = false where id = e.user_id;
end $$;

-- ---------- shifts, roster, attendance ----------
create table public.shifts (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  name text not null check (length(trim(name)) > 0),
  starts_at time not null, ends_at time not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (warehouse_id, name)
);
create table public.shift_roster (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  shift_id uuid not null references public.shifts(id),
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  created_at timestamptz not null default now(),
  unique (user_id, work_date, shift_id)
);
create index shift_roster_wh_date_idx on public.shift_roster (warehouse_id, work_date);

create table public.attendance (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  check_in_at timestamptz, check_out_at timestamptz,
  check_in_lat numeric(9,6), check_in_lon numeric(9,6), check_in_distance_m integer, gps_ok boolean,
  check_out_lat numeric(9,6), check_out_lon numeric(9,6),
  correction_status public.correction_status not null default 'NONE',
  correction_in timestamptz, correction_out timestamptz, correction_reason text,
  decided_by uuid, decided_at timestamptz, decision_note text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (user_id, work_date),
  check (check_out_at is null or check_in_at is null or check_out_at >= check_in_at)
);
create index attendance_wh_date_idx on public.attendance (warehouse_id, work_date);
create index attendance_pending_idx on public.attendance (warehouse_id) where correction_status = 'PENDING';

-- ---------- crew log (which workers handled a lorry; reports only, never billing) ----------
create table public.crew_log (
  id uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  document_type text not null check (document_type in ('INWARD_RECEIPT', 'DELIVERY_CHALLAN')),
  document_id uuid not null,
  user_id uuid not null references public.profiles(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (document_type, document_id, user_id)
);
create index crew_log_doc_idx on public.crew_log (document_type, document_id);
create index crew_log_user_idx on public.crew_log (user_id);

-- ---------- settings ----------
insert into public.app_settings (key, value, description) values
  ('hr', '{"gps_required": false, "gps_radius_m": 300, "late_entry_hours": 24, "timezone": "Asia/Kolkata"}', 'Attendance: GPS rule, radius in metres, how late an offline check-in may be synced')
on conflict (key) do nothing;

create or replace function public.hr_setting(p_key text) returns text language sql stable security definer set search_path = ''
as $$ select value ->> p_key from public.app_settings where key = 'hr' $$;

-- ---------- attendance functions ----------
create or replace function public.haversine_m(a_lat numeric, a_lon numeric, b_lat numeric, b_lon numeric) returns integer
language sql immutable set search_path = '' as $$
  select round(2 * 6371000 * asin(sqrt(
    power(sin(radians(b_lat - a_lat) / 2), 2) + cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lon - a_lon) / 2), 2))))::integer $$;

create or replace function public.attendance_punch(p_kind text, p_lat numeric, p_lon numeric, p_at timestamptz, p_warehouse_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me public.profiles; wh uuid; w public.warehouses; v_at timestamptz := coalesce(p_at, now());
  v_day date; dist integer; ok boolean; need_gps boolean; radius integer; a public.attendance;
begin
  select * into me from public.profiles where id = auth.uid() and is_active and deleted_at is null;
  if me.id is null or me.role not in ('STAFF', 'WAREHOUSE_MANAGER') then raise exception 'Only warehouse staff and managers record attendance' using errcode = 'WMS03'; end if;
  wh := coalesce(p_warehouse_id, me.warehouse_id);
  if wh is null or not public.can_read_warehouse(wh) then raise exception 'Choose one of your warehouses' using errcode = 'WMS03'; end if;
  if v_at > now() + interval '5 minutes' then raise exception 'Time is in the future' using errcode = 'WMS52'; end if;
  if v_at < now() - make_interval(hours => coalesce(public.hr_setting('late_entry_hours'), '24')::int) then
    raise exception 'Too old to record; ask your manager for a correction' using errcode = 'WMS52'; end if;
  v_day := (v_at at time zone 'Asia/Kolkata')::date;
  select * into w from public.warehouses where id = wh;
  need_gps := coalesce(public.hr_setting('gps_required'), 'false')::boolean;
  radius := coalesce(public.hr_setting('gps_radius_m'), '300')::int;
  if p_lat is not null and p_lon is not null and w.latitude is not null and w.longitude is not null then
    dist := public.haversine_m(p_lat, p_lon, w.latitude, w.longitude);
    ok := dist <= radius;
  end if;
  if need_gps and ok is not true then
    raise exception 'You must be at the warehouse to do this (GPS check)' using errcode = 'WMS53';
  end if;
  select * into a from public.attendance where user_id = me.id and work_date = v_day;
  if p_kind = 'IN' then
    if a.id is not null and a.check_in_at is not null then return jsonb_build_object('status', 'ALREADY', 'attendance_id', a.id, 'check_in_at', a.check_in_at); end if;
    insert into public.attendance (warehouse_id, user_id, work_date, check_in_at, check_in_lat, check_in_lon, check_in_distance_m, gps_ok)
    values (wh, me.id, v_day, v_at, p_lat, p_lon, dist, ok)
    on conflict (user_id, work_date) do update set check_in_at = excluded.check_in_at, check_in_lat = excluded.check_in_lat,
      check_in_lon = excluded.check_in_lon, check_in_distance_m = excluded.check_in_distance_m, gps_ok = excluded.gps_ok
    returning * into a;
    return jsonb_build_object('status', 'OK', 'attendance_id', a.id, 'gps_ok', ok, 'distance_m', dist);
  else
    if a.id is null or a.check_in_at is null then raise exception 'Check in first' using errcode = 'WMS54'; end if;
    if a.check_out_at is not null then return jsonb_build_object('status', 'ALREADY', 'attendance_id', a.id, 'check_out_at', a.check_out_at); end if;
    if v_at < a.check_in_at then raise exception 'Check-out is before check-in' using errcode = 'WMS52'; end if;
    update public.attendance set check_out_at = v_at, check_out_lat = p_lat, check_out_lon = p_lon where id = a.id;
    return jsonb_build_object('status', 'OK', 'attendance_id', a.id, 'gps_ok', ok, 'distance_m', dist);
  end if;
end $$;
create or replace function public.check_in(p_lat numeric default null, p_lon numeric default null, p_at timestamptz default null, p_warehouse_id uuid default null)
returns jsonb language sql security invoker set search_path = '' as $$ select public.attendance_punch('IN', p_lat, p_lon, p_at, p_warehouse_id) $$;
create or replace function public.check_out(p_lat numeric default null, p_lon numeric default null, p_at timestamptz default null, p_warehouse_id uuid default null)
returns jsonb language sql security invoker set search_path = '' as $$ select public.attendance_punch('OUT', p_lat, p_lon, p_at, p_warehouse_id) $$;

create or replace function public.request_attendance_correction(p_work_date date, p_in timestamptz, p_out timestamptz, p_reason text, p_warehouse_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare me public.profiles; wh uuid; a public.attendance;
begin
  select * into me from public.profiles where id = auth.uid() and is_active;
  if me.id is null or me.role not in ('STAFF', 'WAREHOUSE_MANAGER') then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'A reason is required' using errcode = 'WMS55'; end if;
  if p_work_date > (now() at time zone 'Asia/Kolkata')::date then raise exception 'Date is in the future' using errcode = 'WMS52'; end if;
  if p_in is null or (p_out is not null and p_out < p_in) then raise exception 'Check the times' using errcode = 'WMS52'; end if;
  wh := coalesce(p_warehouse_id, me.warehouse_id);
  if wh is null or not public.can_read_warehouse(wh) then raise exception 'Choose one of your warehouses' using errcode = 'WMS03'; end if;
  insert into public.attendance (warehouse_id, user_id, work_date, correction_status, correction_in, correction_out, correction_reason)
  values (wh, me.id, p_work_date, 'PENDING', p_in, p_out, trim(p_reason))
  on conflict (user_id, work_date) do update set correction_status = 'PENDING', correction_in = excluded.correction_in,
    correction_out = excluded.correction_out, correction_reason = excluded.correction_reason, decided_by = null, decided_at = null, decision_note = null
  returning * into a;
  return a.id;
end $$;

create or replace function public.decide_attendance_correction(p_attendance_id uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.attendance;
begin
  select * into a from public.attendance where id = p_attendance_id for update;
  if a.id is null or a.correction_status <> 'PENDING' then raise exception 'No pending correction' using errcode = 'WMS55'; end if;
  if not public.can_write_warehouse(a.warehouse_id) then raise exception 'Only a manager or administrator can decide' using errcode = 'WMS03'; end if;
  if a.user_id = auth.uid() then raise exception 'You cannot approve your own correction' using errcode = 'WMS51'; end if;
  if p_approve then
    update public.attendance set check_in_at = a.correction_in, check_out_at = a.correction_out, correction_status = 'APPROVED',
      decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = a.id;
  else
    update public.attendance set correction_status = 'REJECTED', decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = a.id;
  end if;
end $$;

create or replace function public.attendance_report(p_warehouse_id uuid, p_from date, p_to date)
returns table (employee_code text, full_name text, job_role public.job_role, work_date date, check_in_at timestamptz, check_out_at timestamptz,
               hours numeric, gps_ok boolean, correction_status public.correction_status)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.can_write_warehouse(p_warehouse_id) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  return query
  select e.code, p.full_name, e.job_role, a.work_date, a.check_in_at, a.check_out_at,
         case when a.check_in_at is not null and a.check_out_at is not null then round(extract(epoch from a.check_out_at - a.check_in_at) / 3600.0, 2) end,
         a.gps_ok, a.correction_status
  from public.attendance a join public.profiles p on p.id = a.user_id left join public.employees e on e.user_id = a.user_id
  where a.warehouse_id = p_warehouse_id and a.work_date between p_from and p_to
  order by a.work_date, p.full_name;
end $$;

-- ---------- manager assignment ----------
create or replace function public.assign_manager(p_user_id uuid, p_warehouse_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Only an administrator can assign managers' using errcode = 'WMS03'; end if;
  if not exists (select 1 from public.profiles where id = p_user_id and role = 'WAREHOUSE_MANAGER' and is_active and deleted_at is null) then
    raise exception 'That user is not an active warehouse manager' using errcode = 'WMS56'; end if;
  insert into public.warehouse_managers (warehouse_id, user_id) values (p_warehouse_id, p_user_id)
  on conflict (warehouse_id, user_id) where deleted_at is null do nothing;
end $$;

-- returns the warning instead of failing silently: removal of the last manager needs p_confirm = true
create or replace function public.remove_manager(p_user_id uuid, p_warehouse_id uuid, p_confirm boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare remaining integer;
begin
  if not public.is_admin() then raise exception 'Only an administrator can remove managers' using errcode = 'WMS03'; end if;
  select count(*) into remaining from public.warehouse_managers wm join public.profiles p on p.id = wm.user_id
   where wm.warehouse_id = p_warehouse_id and wm.deleted_at is null and wm.user_id <> p_user_id and p.is_active and p.deleted_at is null;
  if remaining = 0 and not p_confirm then
    return jsonb_build_object('removed', false, 'warning', 'NO_MANAGER_LEFT');
  end if;
  update public.warehouse_managers set deleted_at = now() where warehouse_id = p_warehouse_id and user_id = p_user_id and deleted_at is null;
  return jsonb_build_object('removed', true, 'warning', case when remaining = 0 then 'NO_MANAGER_LEFT' end);
end $$;

create or replace view public.warehouse_manager_counts with (security_invoker = true) as
select w.id as warehouse_id, w.code, w.name,
  (select count(*) from public.warehouse_managers wm join public.profiles p on p.id = wm.user_id
    where wm.warehouse_id = w.id and wm.deleted_at is null and p.is_active and p.deleted_at is null)::int as managers
from public.warehouses w where w.deleted_at is null and w.is_active;

-- ---------- crew log ----------
create or replace function public.set_crew(p_document_type text, p_document_id uuid, p_user_ids uuid[]) returns integer
language plpgsql security definer set search_path = '' as $$
declare wh uuid; u uuid; n integer := 0;
begin
  if p_document_type = 'INWARD_RECEIPT' then select warehouse_id into wh from public.inward_receipts where id = p_document_id;
  elsif p_document_type = 'DELIVERY_CHALLAN' then select warehouse_id into wh from public.delivery_challans where id = p_document_id;
  else raise exception 'Unknown document type' using errcode = 'WMS57'; end if;
  if wh is null then raise exception 'Document not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(wh) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  delete from public.crew_log where document_type = p_document_type and document_id = p_document_id;
  foreach u in array coalesce(p_user_ids, '{}') loop
    if not exists (select 1 from public.profiles p where p.id = u and p.is_active and
         (p.warehouse_id = wh or exists (select 1 from public.warehouse_managers m where m.user_id = u and m.warehouse_id = wh and m.deleted_at is null))) then
      raise exception 'Worker does not belong to this warehouse' using errcode = 'WMS57'; end if;
    insert into public.crew_log (warehouse_id, document_type, document_id, user_id) values (wh, p_document_type, p_document_id, u);
    n := n + 1;
  end loop;
  return n;
end $$;

-- who was on duty (checked in, not checked out) around a time at a warehouse
create or replace function public.on_duty_at(p_warehouse_id uuid, p_at timestamptz default now())
returns table (user_id uuid, full_name text, job_role public.job_role, check_in_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select a.user_id, p.full_name, e.job_role, a.check_in_at
  from public.attendance a join public.profiles p on p.id = a.user_id left join public.employees e on e.user_id = a.user_id
  where a.warehouse_id = p_warehouse_id and public.can_read_warehouse(p_warehouse_id)
    and a.check_in_at <= p_at and (a.check_out_at is null or a.check_out_at >= p_at) and a.check_in_at > p_at - interval '24 hours'
  order by p.full_name $$;

-- ---------- RLS ----------
alter table public.vacancy_salaries enable row level security;
alter table public.interview_rounds enable row level security;
alter table public.employees        enable row level security;
alter table public.employee_private enable row level security;
alter table public.shifts           enable row level security;
alter table public.shift_roster     enable row level security;
alter table public.attendance       enable row level security;
alter table public.crew_log         enable row level security;

create policy vacancy_salaries_all on public.vacancy_salaries for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy rounds_select on public.interview_rounds for select to authenticated using (public.can_write_warehouse(warehouse_id));
create policy rounds_insert on public.interview_rounds for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy rounds_update on public.interview_rounds for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy employees_select on public.employees for select to authenticated
  using (public.is_admin() or user_id = auth.uid() or (warehouse_id is not null and public.manages_warehouse(warehouse_id)));
create policy employees_update on public.employees for update to authenticated
  using (public.is_admin() or (warehouse_id is not null and public.manages_warehouse(warehouse_id)))
  with check (public.is_admin() or (warehouse_id is not null and public.manages_warehouse(warehouse_id)));
create policy employee_private_all on public.employee_private for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy shifts_select on public.shifts for select to authenticated using (public.can_read_warehouse(warehouse_id));
create policy shifts_insert on public.shifts for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy shifts_update on public.shifts for update to authenticated using (public.can_write_warehouse(warehouse_id)) with check (public.can_write_warehouse(warehouse_id));
create policy roster_select on public.shift_roster for select to authenticated using (user_id = auth.uid() or public.can_write_warehouse(warehouse_id));
create policy roster_insert on public.shift_roster for insert to authenticated with check (public.can_write_warehouse(warehouse_id));
create policy roster_delete on public.shift_roster for delete to authenticated using (public.can_write_warehouse(warehouse_id));
create policy attendance_select on public.attendance for select to authenticated using (user_id = auth.uid() or public.can_write_warehouse(warehouse_id));
create policy crew_select on public.crew_log for select to authenticated using (public.can_read_warehouse(warehouse_id));

revoke all on public.vacancy_salaries, public.interview_rounds, public.employees, public.employee_private, public.shifts, public.shift_roster,
  public.attendance, public.crew_log from anon;
revoke insert, delete on public.employees from authenticated;                   -- created by triggers only
revoke update (user_id, code, applicant_id, joining_date) on public.employees from authenticated;
revoke insert, update, delete on public.attendance, public.crew_log from authenticated;   -- via functions
grant update (job_role, emergency_contact_name, emergency_contact_phone, status, exit_date, joining_date) on public.employees to authenticated;
revoke delete on public.interview_rounds, public.shifts from authenticated;
revoke execute on all functions in schema public from anon, public;
revoke execute on function public.attendance_punch(text, numeric, numeric, timestamptz, uuid), public.hr_setting(text),
  public.profile_employee_sync(), public.applicant_joined(), public.applicant_status_guard(), public.round_sync_warehouse(), public.haversine_m(numeric, numeric, numeric, numeric) from authenticated;

do $$ declare t text; begin
  foreach t in array array['vacancy_salaries', 'interview_rounds', 'employees', 'employee_private', 'shifts', 'attendance', 'crew_log'] loop
    execute format('create trigger audit_row_change after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end $$;

-- ---------- private HR bucket ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('hr', 'hr', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']) on conflict (id) do nothing;
-- resume/<warehouse|hq>/<applicant>/file, offer/<warehouse|hq>/<applicant>/file : admin, or manager of that warehouse
-- idproof/<employee>/file : administrator only
create or replace function public.hr_object_allowed(p_name text) returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_admin() or (
    (storage.foldername(p_name))[1] in ('resume', 'offer') and (storage.foldername(p_name))[2] ~ '^[0-9a-f-]{36}$'
    and public.manages_warehouse(((storage.foldername(p_name))[2])::uuid)) $$;
create policy wms_hr_select on storage.objects for select to authenticated using (bucket_id = 'hr' and public.hr_object_allowed(name));
create policy wms_hr_insert on storage.objects for insert to authenticated with check (bucket_id = 'hr' and public.hr_object_allowed(name));
create policy wms_hr_update on storage.objects for update to authenticated using (bucket_id = 'hr' and public.hr_object_allowed(name));
create policy wms_hr_delete on storage.objects for delete to authenticated using (bucket_id = 'hr' and public.is_admin());

-- >>> 20261119000003_phase5_portal.sql
-- =====================================================================
-- Phase 5 / 2: client portal (tickets, change requests, alert contacts, notices), opening balances, dashboards.
-- =====================================================================

-- ---------- client alert contacts ----------
create table public.client_contacts (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id),
  name text not null check (length(trim(name)) > 0),
  email text check (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text,
  notify_alerts boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz,
  check (email is not null or phone is not null)
);
create index client_contacts_client_idx on public.client_contacts (client_id) where deleted_at is null;

-- ---------- support tickets ----------
create sequence public.ticket_no_seq;
create table public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  ticket_no text not null unique default ('T' || lpad(nextval('public.ticket_no_seq')::text, 5, '0')),
  client_id uuid not null references public.clients(id),
  warehouse_id uuid references public.warehouses(id),
  subject text not null check (length(trim(subject)) between 3 and 200),
  status public.ticket_status not null default 'OPEN',
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index support_tickets_client_idx on public.support_tickets (client_id, created_at desc);
create index support_tickets_wh_idx on public.support_tickets (warehouse_id, status);
create table public.ticket_events (                       -- messages and the status trail
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id),
  kind text not null check (kind in ('MESSAGE', 'STATUS')),
  author_id uuid default auth.uid(),
  from_staff boolean not null default false,
  body text, status public.ticket_status, attachments text[] not null default '{}',
  created_at timestamptz not null default now()
);
create index ticket_events_ticket_idx on public.ticket_events (ticket_id, created_at);

-- ---------- profile / GSTIN change requests ----------
create table public.client_change_requests (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id),
  changes jsonb not null,
  status public.request_status not null default 'PENDING',
  requested_by uuid default auth.uid(),
  decided_by uuid, decided_at timestamptz, decision_note text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index client_change_requests_client_idx on public.client_change_requests (client_id, status);

-- ---------- opening balances (data import; shown in the ledger and ageing, no billing rule changes) ----------
create table public.opening_balances (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null unique references public.clients(id),
  as_of date not null,
  amount_paise bigint not null,                -- positive: the client owes us; negative: advance held
  notes text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

alter table public.notifications add column link text;

-- ---------- ticket functions ----------
create or replace function public.open_ticket(p_subject text, p_body text, p_warehouse_id uuid default null, p_attachments text[] default '{}', p_client_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare cid uuid; t uuid;
begin
  if public.is_client() then cid := public.current_client_id();
  elsif public.is_admin() or public.current_app_role() = 'WAREHOUSE_MANAGER' then cid := p_client_id;
  end if;
  if cid is null then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if p_body is null or length(trim(p_body)) < 2 then raise exception 'Describe the problem' using errcode = 'WMS08'; end if;
  insert into public.support_tickets (client_id, warehouse_id, subject) values (cid, p_warehouse_id, trim(p_subject)) returning id into t;
  insert into public.ticket_events (ticket_id, kind, from_staff, body, attachments) values (t, 'MESSAGE', not public.is_client(), trim(p_body), coalesce(p_attachments, '{}'));
  insert into public.ticket_events (ticket_id, kind, from_staff, status) values (t, 'STATUS', not public.is_client(), 'OPEN');
  return t;
end $$;

create or replace function public.reply_ticket(p_ticket_id uuid, p_body text, p_attachments text[] default '{}') returns void
language plpgsql security definer set search_path = '' as $$
declare t public.support_tickets; staff boolean;
begin
  select * into t from public.support_tickets where id = p_ticket_id;
  if t.id is null then raise exception 'Ticket not found' using errcode = 'P0002'; end if;
  staff := not public.is_client();
  if public.is_client() then if t.client_id is distinct from public.current_client_id() then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  elsif not (public.is_admin() or (t.warehouse_id is not null and public.manages_warehouse(t.warehouse_id))) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if t.status = 'CLOSED' then raise exception 'Ticket is closed' using errcode = 'WMS58'; end if;
  if p_body is null or length(trim(p_body)) < 1 then raise exception 'Write a message' using errcode = 'WMS08'; end if;
  insert into public.ticket_events (ticket_id, kind, from_staff, body, attachments) values (t.id, 'MESSAGE', staff, trim(p_body), coalesce(p_attachments, '{}'));
  if staff and t.status = 'OPEN' then
    update public.support_tickets set status = 'IN_PROGRESS', updated_at = now() where id = t.id;
    insert into public.ticket_events (ticket_id, kind, from_staff, status) values (t.id, 'STATUS', true, 'IN_PROGRESS');
  elsif not staff and t.status in ('WAITING_CLIENT', 'RESOLVED') then
    update public.support_tickets set status = 'OPEN', updated_at = now() where id = t.id;
    insert into public.ticket_events (ticket_id, kind, from_staff, status) values (t.id, 'STATUS', false, 'OPEN');
  else update public.support_tickets set updated_at = now() where id = t.id; end if;
  if staff then
    perform public.notify_client(t.client_id, 'TICKET', format('Reply on ticket %s', t.ticket_no), left(trim(p_body), 300), '/support', false);
  end if;
end $$;

create or replace function public.set_ticket_status(p_ticket_id uuid, p_status public.ticket_status, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.support_tickets;
begin
  select * into t from public.support_tickets where id = p_ticket_id;
  if t.id is null then raise exception 'Ticket not found' using errcode = 'P0002'; end if;
  if public.is_client() then
    if t.client_id is distinct from public.current_client_id() or p_status not in ('CLOSED') then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  elsif not (public.is_admin() or (t.warehouse_id is not null and public.manages_warehouse(t.warehouse_id))) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  update public.support_tickets set status = p_status, updated_at = now() where id = t.id;
  insert into public.ticket_events (ticket_id, kind, from_staff, status, body) values (t.id, 'STATUS', not public.is_client(), p_status, p_note);
  if not public.is_client() then
    perform public.notify_client(t.client_id, 'TICKET', format('Ticket %s is now %s', t.ticket_no, replace(lower(p_status::text), '_', ' ')), p_note, '/support', false);
  end if;
end $$;

-- ---------- change requests ----------
create or replace function public.request_client_change(p_changes jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid := public.current_client_id(); k text; r uuid;
begin
  if not public.is_client() or cid is null then raise exception 'Only a client login can request changes' using errcode = 'WMS03'; end if;
  if p_changes is null or jsonb_typeof(p_changes) <> 'object' or p_changes = '{}' then raise exception 'Nothing to change' using errcode = 'WMS08'; end if;
  for k in select jsonb_object_keys(p_changes) loop
    if k not in ('gstin', 'pan', 'company_name', 'address_line1', 'address_line2', 'city', 'district', 'state', 'state_code', 'pincode', 'contact_name', 'phone', 'email') then
      raise exception 'Field % cannot be changed here', k using errcode = 'WMS08'; end if;
  end loop;
  if p_changes ? 'gstin' and p_changes ->> 'gstin' <> '' and not public.is_valid_gstin(p_changes ->> 'gstin') then raise exception 'GSTIN is not valid' using errcode = 'WMS08'; end if;
  update public.client_change_requests set status = 'REJECTED', decision_note = 'Replaced by a newer request', decided_at = now() where client_id = cid and status = 'PENDING';
  insert into public.client_change_requests (client_id, changes) values (cid, p_changes) returning id into r;
  return r;
end $$;

create or replace function public.decide_client_change(p_request_id uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.client_change_requests; c jsonb;
begin
  if not public.is_admin() then raise exception 'Only an administrator approves profile changes' using errcode = 'WMS03'; end if;
  select * into r from public.client_change_requests where id = p_request_id for update;
  if r.id is null or r.status <> 'PENDING' then raise exception 'No pending request' using errcode = 'WMS55'; end if;
  if p_approve then
    c := r.changes;
    update public.clients set
      gstin = case when c ? 'gstin' then nullif(c ->> 'gstin', '') else gstin end,
      pan = case when c ? 'pan' then nullif(c ->> 'pan', '') else pan end,
      company_name = coalesce(nullif(c ->> 'company_name', ''), company_name),
      address_line1 = case when c ? 'address_line1' then c ->> 'address_line1' else address_line1 end,
      address_line2 = case when c ? 'address_line2' then c ->> 'address_line2' else address_line2 end,
      city = case when c ? 'city' then c ->> 'city' else city end,
      district = case when c ? 'district' then c ->> 'district' else district end,
      state = case when c ? 'state' then c ->> 'state' else state end,
      state_code = case when c ? 'state_code' then nullif(c ->> 'state_code', '') else state_code end,
      pincode = case when c ? 'pincode' then nullif(c ->> 'pincode', '') else pincode end,
      contact_name = case when c ? 'contact_name' then c ->> 'contact_name' else contact_name end,
      phone = case when c ? 'phone' then c ->> 'phone' else phone end,
      email = case when c ? 'email' then c ->> 'email' else email end
    where id = r.client_id;
  end if;
  update public.client_change_requests set status = case when p_approve then 'APPROVED' else 'REJECTED' end::public.request_status,
    decided_by = auth.uid(), decided_at = now(), decision_note = p_note, updated_at = now() where id = r.id;
  perform public.notify_client(r.client_id, 'PROFILE', case when p_approve then 'Profile change approved' else 'Profile change not approved' end, p_note, '/profile', false);
end $$;

-- ---------- notices to clients (in-app + email, switchable per kind in settings) ----------
insert into public.app_settings (key, value, description) values
  ('client_notices', '{"STOCK_RECEIVED": true, "DISPATCHED": true, "INVOICE": true, "PAYMENT": true, "OVERDUE": true, "TICKET": true, "PROFILE": true}', 'Which events send the client an in-app notice and an email')
on conflict (key) do nothing;

create or replace function public.notify_client(p_client_id uuid, p_kind text, p_title text, p_body text, p_link text default null, p_email boolean default true) returns void
language plpgsql security definer set search_path = '' as $$
declare cfg jsonb := coalesce((select value from public.app_settings where key = 'client_notices'), '{}'::jsonb); u record; c public.clients;
begin
  if coalesce((cfg ->> p_kind)::boolean, true) is not true then return; end if;
  select * into c from public.clients where id = p_client_id;
  for u in select id from public.profiles where role = 'CLIENT' and client_id = p_client_id and is_active and deleted_at is null loop
    insert into public.notifications (user_id, kind, title, body, link) values (u.id, p_kind, p_title, p_body, p_link);
  end loop;
  if p_email and c.email is not null and coalesce((select (value ->> 'email')::boolean from public.app_settings where key = 'notifications'), true) then
    insert into public.notification_outbox (channel, to_address, subject, body) values ('EMAIL', c.email, p_title, coalesce(p_body, p_title));
  end if;
end $$;

create or replace function public.client_event_notice() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- one branch per table: plpgsql plans each IF separately, so a column of another table's type is never compared
  if tg_table_name = 'inward_receipts' then
    if new.status = 'CONFIRMED' then
      perform public.notify_client(new.client_id, 'STOCK_RECEIVED', format('Stock received: %s', new.receipt_no), 'Your goods were received and stored. Open Receipts for the details.', '/receipts');
    end if;
  elsif tg_table_name = 'delivery_challans' then
    if new.status = 'CONFIRMED' then
      perform public.notify_client(new.client_id, 'DISPATCHED', format('Dispatch completed: %s', new.challan_no), 'Your goods left the warehouse. Open Challans for the details.', '/challans');
    end if;
  elsif tg_table_name = 'invoices' then
    if new.status = 'ISSUED' and (tg_op = 'INSERT' or old.status is distinct from 'ISSUED') then
      perform public.notify_client(new.client_id, 'INVOICE', format('Invoice issued: %s', new.invoice_no), format('Invoice %s for %s to %s is ready.', new.invoice_no, new.period_from, new.period_to), '/invoices');
    end if;
  elsif tg_table_name = 'payments' then
    if new.status = 'RECORDED' then
      perform public.notify_client(new.client_id, 'PAYMENT', format('Payment received: %s', new.payment_no), 'Thank you. Your payment was recorded.', '/payments');
    end if;
  elsif tg_table_name = 'reminder_queue' then
    perform public.notify_client(new.client_id, 'OVERDUE', 'Payment overdue', format('An invoice is %s days past its due date.', new.days_after_due), '/invoices', false);
  end if;
  return null;
end $$;
create trigger client_notice after insert on public.inward_receipts for each row execute function public.client_event_notice();
create trigger client_notice after insert on public.delivery_challans for each row execute function public.client_event_notice();
create trigger client_notice after insert or update on public.invoices for each row execute function public.client_event_notice();
create trigger client_notice after insert on public.payments for each row execute function public.client_event_notice();
create trigger client_notice after insert on public.reminder_queue for each row execute function public.client_event_notice();

-- temperature notices also reach the client's alert contacts (still only after manager approval)
create or replace function public.approve_client_notice(p_notice_id uuid, p_subject text default null, p_body text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare n public.client_notices; c public.clients; r record;
begin
  select * into n from public.client_notices where id = p_notice_id for update;
  if not found then raise exception 'Notice not found' using errcode = 'P0002'; end if;
  if not public.can_write_warehouse(n.warehouse_id) then raise exception 'Only an administrator or the warehouse manager can approve client notices' using errcode = '42501'; end if;
  if n.status <> 'DRAFT' then raise exception 'Notice is already %', n.status using errcode = 'WMS03'; end if;
  update public.client_notices set status = 'APPROVED', approved_by = auth.uid(), approved_at = now(),
         subject = coalesce(nullif(trim(p_subject), ''), subject), body = coalesce(nullif(trim(p_body), ''), body) where id = n.id returning * into n;
  select * into c from public.clients where id = n.client_id;
  perform public.queue_message(null, c.email, c.phone, 'CLIENT_NOTICE', n.subject, n.body, n.alert_id);
  for r in select email, phone from public.client_contacts where client_id = n.client_id and notify_alerts and deleted_at is null loop
    perform public.queue_message(null, r.email, r.phone, 'CLIENT_NOTICE', n.subject, n.body, n.alert_id);
  end loop;
  for r in select id from public.profiles where role = 'CLIENT' and client_id = n.client_id and is_active and deleted_at is null loop
    perform public.queue_message(r.id, null, null, 'CLIENT_NOTICE', n.subject, n.body, n.alert_id);
  end loop;
end $$;

-- ---------- opening balance in the ledger and ageing ----------
create or replace function public.client_ledger(p_client_id uuid, p_from date default null, p_to date default null)
returns table (entry_date date, doc_type text, doc_no text, description text, debit_paise bigint, credit_paise bigint, balance_paise bigint, doc_id uuid)
language sql stable set search_path = ''
as $$
  with e as (
    select i.invoice_date d, i.issued_at ts, 'INVOICE'::text t, i.invoice_no n, format('Invoice %s to %s', i.period_from, i.period_to) ds, i.grand_total_paise db, 0::bigint cr, i.id
      from public.invoices i where i.client_id = p_client_id and i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE')
    union all select n.note_date, n.created_at, case n.kind when 'DEBIT' then 'DEBIT_NOTE' else 'CREDIT_NOTE' end, n.note_no, n.reason,
        case when n.kind = 'DEBIT' then n.grand_total_paise else 0 end, case when n.kind = 'CREDIT' then n.grand_total_paise else 0 end, n.id
      from public.adjustment_notes n where n.client_id = p_client_id
    union all select p.paid_on, p.created_at, 'PAYMENT', p.payment_no, concat_ws(' ', p.method::text, p.reference), 0, p.amount_paise, p.id
      from public.payments p where p.client_id = p_client_id
    union all select p.reversed_at::date, p.reversed_at, 'PAYMENT_REVERSAL', p.payment_no, p.reversed_reason, p.amount_paise, 0, p.id
      from public.payments p where p.client_id = p_client_id and p.status = 'REVERSED'
    union all select b.as_of, b.created_at, 'OPENING_BALANCE', 'OPENING', coalesce(b.notes, 'Opening balance'), greatest(b.amount_paise, 0), greatest(-b.amount_paise, 0), b.id
      from public.opening_balances b where b.client_id = p_client_id
  ), o as (select e.*, sum(e.db - e.cr) over (order by e.d, e.ts, e.id) bal from e)
  select o.d, o.t, o.n, o.ds, o.db, o.cr, o.bal::bigint, o.id from o
  where (p_from is null or o.d >= p_from) and (p_to is null or o.d <= p_to) order by o.d, o.ts, o.id
$$;

-- ---------- RLS ----------
alter table public.client_contacts enable row level security;
alter table public.support_tickets enable row level security;
alter table public.ticket_events enable row level security;
alter table public.client_change_requests enable row level security;
alter table public.opening_balances enable row level security;

create policy contacts_select on public.client_contacts for select to authenticated using (public.can_see_client(client_id));
create policy contacts_insert on public.client_contacts for insert to authenticated with check (public.is_my_client(client_id) or public.is_admin());
create policy contacts_update on public.client_contacts for update to authenticated using (public.is_my_client(client_id) or public.is_admin()) with check (public.is_my_client(client_id) or public.is_admin());
create policy tickets_select on public.support_tickets for select to authenticated
  using (public.is_my_client(client_id) or public.is_admin() or (warehouse_id is not null and public.manages_warehouse(warehouse_id)));
create policy ticket_events_select on public.ticket_events for select to authenticated
  using (exists (select 1 from public.support_tickets t where t.id = ticket_id and (public.is_my_client(t.client_id) or public.is_admin() or (t.warehouse_id is not null and public.manages_warehouse(t.warehouse_id)))));
create policy change_requests_select on public.client_change_requests for select to authenticated using (public.is_my_client(client_id) or public.is_admin());
create policy opening_balances_select on public.opening_balances for select to authenticated using (public.is_admin() or public.is_accountant() or public.is_my_client(client_id));

revoke all on public.client_contacts, public.support_tickets, public.ticket_events, public.client_change_requests, public.opening_balances from anon;
revoke insert, update, delete on public.support_tickets, public.ticket_events, public.client_change_requests, public.opening_balances from authenticated;
revoke delete on public.client_contacts from authenticated;
revoke execute on all functions in schema public from anon, public;
revoke execute on function public.notify_client(uuid, text, text, text, text, boolean), public.client_event_notice() from authenticated;
do $$ declare t text; begin
  foreach t in array array['client_contacts', 'support_tickets', 'client_change_requests', 'opening_balances'] loop
    execute format('create trigger audit_row_change after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end $$;
-- audit_row_change reads warehouse_id: support_tickets has it, the others log without one.

-- ---------- ticket attachments bucket: <client_id>/<ticket>/<file> ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('tickets', 'tickets', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']) on conflict (id) do nothing;
create policy wms_tickets_insert on storage.objects for insert to authenticated with check (bucket_id = 'tickets' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and (public.is_my_client(((storage.foldername(name))[1])::uuid) or public.is_admin() or public.current_app_role() = 'WAREHOUSE_MANAGER'));
create policy wms_tickets_select on storage.objects for select to authenticated using (bucket_id = 'tickets' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and (public.is_my_client(((storage.foldername(name))[1])::uuid) or public.is_admin() or public.current_app_role() = 'WAREHOUSE_MANAGER'));

-- >>> 20261119000004_phase5_ops.sql
-- =====================================================================
-- Phase 5 / 3: dashboards, report indexes, cron health, rate limits, retention, imports, backup hooks.
-- =====================================================================

-- ---------- indexes for reports (100,000-row tables) ----------
create index if not exists stock_items_client_expiry_idx on public.stock_items (client_id, expiry_date) where deleted_at is null and quantity > 0;
create index if not exists stock_items_wh_live_idx on public.stock_items (warehouse_id, zone_id) where deleted_at is null and quantity > 0;
create index if not exists stock_movements_created_idx on public.stock_movements (warehouse_id, created_at desc);
create index if not exists labour_entries_wh_created_idx on public.labour_entries (warehouse_id, created_at);
create index if not exists inward_receipts_wh_received_idx on public.inward_receipts (warehouse_id, received_at desc) where deleted_at is null;
create index if not exists delivery_challans_wh_dispatched_idx on public.delivery_challans (warehouse_id, dispatched_at desc) where deleted_at is null;
create index if not exists invoices_client_date_idx on public.invoices (client_id, invoice_date desc);
create index if not exists invoices_status_date_idx on public.invoices (status, invoice_date);
create index if not exists payments_client_paid_idx on public.payments (client_id, paid_on desc);
create index if not exists alerts_wh_open_idx on public.alerts (warehouse_id, status) where recovered_at is null;
create index if not exists audit_logs_changed_idx on public.audit_logs (changed_at desc);
create index if not exists audit_logs_table_idx on public.audit_logs (table_name, changed_at desc);
create index if not exists gate_entries_wh_status_idx on public.gate_entries (warehouse_id, status, gate_in_at desc) where deleted_at is null;
create index if not exists slot_allocations_client_idx on public.slot_allocations (client_id) where end_date is null and not cancelled;

-- ---------- cron job log and health ----------
create table public.cron_job_state (
  job text primary key, last_started_at timestamptz, last_ok_at timestamptz, last_status text, last_error text,
  runs bigint not null default 0, failures bigint not null default 0, max_age_minutes integer not null default 1560
);
create table public.cron_job_runs (
  id bigint generated always as identity primary key, job text not null, started_at timestamptz not null default now(),
  finished_at timestamptz, status text not null default 'RUNNING' check (status in ('RUNNING', 'OK', 'FAILED')), error text, duration_ms integer
);
create index cron_job_runs_job_idx on public.cron_job_runs (job, started_at desc);

create or replace function public.cron_run(p_job text, p_sql text, p_log boolean default true, p_max_age integer default 1560) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id bigint; t0 timestamptz := clock_timestamp(); ms integer;
begin
  insert into public.cron_job_state (job, last_started_at, last_status, max_age_minutes, runs) values (p_job, now(), 'RUNNING', p_max_age, 1)
  on conflict (job) do update set last_started_at = now(), last_status = 'RUNNING', max_age_minutes = p_max_age, runs = public.cron_job_state.runs + 1;
  if p_log then insert into public.cron_job_runs (job) values (p_job) returning id into v_id; end if;
  begin
    execute p_sql;
    ms := (extract(epoch from clock_timestamp() - t0) * 1000)::integer;
    update public.cron_job_state set last_ok_at = now(), last_status = 'OK', last_error = null where job = p_job;
    if v_id is not null then update public.cron_job_runs set status = 'OK', finished_at = now(), duration_ms = ms where id = v_id; end if;
  exception when others then
    ms := (extract(epoch from clock_timestamp() - t0) * 1000)::integer;
    update public.cron_job_state set last_status = 'FAILED', last_error = left(sqlerrm, 500), failures = failures + 1 where job = p_job;
    if v_id is null then insert into public.cron_job_runs (job, status, error, finished_at, duration_ms) values (p_job, 'FAILED', left(sqlerrm, 500), now(), ms);
    else update public.cron_job_runs set status = 'FAILED', error = left(sqlerrm, 500), finished_at = now(), duration_ms = ms where id = v_id; end if;
  end;
end $$;

create or replace function public.cron_health() returns table (job text, status text, last_ok_at timestamptz, last_error text, stale boolean)
language sql stable security definer set search_path = '' as $$
  select s.job, s.last_status, s.last_ok_at, s.last_error, (s.last_ok_at < now() - make_interval(mins => s.max_age_minutes)) as stale
  from public.cron_job_state s where public.is_admin()
    and (s.last_status = 'FAILED' or (s.last_ok_at is not null and s.last_ok_at < now() - make_interval(mins => s.max_age_minutes)))
  order by s.job $$;

-- expected jobs that have never run yet are listed so a missing job is also a warning
insert into public.cron_job_state (job, max_age_minutes) values
  ('wms-evaluate-alerts', 10), ('wms-notify-dispatch', 10), ('wms-occupancy-snapshot', 1560), ('wms-mark-overdue', 1560), ('wms-generate-invoices', 1560),
  ('wms-readings-rollup', 1560), ('wms-maintenance-reminders', 1560), ('wms-backup-export', 1560), ('wms-cleanup', 1560)
on conflict (job) do nothing;

-- ---------- rate limiting (used by Edge Functions through the service role) ----------
create table public.rate_limits (key text not null, window_start timestamptz not null, hits integer not null default 0, primary key (key, window_start));
create or replace function public.rate_limit_hit(p_key text, p_window_seconds integer, p_max integer) returns boolean
language plpgsql security definer set search_path = '' as $$
declare w timestamptz := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds); n integer;
begin
  insert into public.rate_limits (key, window_start, hits) values (p_key, w, 1)
  on conflict (key, window_start) do update set hits = public.rate_limits.hits + 1 returning hits into n;
  return n <= p_max;
end $$;

-- ---------- retention settings and the clean-up job ----------
insert into public.app_settings (key, value, description) values
  ('retention', '{"notifications_days": 180, "outbox_days": 90, "cron_runs_days": 60, "rate_limit_days": 2, "soft_deleted_days": 365}', 'Days to keep operational data. Financial records are never deleted.'),
  ('security', '{"require_admin_mfa": false}', 'Require two-factor sign-in for SUPER_ADMIN')
on conflict (key) do nothing;

create or replace function public.cleanup_old_data() returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb := coalesce((select value from public.app_settings where key = 'retention'), '{}'::jsonb); n integer; res jsonb := '{}'::jsonb; d integer;
begin
  d := coalesce((r ->> 'notifications_days')::int, 180);
  delete from public.notifications where created_at < now() - make_interval(days => d) and read_at is not null; get diagnostics n = row_count; res := res || jsonb_build_object('notifications', n);
  d := coalesce((r ->> 'outbox_days')::int, 90);
  delete from public.notification_outbox where created_at < now() - make_interval(days => d) and status <> 'PENDING'; get diagnostics n = row_count; res := res || jsonb_build_object('outbox', n);
  d := coalesce((r ->> 'cron_runs_days')::int, 60);
  delete from public.cron_job_runs where started_at < now() - make_interval(days => d); get diagnostics n = row_count; res := res || jsonb_build_object('cron_runs', n);
  d := coalesce((r ->> 'rate_limit_days')::int, 2);
  delete from public.rate_limits where window_start < now() - make_interval(days => d); get diagnostics n = row_count; res := res || jsonb_build_object('rate_limits', n);
  d := coalesce((r ->> 'soft_deleted_days')::int, 365);
  delete from public.client_contacts where deleted_at is not null and deleted_at < now() - make_interval(days => d); get diagnostics n = row_count; res := res || jsonb_build_object('client_contacts', n);
  return res;
end $$;

-- nothing financial is ever hard-deleted (or any document a client could be shown)
create or replace function public.forbid_hard_delete() returns trigger language plpgsql set search_path = '' as $$
begin raise exception '% records cannot be deleted', tg_table_name using errcode = 'WMS59'; end $$;
do $$ declare t text; begin
  foreach t in array array['invoices', 'invoice_lines', 'payments', 'payment_allocations', 'adjustment_notes', 'adjustment_note_lines', 'opening_balances', 'inward_receipts', 'delivery_challans'] loop
    if not exists (select 1 from pg_trigger where tgrelid = ('public.' || t)::regclass and tgname = 'zz_forbid_hard_delete') then
      execute format('create trigger zz_forbid_hard_delete before delete on public.%I for each row execute function public.forbid_hard_delete()', t);
    end if;
  end loop;
end $$;

-- ---------- dashboards ----------
create or replace function public.admin_dashboard() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m0 date := date_trunc('month', public.today_ist())::date; d jsonb; exp_days integer := coalesce((select value #>> '{}' from public.app_settings where key = 'expiry_alert_days')::int, 30);
begin
  if not public.is_admin() then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  select jsonb_build_object(
    'occupancy', (select coalesce(jsonb_agg(x order by x ->> 'warehouse', x ->> 'zone'), '[]') from (
        select jsonb_build_object('warehouse_id', w.id, 'warehouse', w.code, 'zone_id', z.id, 'zone', z.code, 'zone_name', z.name, 'slots', count(s.id),
          'occupied', count(s.id) filter (where s.status = 'OCCUPIED'), 'reserved', count(s.id) filter (where s.status = 'RESERVED')) x
        from public.brigade_slots s join public.zones z on z.id = s.zone_id join public.warehouses w on w.id = s.warehouse_id
        where s.deleted_at is null and w.deleted_at is null group by w.id, w.code, z.id, z.code, z.name) q),
    'revenue', (select jsonb_build_object('rent_paise', coalesce(sum(rent_taxable_paise), 0), 'labour_paise', coalesce(sum(labour_taxable_paise), 0), 'other_paise', coalesce(sum(other_taxable_paise), 0))
        from public.invoices where status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and invoice_date >= m0),
    'outstanding_paise', (select coalesce(sum(grand_total_paise - paid_paise - credit_paise), 0) from public.invoices where status in ('ISSUED', 'PARTIALLY_PAID', 'OVERDUE')),
    'top_clients', (select coalesce(jsonb_agg(x), '[]') from (select jsonb_build_object('client_id', c.id, 'name', c.company_name, 'taxable_paise', sum(i.taxable_paise)) x
        from public.invoices i join public.clients c on c.id = i.client_id where i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.invoice_date >= public.today_ist() - 90
        group by c.id, c.company_name order by sum(i.taxable_paise) desc limit 5) q),
    'expiring', (select jsonb_build_object('lines', count(*), 'days', exp_days) from public.stock_items where deleted_at is null and quantity > 0 and expiry_date between public.today_ist() and public.today_ist() + exp_days),
    'open_alerts', (select jsonb_build_object('total', count(*), 'critical', count(*) filter (where severity = 'CRITICAL')) from public.alerts where recovered_at is null and status <> 'RESOLVED'),
    'sensors_offline', (select count(*) from public.sensors where deleted_at is null and status = 'ACTIVE' and not is_manual and (last_seen_at is null or last_seen_at < now() - interval '15 minutes')),
    'maintenance_due', (select count(*) from public.maintenance_tasks where status in ('OPEN', 'IN_PROGRESS') and due_date <= public.today_ist() + 14),
    'cron_warnings', (select coalesce(jsonb_agg(jsonb_build_object('job', job, 'status', status, 'last_ok_at', last_ok_at, 'error', last_error)), '[]') from public.cron_health()),
    'no_manager', (select coalesce(jsonb_agg(code), '[]') from public.warehouse_manager_counts where managers = 0),
    'pending_change_requests', (select count(*) from public.client_change_requests where status = 'PENDING')
  ) into d;
  return d;
end $$;

create or replace function public.manager_dashboard(p_warehouse_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d jsonb; today date := public.today_ist();
begin
  if not public.can_write_warehouse(p_warehouse_id) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  select jsonb_build_object(
    'expected_lorries', (select coalesce(jsonb_agg(x order by x ->> 'when'), '[]') from (
        select jsonb_build_object('kind', 'INWARD', 'when', b.from_date, 'client', c.company_name, 'ref', b.booking_no) x from public.space_bookings b join public.clients c on c.id = b.client_id
          where b.warehouse_id = p_warehouse_id and b.status = 'APPROVED' and b.from_date = today and b.deleted_at is null
        union all select jsonb_build_object('kind', 'OUTWARD', 'when', r.requested_date, 'client', c.company_name, 'ref', r.request_no) from public.dispatch_requests r join public.clients c on c.id = r.client_id
          where r.warehouse_id = p_warehouse_id and r.status in ('APPROVED', 'PICKING') and r.requested_date = today and r.deleted_at is null) q),
    'pending_receipts', (select count(*) from public.gate_entries where warehouse_id = p_warehouse_id and direction = 'INWARD' and status in ('AT_GATE', 'UNLOADING') and deleted_at is null),
    'pending_dispatches', (select count(*) from public.dispatch_requests where warehouse_id = p_warehouse_id and status in ('REQUESTED', 'APPROVED', 'PICKING') and deleted_at is null),
    'staff_on_shift', (select coalesce(jsonb_agg(jsonb_build_object('user_id', a.user_id, 'name', p.full_name, 'check_in_at', a.check_in_at)), '[]')
        from public.attendance a join public.profiles p on p.id = a.user_id where a.warehouse_id = p_warehouse_id and a.work_date = today and a.check_in_at is not null and a.check_out_at is null),
    'open_alerts', (select jsonb_build_object('total', count(*), 'critical', count(*) filter (where severity = 'CRITICAL')) from public.alerts where warehouse_id = p_warehouse_id and recovered_at is null and status <> 'RESOLVED'),
    'tasks', (select count(*) from public.maintenance_tasks where warehouse_id = p_warehouse_id and status in ('OPEN', 'IN_PROGRESS') and due_date <= today + 7),
    'pending_corrections', (select count(*) from public.attendance where warehouse_id = p_warehouse_id and correction_status = 'PENDING'),
    'open_tickets', (select count(*) from public.support_tickets where warehouse_id = p_warehouse_id and status in ('OPEN', 'IN_PROGRESS', 'WAITING_CLIENT'))
  ) into d;
  return d;
end $$;

create or replace function public.client_dashboard(p_client_id uuid default null) returns jsonb language plpgsql stable set search_path = '' as $$
declare cid uuid := coalesce(p_client_id, public.current_client_id()); today date := public.today_ist(); d jsonb; exp_days integer := coalesce((select value #>> '{}' from public.app_settings where key = 'expiry_alert_days')::int, 30);
begin
  if cid is null then return '{}'::jsonb; end if;
  select jsonb_build_object(
    'brigades_held', (select count(*) from public.slot_allocations a where a.client_id = cid and not a.cancelled and a.start_date <= today and (a.end_date is null or a.end_date >= today)),
    'stock_by_band', (select coalesce(jsonb_agg(x), '[]') from (select jsonb_build_object('band', coalesce(storage_type::text, 'DRY'), 'lines', count(*), 'quantity', sum(quantity), 'weight_kg', sum(weight_kg)) x
        from public.stock_items where client_id = cid and deleted_at is null and quantity > 0 group by storage_type order by 1) q),
    'expiring', (select coalesce(jsonb_agg(x), '[]') from (select jsonb_build_object('id', id, 'item', item_name, 'batch', batch_no, 'expiry', expiry_date, 'quantity', quantity, 'unit', unit) x
        from public.stock_items where client_id = cid and deleted_at is null and quantity > 0 and expiry_date between today and today + exp_days order by expiry_date limit 10) q),
    'open_requests', jsonb_build_object(
        'bookings', (select count(*) from public.space_bookings where client_id = cid and status = 'REQUESTED' and deleted_at is null),
        'dispatch', (select count(*) from public.dispatch_requests where client_id = cid and status in ('REQUESTED', 'APPROVED', 'PICKING') and deleted_at is null),
        'tickets', (select count(*) from public.support_tickets where client_id = cid and status in ('OPEN', 'IN_PROGRESS', 'WAITING_CLIENT')),
        'changes', (select count(*) from public.client_change_requests where client_id = cid and status = 'PENDING')),
    'outstanding_paise', (select coalesce(sum(grand_total_paise - paid_paise - credit_paise), 0) from public.invoices where client_id = cid and status in ('ISSUED', 'PARTIALLY_PAID', 'OVERDUE'))
        + coalesce((select sum(grand_total_paise - paid_paise) from public.adjustment_notes where client_id = cid and kind = 'DEBIT'), 0)
        + coalesce((select amount_paise from public.opening_balances where client_id = cid), 0),
    'recent_documents', (select coalesce(jsonb_agg(x order by x ->> 'date' desc), '[]') from (
        (select jsonb_build_object('type', 'RECEIPT', 'id', id, 'no', receipt_no, 'date', received_at::date) x from public.inward_receipts where client_id = cid and status = 'CONFIRMED' order by received_at desc limit 3)
        union all (select jsonb_build_object('type', 'CHALLAN', 'id', id, 'no', challan_no, 'date', dispatched_at::date) from public.delivery_challans where client_id = cid and status = 'CONFIRMED' order by dispatched_at desc limit 3)
        union all (select jsonb_build_object('type', 'INVOICE', 'id', id, 'no', invoice_no, 'date', invoice_date) from public.invoices where client_id = cid and status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') order by invoice_date desc limit 3)) q),
    'active_alerts', (select coalesce(jsonb_agg(x), '[]') from (select jsonb_build_object('id', a.id, 'kind', a.kind, 'severity', a.severity, 'since', a.event_start, 'status', a.status) x
        from public.alerts a where a.recovered_at is null and a.status <> 'RESOLVED' and exists (select 1 from public.alert_stock s where s.alert_id = a.id and s.client_id = cid) order by a.event_start desc limit 10) q)
  ) into d;
  return d;
end $$;

-- ---------- imports: dry-run preview with an error report; all or nothing ----------
create or replace function public.import_rows(p_kind text, p_rows jsonb, p_dry_run boolean default true) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  rec jsonb; i integer := 0; errs jsonb := '[]'::jsonb; ok integer := 0; msg text; c public.clients; w public.warehouses; s public.brigade_slots; z public.zones; v_item uuid; v_unit_w numeric; v_qty numeric;
  st public.storage_type; cond public.stock_condition; v_gst text; v_amt bigint;
begin
  if not public.is_admin() then raise exception 'Only an administrator can import data' using errcode = 'WMS03'; end if;
  if p_kind not in ('clients', 'companies', 'opening_stock', 'opening_balances') then raise exception 'Unknown import kind' using errcode = 'WMS57'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'The file has no rows' using errcode = 'WMS57'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'At most 5000 rows per import' using errcode = 'WMS57'; end if;
  begin
    for rec in select e from jsonb_array_elements(p_rows) e loop
      i := i + 1;
      begin
        if p_kind = 'clients' then
          if coalesce(trim(rec ->> 'company_name'), '') = '' then raise exception 'company_name: required'; end if;
          v_gst := nullif(upper(trim(rec ->> 'gstin')), '');
          if v_gst is not null and not public.is_valid_gstin(v_gst) then raise exception 'gstin: % is not a valid GSTIN', v_gst; end if;
          if exists (select 1 from public.clients where lower(company_name) = lower(trim(rec ->> 'company_name')) and deleted_at is null) then raise exception 'company_name: already exists'; end if;
          if v_gst is not null and exists (select 1 from public.clients where gstin = v_gst and deleted_at is null) then raise exception 'gstin: already used by another client'; end if;
          insert into public.clients (company_name, gstin, pan, contact_name, phone, email, address_line1, city, district, state, state_code, pincode, credit_limit_paise)
          values (trim(rec ->> 'company_name'), v_gst, nullif(upper(trim(rec ->> 'pan')), ''), nullif(trim(rec ->> 'contact_name'), ''), nullif(trim(rec ->> 'phone'), ''),
                  nullif(trim(rec ->> 'email'), ''), nullif(trim(rec ->> 'address_line1'), ''), nullif(trim(rec ->> 'city'), ''), nullif(trim(rec ->> 'district'), ''),
                  nullif(trim(rec ->> 'state'), ''), coalesce(nullif(trim(rec ->> 'state_code'), ''), substr(v_gst, 1, 2)), nullif(trim(rec ->> 'pincode'), ''),
                  round(coalesce(nullif(rec ->> 'credit_limit_rupees', '')::numeric, 0) * 100)::bigint);
        else
          select * into c from public.clients where upper(code) = upper(trim(rec ->> 'client_code')) and deleted_at is null;
          if c.id is null then raise exception 'client_code: % not found', coalesce(rec ->> 'client_code', ''); end if;
          if p_kind = 'companies' then
            if coalesce(trim(rec ->> 'name'), '') = '' then raise exception 'name: required'; end if;
            v_gst := nullif(upper(trim(rec ->> 'gstin')), '');
            if v_gst is not null and not public.is_valid_gstin(v_gst) then raise exception 'gstin: % is not a valid GSTIN', v_gst; end if;
            insert into public.company_master (client_id, kind, name, gstin, city, state, state_code, pincode, contact_name, phone, email)
            values (c.id, coalesce(nullif(upper(trim(rec ->> 'kind')), ''), 'BOTH')::public.company_kind, trim(rec ->> 'name'), v_gst, nullif(trim(rec ->> 'city'), ''), nullif(trim(rec ->> 'state'), ''),
                    coalesce(nullif(trim(rec ->> 'state_code'), ''), substr(v_gst, 1, 2)), nullif(trim(rec ->> 'pincode'), ''), nullif(trim(rec ->> 'contact_name'), ''), nullif(trim(rec ->> 'phone'), ''), nullif(trim(rec ->> 'email'), ''));
          elsif p_kind = 'opening_balances' then
            if coalesce(rec ->> 'amount_rupees', '') !~ '^-?[0-9]+(\.[0-9]{1,2})?$' then raise exception 'amount_rupees: a number with at most 2 decimals is required'; end if;
            if coalesce(rec ->> 'as_of', '') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'as_of: date must be YYYY-MM-DD'; end if;
            if exists (select 1 from public.opening_balances where client_id = c.id) then raise exception 'client_code: opening balance already set'; end if;
            v_amt := round((rec ->> 'amount_rupees')::numeric * 100)::bigint;
            insert into public.opening_balances (client_id, as_of, amount_paise, notes) values (c.id, (rec ->> 'as_of')::date, v_amt, nullif(trim(rec ->> 'notes'), ''));
          else -- opening_stock
            select * into s from public.brigade_slots where upper(code) = upper(trim(rec ->> 'slot_code')) and deleted_at is null;
            if s.id is null then raise exception 'slot_code: % not found', coalesce(rec ->> 'slot_code', ''); end if;
            if coalesce(trim(rec ->> 'item_name'), '') = '' then raise exception 'item_name: required'; end if;
            if coalesce(trim(rec ->> 'unit'), '') = '' then raise exception 'unit: required'; end if;
            if coalesce(rec ->> 'quantity', '') !~ '^[0-9]+(\.[0-9]{1,3})?$' or (rec ->> 'quantity')::numeric <= 0 then raise exception 'quantity: a positive number is required'; end if;
            v_qty := (rec ->> 'quantity')::numeric;
            v_unit_w := coalesce(nullif(rec ->> 'unit_weight_kg', '')::numeric, 0);
            st := nullif(upper(trim(rec ->> 'storage_type')), '')::public.storage_type;
            cond := coalesce(nullif(upper(trim(rec ->> 'condition')), ''), 'GOOD')::public.stock_condition;
            if nullif(rec ->> 'expiry_date', '') is not null and (rec ->> 'expiry_date') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'expiry_date: date must be YYYY-MM-DD'; end if;
            if nullif(rec ->> 'mfg_date', '') is not null and (rec ->> 'mfg_date') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'mfg_date: date must be YYYY-MM-DD'; end if;
            s := public.occupy_slot(s.id, c.id, s.warehouse_id, st, nullif(rec ->> 'required_temp_c', '')::numeric, round(v_qty * v_unit_w, 3), 'OPENING_STOCK', null, public.today_ist());
            insert into public.stock_items (client_id, warehouse_id, zone_id, slot_id, slot_code, item_name, sku, batch_no, mfg_date, expiry_date, unit, quantity, packages, unit_weight_kg, weight_kg,
                                            condition, storage_type, required_temp_c, received_at)
            values (c.id, s.warehouse_id, s.zone_id, s.id, s.code, trim(rec ->> 'item_name'), nullif(trim(rec ->> 'sku'), ''), nullif(trim(rec ->> 'batch_no'), ''),
                    nullif(rec ->> 'mfg_date', '')::date, nullif(rec ->> 'expiry_date', '')::date, trim(rec ->> 'unit'), v_qty, coalesce(nullif(rec ->> 'packages', '')::int, 0), v_unit_w,
                    round(v_qty * v_unit_w, 3), cond, st, nullif(rec ->> 'required_temp_c', '')::numeric, now())
            returning id into v_item;
            insert into public.stock_movements (movement_type, stock_item_id, client_id, warehouse_id, to_slot_id, qty_delta, weight_delta, document_type, reason)
            values ('IN', v_item, c.id, s.warehouse_id, s.id, v_qty, round(v_qty * v_unit_w, 3), 'OPENING_STOCK', 'Opening stock import');
          end if;
        end if;
        ok := ok + 1;
      exception when others then
        msg := sqlerrm;
        errs := errs || jsonb_build_object('row', i, 'column', nullif(split_part(msg, ':', 1), msg), 'message', msg);
      end;
    end loop;
    if p_dry_run or jsonb_array_length(errs) > 0 then
      raise exception '%', jsonb_build_object('kind', p_kind, 'dry_run', p_dry_run, 'rows', i, 'valid', ok, 'errors', errs, 'imported', 0)::text using errcode = 'WMS99';
    end if;
  exception when sqlstate 'WMS99' then
    return sqlerrm::jsonb;
  end;
  return jsonb_build_object('kind', p_kind, 'dry_run', false, 'rows', i, 'valid', ok, 'errors', '[]'::jsonb, 'imported', ok);
end $$;

-- ---------- backups: nightly export of key tables to a private bucket by the backup-export Edge Function ----------
insert into storage.buckets (id, name, public, file_size_limit) values ('backups', 'backups', false, 52428800) on conflict (id) do nothing;
create or replace function public.dispatch_backup() returns boolean language plpgsql security definer set search_path = '' as $$
declare v_url text := (select value from public.internal_secrets where key = 'functions_url'); v_sec text := (select value from public.internal_secrets where key = 'cron_secret');
begin
  if v_url is null or v_sec is null then raise exception 'functions_url and cron_secret are not set (see docs/backups.md)'; end if;
  perform net.http_post(url := v_url || '/backup-export', headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_sec), body := '{}'::jsonb);
  return true;
end $$;

-- ---------- RLS and grants ----------
alter table public.cron_job_state enable row level security;
alter table public.cron_job_runs enable row level security;
alter table public.rate_limits enable row level security;
create policy cron_state_select on public.cron_job_state for select to authenticated using (public.is_admin());
create policy cron_runs_select on public.cron_job_runs for select to authenticated using (public.is_admin());
revoke all on public.cron_job_state, public.cron_job_runs, public.rate_limits from anon, authenticated;
grant select on public.cron_job_state, public.cron_job_runs to authenticated;
revoke execute on all functions in schema public from anon, public;
revoke execute on function public.cron_run(text, text, boolean, integer), public.rate_limit_hit(text, integer, integer), public.cleanup_old_data(), public.dispatch_backup() from authenticated;

-- ---------- schedule through cron_run so every run is logged and failures raise an admin warning ----------
select cron.schedule('wms-evaluate-alerts', '* * * * *', $cron$select public.cron_run('wms-evaluate-alerts', 'select public.evaluate_alerts()', false, 10)$cron$);
select cron.schedule('wms-notify-dispatch', '* * * * *', $cron$select public.cron_run('wms-notify-dispatch', 'select public.dispatch_notifications()', false, 10)$cron$);
select cron.schedule('wms-readings-rollup', '30 20 * * *', $cron$select public.cron_run('wms-readings-rollup', 'select public.rollup_readings()')$cron$);
select cron.schedule('wms-maintenance-reminders', '30 2 * * *', $cron$select public.cron_run('wms-maintenance-reminders', 'select public.maintenance_reminders()')$cron$);
select cron.schedule('wms-occupancy-snapshot', '35 18 * * *', $cron$select public.cron_run('wms-occupancy-snapshot', 'select public.snapshot_occupancy_backfill()')$cron$);
select cron.schedule('wms-mark-overdue', '0 19 * * *', $cron$select public.cron_run('wms-mark-overdue', 'select public.mark_overdue_invoices()')$cron$);
select cron.schedule('wms-generate-invoices', '10 19 * * *', $cron$select public.cron_run('wms-generate-invoices', 'select public.generate_scheduled_drafts()')$cron$);
select cron.schedule('wms-backup-export', '30 21 * * *', $cron$select public.cron_run('wms-backup-export', 'select public.dispatch_backup()')$cron$);
select cron.schedule('wms-cleanup', '0 22 * * *', $cron$select public.cron_run('wms-cleanup', 'select public.cleanup_old_data()')$cron$);

-- >>> 20261119000005_phase5_security.sql
-- =====================================================================
-- Phase 5 / 4: security hardening.
--   * two-factor sign-in for SUPER_ADMIN (switchable; cannot be switched on from a session that has not passed the second factor)
--   * least privilege: no table privilege without a policy that could use it
--   * tighter ticket attachment access
-- =====================================================================

-- ---------- optional two-factor sign-in for the administrator ----------
create or replace function public.mfa_required() returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce((select (value ->> 'require_admin_mfa')::boolean from public.app_settings where key = 'security'), false) $$;

create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = ''
as $$
  select coalesce(public.current_app_role() = 'SUPER_ADMIN', false)
     and (auth.uid() is null or not public.mfa_required() or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2')
$$;

-- the one place a session may read its own two-factor state (the app uses it to show the enrolment or challenge screen)
create or replace function public.my_security_state() returns jsonb language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('mfa_required', public.mfa_required() and public.current_app_role() = 'SUPER_ADMIN', 'aal', coalesce(auth.jwt() ->> 'aal', 'aal1'), 'role', public.current_app_role()) $$;

create or replace function public.set_require_admin_mfa(p_on boolean) returns void language plpgsql security definer set search_path = ''
as $$
begin
  if public.current_app_role() is distinct from 'SUPER_ADMIN' then raise exception 'Only an administrator can change this' using errcode = 'WMS03'; end if;
  if p_on and coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2' then
    raise exception 'Sign in with your second factor first, then switch this on (otherwise you could lock yourself out)' using errcode = 'WMS60'; end if;
  insert into public.app_settings (key, value, description) values ('security', jsonb_build_object('require_admin_mfa', p_on), 'Require two-factor sign-in for SUPER_ADMIN')
  on conflict (key) do update set value = jsonb_build_object('require_admin_mfa', p_on), updated_at = now();
end $$;

-- ---------- least privilege: remove table privileges that no policy can ever use ----------
do $$
declare r record;
begin
  for r in
    select c.relname, ops.op
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    cross join (values ('insert', 'INSERT'), ('update', 'UPDATE'), ('delete', 'DELETE'), ('select', 'SELECT')) ops(op, cmd)
    where n.nspname = 'public' and c.relkind in ('r', 'p') and not c.relispartition and has_table_privilege('authenticated', c.oid, ops.op)
      and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.cmd in (ops.cmd, 'ALL'))
  loop
    execute format('revoke %s on public.%I from authenticated', r.op, r.relname);
  end loop;
end $$;

-- ---------- ticket attachments: a manager only reaches clients with a ticket at one of their warehouses ----------
drop policy if exists wms_tickets_insert on storage.objects;
drop policy if exists wms_tickets_select on storage.objects;
create or replace function public.ticket_object_allowed(p_name text) returns boolean language sql stable security definer set search_path = ''
as $$
  select (storage.foldername(p_name))[1] ~ '^[0-9a-f-]{36}$' and (
    public.is_my_client(((storage.foldername(p_name))[1])::uuid) or public.is_admin()
    or exists (select 1 from public.support_tickets t where t.client_id = ((storage.foldername(p_name))[1])::uuid and t.warehouse_id is not null and public.manages_warehouse(t.warehouse_id)))
$$;
create policy wms_tickets_insert on storage.objects for insert to authenticated with check (bucket_id = 'tickets' and public.ticket_object_allowed(name));
create policy wms_tickets_select on storage.objects for select to authenticated using (bucket_id = 'tickets' and public.ticket_object_allowed(name));

revoke execute on all functions in schema public from anon, public;

-- ---------- backups bucket: the administrator can list and download the nightly exports (nobody else; written only by the Edge Function) ----------
create policy wms_backups_select on storage.objects for select to authenticated using (bucket_id = 'backups' and public.is_admin());

-- >>> 20261119000006_phase5_reports.sql
-- =====================================================================
-- Phase 5 / 5: one report engine for the on-screen reports and their CSV / PDF exports.
-- SECURITY INVOKER: row level security decides what each role sees, exactly as for the tables themselves.
-- Returns {total, rows}; the screen asks for 100 rows, an export asks page by page.
-- =====================================================================
create or replace function public.report_rows(p_report text, p_from date, p_to date, p_warehouse uuid default null, p_client uuid default null, p_limit integer default 100, p_offset integer default 0)
returns jsonb language plpgsql stable set search_path = ''
as $$
declare
  v_from timestamptz := ((coalesce(p_from, date '2000-01-01')::text || ' 00:00:00+05:30')::timestamptz);
  v_to   timestamptz := ((coalesce(p_to, date '2999-12-31')::text || ' 23:59:59.999+05:30')::timestamptz);
  v_lim integer := least(greatest(coalesce(p_limit, 100), 1), 5000);
  v_off integer := greatest(coalesce(p_offset, 0), 0);
  v_total bigint; v_rows jsonb;
begin
  if p_report = 'stock' then
    select count(*) into v_total from public.stock_items s where s.deleted_at is null and s.quantity > 0 and (p_warehouse is null or s.warehouse_id = p_warehouse) and (p_client is null or s.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select c.company_name client, w.code warehouse, s.slot_code slot, s.item_name item, s.sku, s.batch_no batch, s.expiry_date expiry, s.quantity, s.unit, s.weight_kg
      from public.stock_items s join public.clients c on c.id = s.client_id join public.warehouses w on w.id = s.warehouse_id
      where s.deleted_at is null and s.quantity > 0 and (p_warehouse is null or s.warehouse_id = p_warehouse) and (p_client is null or s.client_id = p_client)
      order by c.company_name, s.item_name, s.id limit v_lim offset v_off) r;
  elsif p_report = 'expiry' then
    select count(*) into v_total from public.stock_items s where s.deleted_at is null and s.quantity > 0 and s.expiry_date between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or s.warehouse_id = p_warehouse) and (p_client is null or s.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select c.company_name client, w.code warehouse, s.slot_code slot, s.item_name item, s.batch_no batch, s.expiry_date expiry, s.quantity, s.unit
      from public.stock_items s join public.clients c on c.id = s.client_id join public.warehouses w on w.id = s.warehouse_id
      where s.deleted_at is null and s.quantity > 0 and s.expiry_date between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or s.warehouse_id = p_warehouse) and (p_client is null or s.client_id = p_client)
      order by s.expiry_date, s.id limit v_lim offset v_off) r;
  elsif p_report = 'receipts' then
    select count(*) into v_total from public.inward_receipts x where x.deleted_at is null and x.received_at between v_from and v_to and (p_warehouse is null or x.warehouse_id = p_warehouse) and (p_client is null or x.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select x.receipt_no "number", (x.received_at at time zone 'Asia/Kolkata')::date date, c.company_name client, w.code warehouse, x.status::text status
      from public.inward_receipts x join public.clients c on c.id = x.client_id join public.warehouses w on w.id = x.warehouse_id
      where x.deleted_at is null and x.received_at between v_from and v_to and (p_warehouse is null or x.warehouse_id = p_warehouse) and (p_client is null or x.client_id = p_client)
      order by x.received_at desc, x.id limit v_lim offset v_off) r;
  elsif p_report = 'challans' then
    select count(*) into v_total from public.delivery_challans x where x.deleted_at is null and x.dispatched_at between v_from and v_to and (p_warehouse is null or x.warehouse_id = p_warehouse) and (p_client is null or x.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select x.challan_no "number", (x.dispatched_at at time zone 'Asia/Kolkata')::date date, c.company_name client, w.code warehouse, x.dispatch_temp_c temp_c, x.status::text status
      from public.delivery_challans x join public.clients c on c.id = x.client_id join public.warehouses w on w.id = x.warehouse_id
      where x.deleted_at is null and x.dispatched_at between v_from and v_to and (p_warehouse is null or x.warehouse_id = p_warehouse) and (p_client is null or x.client_id = p_client)
      order by x.dispatched_at desc, x.id limit v_lim offset v_off) r;
  elsif p_report = 'movements' then
    select count(*) into v_total from public.stock_movements m where m.created_at between v_from and v_to and (p_warehouse is null or m.warehouse_id = p_warehouse) and (p_client is null or m.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select (m.created_at at time zone 'Asia/Kolkata')::date date, m.movement_type::text type, c.company_name client, w.code warehouse, m.qty_delta quantity, m.weight_delta weight_kg, m.document_type document, m.reason
      from public.stock_movements m join public.clients c on c.id = m.client_id join public.warehouses w on w.id = m.warehouse_id
      where m.created_at between v_from and v_to and (p_warehouse is null or m.warehouse_id = p_warehouse) and (p_client is null or m.client_id = p_client)
      order by m.created_at desc, m.id desc limit v_lim offset v_off) r;
  elsif p_report = 'labour' then
    select count(*) into v_total from public.labour_entries l where not l.cancelled and l.created_at between v_from and v_to and (p_warehouse is null or l.warehouse_id = p_warehouse) and (p_client is null or l.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select (l.created_at at time zone 'Asia/Kolkata')::date date, l.document_type document, l.activity::text activity, c.company_name client, w.code warehouse, l.packages, l.tonnes, l.workers, l.hours
      from public.labour_entries l join public.clients c on c.id = l.client_id join public.warehouses w on w.id = l.warehouse_id
      where not l.cancelled and l.created_at between v_from and v_to and (p_warehouse is null or l.warehouse_id = p_warehouse) and (p_client is null or l.client_id = p_client)
      order by l.created_at desc, l.id limit v_lim offset v_off) r;
  elsif p_report = 'invoices' then
    select count(*) into v_total from public.invoices i where i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.invoice_date between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or i.warehouse_id = p_warehouse) and (p_client is null or i.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select i.invoice_no "number", i.invoice_date date, c.company_name client, w.code warehouse, i.status::text status, i.taxable_paise taxable_paise, i.tax_paise tax_paise, i.grand_total_paise total_paise, i.paid_paise paid_paise
      from public.invoices i join public.clients c on c.id = i.client_id join public.warehouses w on w.id = i.warehouse_id
      where i.status in ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'OVERDUE') and i.invoice_date between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or i.warehouse_id = p_warehouse) and (p_client is null or i.client_id = p_client)
      order by i.invoice_date desc, i.id limit v_lim offset v_off) r;
  elsif p_report = 'payments' then
    select count(*) into v_total from public.payments p where p.paid_on between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or p.warehouse_id = p_warehouse) and (p_client is null or p.client_id = p_client);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select p.payment_no "number", p.paid_on date, c.company_name client, p.method::text method, p.reference, p.status, p.amount_paise amount_paise
      from public.payments p join public.clients c on c.id = p.client_id
      where p.paid_on between coalesce(p_from, date '2000-01-01') and coalesce(p_to, date '2999-12-31') and (p_warehouse is null or p.warehouse_id = p_warehouse) and (p_client is null or p.client_id = p_client)
      order by p.paid_on desc, p.id limit v_lim offset v_off) r;
  elsif p_report = 'crew' then
    select count(*) into v_total from public.crew_log g where g.created_at between v_from and v_to and (p_warehouse is null or g.warehouse_id = p_warehouse);
    select coalesce(jsonb_agg(r), '[]') into v_rows from (
      select (g.created_at at time zone 'Asia/Kolkata')::date date, w.code warehouse, g.document_type document, coalesce(ir.receipt_no, dc.challan_no) "number", pr.full_name worker
      from public.crew_log g join public.warehouses w on w.id = g.warehouse_id join public.profiles pr on pr.id = g.user_id
      left join public.inward_receipts ir on g.document_type = 'INWARD_RECEIPT' and ir.id = g.document_id left join public.delivery_challans dc on g.document_type = 'DELIVERY_CHALLAN' and dc.id = g.document_id
      where g.created_at between v_from and v_to and (p_warehouse is null or g.warehouse_id = p_warehouse)
      order by g.created_at desc, g.id limit v_lim offset v_off) r;
  else
    raise exception 'Unknown report' using errcode = 'WMS57';
  end if;
  return jsonb_build_object('total', v_total, 'rows', v_rows);
end $$;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000007_phase5_rls_speed.sql
-- =====================================================================
-- Phase 5 / 6: row security that stays fast on big tables.
-- A policy that calls a SECURITY DEFINER function once per row cost ~0.4 ms a row (43 s to count 100,000 stock rows). The caller's reach is the
-- same for every row of a statement, so it is worked out ONCE per statement ("(select ...)" makes Postgres evaluate it as an InitPlan) and each
-- row then only needs a cheap membership test. Who can see what is unchanged: the RLS matrix test passes before and after.
-- =====================================================================
create or replace function public.readable_warehouse_ids() returns uuid[] language sql stable security definer set search_path = ''
as $$
  select case public.current_app_role()
    when 'SUPER_ADMIN' then coalesce((select array_agg(id) from public.warehouses), '{}')
    when 'WAREHOUSE_MANAGER' then coalesce((select array_agg(wm.warehouse_id) from public.warehouse_managers wm where wm.user_id = auth.uid() and wm.deleted_at is null), '{}')
    when 'STAFF' then coalesce((select array[p.warehouse_id] from public.profiles p where p.id = auth.uid() and p.warehouse_id is not null), '{}')
    else '{}'::uuid[] end
$$;
create or replace function public.managed_warehouse_ids() returns uuid[] language sql stable security definer set search_path = ''
as $$
  select case when public.current_app_role() = 'WAREHOUSE_MANAGER'
    then coalesce((select array_agg(wm.warehouse_id) from public.warehouse_managers wm where wm.user_id = auth.uid() and wm.deleted_at is null), '{}') else '{}'::uuid[] end
$$;

-- warehouse and client rows: admin, or a warehouse the caller works in, or the caller's own client
do $$
declare t text;
begin
  foreach t in array array['stock_items', 'stock_movements', 'inward_receipts', 'inward_receipt_lines', 'delivery_challans', 'delivery_challan_lines', 'dispatch_requests',
                           'dispatch_request_lines', 'gate_entries', 'gate_entry_lines', 'slot_allocations', 'space_bookings'] loop
    execute format('alter policy %I on public.%I using ((select public.is_admin()) or warehouse_id = any (((select public.readable_warehouse_ids())::uuid[])) or client_id = (select public.current_client_id()))', t || '_select', t);
  end loop;
end $$;

-- warehouse-only rows
alter policy labour_entries_select on public.labour_entries using ((select public.is_admin()) or warehouse_id = any (((select public.readable_warehouse_ids())::uuid[])));
alter policy dispatch_picks_select on public.dispatch_picks using ((select public.is_admin()) or warehouse_id = any (((select public.readable_warehouse_ids())::uuid[])));
alter policy audit_logs_select on public.audit_logs using ((select public.is_admin()));

-- billing rows: admin, accountant, the manager of the warehouse, the client itself
alter policy payments_select on public.payments using ((select public.is_admin()) or (select public.is_accountant()) or warehouse_id = any (((select public.managed_warehouse_ids())::uuid[])) or client_id = (select public.current_client_id()));
alter policy adjustment_notes_select on public.adjustment_notes using ((select public.is_admin()) or (select public.is_accountant()) or warehouse_id = any (((select public.managed_warehouse_ids())::uuid[])) or client_id = (select public.current_client_id()));
alter policy invoices_select on public.invoices using (
  (select public.is_admin()) or (select public.is_accountant())
  or (status <> all (array['DRAFT'::public.invoice_status, 'CANCELLED'::public.invoice_status])
      and (warehouse_id = any (((select public.managed_warehouse_ids())::uuid[])) or client_id = (select public.current_client_id()))));

revoke execute on all functions in schema public from anon, public;
-- (these two stay executable by signed-in users: row security policies run with the caller's own privileges)

-- >>> 20261119000008_contracts_optional.sql
-- Contracts are optional by default: an ACTIVE client can use any active warehouse straight away (gate entry, booking, dispatch).
-- Turn the setting on (app_settings 'contracts' {"required": true}) to require an active contract per client and warehouse again.
insert into public.app_settings (key, value, description) values ('contracts', '{"required": false}', 'Require an active contract before a client can use a warehouse')
on conflict (key) do nothing;

create or replace function public.client_has_active_contract(p_client_id uuid, p_warehouse_id uuid, p_on date default null)
returns boolean language sql stable security definer set search_path = ''
as $$
  select case when not coalesce((select (value ->> 'required')::boolean from public.app_settings where key = 'contracts'), false) then
    exists (select 1 from public.clients cl join public.warehouses w on w.id = p_warehouse_id
            where cl.id = p_client_id and cl.status = 'ACTIVE' and cl.deleted_at is null and w.is_active and w.deleted_at is null)
  else exists (
    select 1 from public.contracts c join public.clients cl on cl.id = c.client_id
    where c.client_id = p_client_id and c.warehouse_id = p_warehouse_id and c.deleted_at is null
      and c.status = 'ACTIVE' and cl.status = 'ACTIVE' and cl.deleted_at is null
      and c.start_date <= coalesce(p_on, public.today_ist()) and (c.end_date is null or c.end_date >= coalesce(p_on, public.today_ist()))) end
$$;

create or replace function public.client_sees_warehouse(p_warehouse_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select case when not coalesce((select (value ->> 'required')::boolean from public.app_settings where key = 'contracts'), false)
    then public.current_client_id() is not null and exists (select 1 from public.warehouses w where w.id = p_warehouse_id and w.is_active and w.deleted_at is null)
  else exists (select 1 from public.contracts c where c.client_id = public.current_client_id() and c.warehouse_id = p_warehouse_id and c.deleted_at is null) end
$$;

-- >>> 20261119000009_feature_switches.sql
-- Feature switches the administrator can turn off for now (System health page). Off = hidden from menus and blocked.
insert into public.app_settings (key, value, description) values
  ('features', '{"sensors": false, "qr": false, "coldChain": false}', 'Switch parts of the app on or off: sensors, QR labels and scanning, live cold chain')
on conflict (key) do nothing;

-- >>> 20261119000010_staff_dispatch_quick_client.sql
-- Staff can raise dispatch requests, and add a client on the spot when a lorry arrives.

-- 1) staff see clients when contracts are optional (otherwise the client list at the gate is empty for them)
create or replace function public.can_see_client(p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_admin() or public.is_accountant()
      or public.current_app_role() = 'WAREHOUSE_MANAGER'
      or public.is_my_client(p_client_id)
      or (public.current_app_role() = 'STAFF' and not coalesce((select (value ->> 'required')::boolean from public.app_settings where key = 'contracts'), false))
      or exists (select 1 from public.contracts c
                 where c.client_id = p_client_id and c.deleted_at is null and public.can_read_warehouse(c.warehouse_id))
$$;

-- 2) dispatch requests: anyone who works in the warehouse may raise one (managers still approve)
alter policy dispatch_requests_insert on public.dispatch_requests
  with check (public.can_operate_warehouse(warehouse_id) or (public.is_my_client(client_id) and public.client_sees_warehouse(warehouse_id)));
alter policy dispatch_request_lines_insert on public.dispatch_request_lines
  with check (public.can_operate_warehouse(warehouse_id) or public.is_my_client(client_id));

do $$
declare r record; def text;
begin
  for r in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prosrc like '%Not allowed to raise dispatch requests%' and p.prosrc like '%can_write_warehouse(new.warehouse_id)%' loop
    def := replace(pg_get_functiondef(r.oid), 'can_write_warehouse(new.warehouse_id)', 'can_operate_warehouse(new.warehouse_id)');
    execute def;
  end loop;
end $$;

-- 3) add a client in one step at the gate
create or replace function public.quick_create_client(p_name text, p_phone text default null, p_gstin text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; g text := nullif(upper(trim(p_gstin)), '');
begin
  if public.current_app_role() not in ('SUPER_ADMIN', 'WAREHOUSE_MANAGER', 'STAFF') then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if p_name is null or length(trim(p_name)) < 2 then raise exception 'Enter the company name' using errcode = 'WMS08'; end if;
  if g is not null and not public.is_valid_gstin(g) then raise exception 'GSTIN is not valid' using errcode = 'WMS08'; end if;
  select id into v_id from public.clients where lower(company_name) = lower(trim(p_name)) and deleted_at is null limit 1;
  if v_id is not null then return v_id; end if;
  insert into public.clients (company_name, phone, gstin, state_code) values (trim(p_name), nullif(trim(p_phone), ''), g, substr(g, 1, 2)) returning id into v_id;
  return v_id;
end $$;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000011_inward_advice.sql
-- Inward consignment advice: a client tells the warehouse in advance what is coming. Optional; the warehouse never has to wait for one.
create sequence public.advice_no_seq;
create table public.inward_advices (
  id uuid primary key default gen_random_uuid(),
  advice_no text not null unique default ('IA' || lpad(nextval('public.advice_no_seq')::text, 5, '0')),
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  company_id uuid references public.company_master(id),
  expected_date date not null,
  lorry_number text, driver_name text, driver_phone text, remarks text,
  status text not null default 'ADVISED' check (status in ('ADVISED', 'ARRIVED', 'CANCELLED')),
  gate_entry_id uuid references public.gate_entries(id),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index inward_advices_wh_idx on public.inward_advices (warehouse_id, status, expected_date);
create index inward_advices_client_idx on public.inward_advices (client_id, created_at desc);
create table public.inward_advice_lines (
  id uuid primary key default gen_random_uuid(),
  advice_id uuid not null references public.inward_advices(id),
  line_no integer not null,
  item_name text not null check (length(trim(item_name)) > 0),
  sku text, batch_no text, expiry_date date,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null default 'BOX',
  packages integer not null default 0,
  storage_type public.storage_type, required_temp_c numeric(5,2),
  unique (advice_id, line_no)
);

create or replace function public.create_inward_advice(p_warehouse_id uuid, p_expected date, p_company_id uuid, p_lorry text, p_driver_name text, p_driver_phone text,
  p_remarks text, p_lines jsonb, p_client_id uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid; v_id uuid; l jsonb; i integer := 0;
begin
  if public.is_client() then cid := public.current_client_id();
  elsif public.can_operate_warehouse(p_warehouse_id) then cid := p_client_id;
  end if;
  if cid is null then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if not public.client_has_active_contract(cid, p_warehouse_id, p_expected) then raise exception 'This client cannot use this warehouse' using errcode = 'WMS14'; end if;
  if p_company_id is not null and not public.company_belongs_to_client(p_company_id, cid) then raise exception 'Company does not belong to this client' using errcode = '23514'; end if;
  if p_expected is null or p_expected < public.today_ist() - 1 then raise exception 'Choose today or a later date' using errcode = 'WMS08'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Add at least one item' using errcode = 'WMS08'; end if;
  insert into public.inward_advices (client_id, warehouse_id, company_id, expected_date, lorry_number, driver_name, driver_phone, remarks)
  values (cid, p_warehouse_id, p_company_id, p_expected, nullif(upper(regexp_replace(coalesce(p_lorry, ''), '[^A-Za-z0-9]', '', 'g')), ''), nullif(trim(p_driver_name), ''), nullif(trim(p_driver_phone), ''), nullif(trim(p_remarks), ''))
  returning id into v_id;
  for l in select e from jsonb_array_elements(p_lines) e loop
    i := i + 1;
    if coalesce(trim(l ->> 'item_name'), '') = '' or coalesce((l ->> 'quantity')::numeric, 0) <= 0 then raise exception 'Line %: item and quantity are required', i using errcode = 'WMS08'; end if;
    insert into public.inward_advice_lines (advice_id, line_no, item_name, sku, batch_no, expiry_date, quantity, unit, packages, storage_type, required_temp_c)
    values (v_id, i, trim(l ->> 'item_name'), nullif(trim(l ->> 'sku'), ''), nullif(trim(l ->> 'batch_no'), ''), nullif(l ->> 'expiry_date', '')::date, (l ->> 'quantity')::numeric,
            coalesce(nullif(trim(l ->> 'unit'), ''), 'BOX'), coalesce(nullif(l ->> 'packages', '')::int, 0), nullif(l ->> 'storage_type', '')::public.storage_type, nullif(l ->> 'required_temp_c', '')::numeric);
  end loop;
  return v_id;
end $$;

create or replace function public.cancel_inward_advice(p_advice_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare a public.inward_advices;
begin
  select * into a from public.inward_advices where id = p_advice_id for update;
  if a.id is null then raise exception 'Not found' using errcode = 'P0002'; end if;
  if not (public.is_my_client(a.client_id) or public.can_operate_warehouse(a.warehouse_id)) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if a.status <> 'ADVISED' then raise exception 'Only an advice that has not arrived can be cancelled' using errcode = 'WMS03'; end if;
  update public.inward_advices set status = 'CANCELLED', updated_at = now() where id = a.id;
end $$;

-- the lorry is here: the gate entry (with its goods lines) is created from the advice; staff can still correct it before receiving
create or replace function public.mark_advice_arrived(p_advice_id uuid, p_lorry text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare a public.inward_advices; g uuid; lorry text; l public.inward_advice_lines;
begin
  select * into a from public.inward_advices where id = p_advice_id for update;
  if a.id is null then raise exception 'Not found' using errcode = 'P0002'; end if;
  if not public.can_operate_warehouse(a.warehouse_id) then raise exception 'Not allowed' using errcode = 'WMS03'; end if;
  if a.status <> 'ADVISED' then raise exception 'This advice is already %', lower(a.status) using errcode = 'WMS03'; end if;
  lorry := coalesce(nullif(upper(regexp_replace(coalesce(p_lorry, ''), '[^A-Za-z0-9]', '', 'g')), ''), a.lorry_number);
  if lorry is null or lorry !~ '^[A-Z0-9]{4,12}$' then raise exception 'Enter the lorry number' using errcode = 'WMS08'; end if;
  insert into public.gate_entries (warehouse_id, direction, client_id, company_id, lorry_number, driver_name, driver_phone)
  values (a.warehouse_id, 'INWARD', a.client_id, a.company_id, lorry, a.driver_name, a.driver_phone) returning id into g;
  for l in select * from public.inward_advice_lines where advice_id = a.id order by line_no loop
    insert into public.gate_entry_lines (gate_entry_id, warehouse_id, client_id, line_no, item_name, sku, batch_no, expiry_date, packages, unit, declared_qty, storage_type, required_temp_c)
    values (g, a.warehouse_id, a.client_id, l.line_no, l.item_name, l.sku, l.batch_no, l.expiry_date, l.packages, l.unit, l.quantity, l.storage_type, l.required_temp_c);
  end loop;
  update public.inward_advices set status = 'ARRIVED', gate_entry_id = g, lorry_number = lorry, updated_at = now() where id = a.id;
  return g;
end $$;

alter table public.inward_advices enable row level security;
alter table public.inward_advice_lines enable row level security;
create policy advices_select on public.inward_advices for select to authenticated
  using ((select public.is_admin()) or warehouse_id = any (((select public.readable_warehouse_ids())::uuid[])) or client_id = (select public.current_client_id()));
create policy advice_lines_select on public.inward_advice_lines for select to authenticated using (exists (select 1 from public.inward_advices a where a.id = advice_id));
revoke all on public.inward_advices, public.inward_advice_lines from anon;
revoke insert, update, delete on public.inward_advices, public.inward_advice_lines from authenticated;
create trigger audit_row_change after insert or update or delete on public.inward_advices for each row execute function public.audit_row_change();
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000012_advice_on_dashboard.sql
-- Advised consignments due today also show in the manager's "expected today" list.
do $$
declare def text := pg_get_functiondef('public.manager_dashboard(uuid)'::regprocedure);
begin
  if position('inward_advices' in def) = 0 then
    def := replace(def, 'union all select jsonb_build_object(''kind'', ''OUTWARD''',
      'union all select jsonb_build_object(''kind'', ''INWARD'', ''when'', a.expected_date, ''client'', c2.company_name, ''ref'', a.advice_no) from public.inward_advices a join public.clients c2 on c2.id = a.client_id where a.warehouse_id = p_warehouse_id and a.status = ''ADVISED'' and a.expected_date = today union all select jsonb_build_object(''kind'', ''OUTWARD''');
    execute def;
  end if;
end $$;

-- >>> 20261119000013_quick_bill.sql
-- One-step billing at the counter (administrator): invoice everything for this client and warehouse that is not invoiced yet, up to yesterday
-- (the existing rule: only finished days are billed, so today's rent and today's loading labour go on the next invoice), then issue it.
create or replace function public.quick_bill(p_client_id uuid, p_warehouse_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_from date; v_to date := public.today_ist() - 1; v_id uuid; v_no text; v_total bigint;
begin
  if not public.is_admin() then raise exception 'Only an administrator can bill' using errcode = '42501'; end if;
  select max(i.period_to) + 1 into v_from from public.invoices i where i.client_id = p_client_id and i.warehouse_id = p_warehouse_id and i.status <> 'CANCELLED';
  if v_from is null then
    select least(
      (select min(a.start_date) from public.slot_allocations a where a.client_id = p_client_id and a.warehouse_id = p_warehouse_id and not a.cancelled),
      (select min((l.created_at at time zone 'Asia/Kolkata')::date) from public.labour_entries l where l.client_id = p_client_id and l.warehouse_id = p_warehouse_id and not l.cancelled)) into v_from;
  end if;
  if v_from is null or v_from > v_to then raise exception 'Nothing to bill yet: everything up to yesterday is already invoiced. Today''s charges go on the next invoice.' using errcode = 'WMS20'; end if;
  v_id := public.generate_invoice_draft(p_client_id, p_warehouse_id, v_from, v_to);
  v_no := public.issue_invoice(v_id);
  select grand_total_paise - paid_paise - credit_paise into v_total from public.invoices where id = v_id;
  return jsonb_build_object('invoice_id', v_id, 'invoice_no', v_no, 'due_paise', v_total, 'period_from', v_from, 'period_to', v_to);
end $$;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000014_drop_duplicate_indexes.sql
drop index if exists public.audit_logs_changed_idx;
drop index if exists public.employee_private_id_uq;

-- >>> 20261119000015_bill_today.sql
-- Immediate billing: today can be billed and counts as a full day, including slots that were emptied by a dispatch today.
-- Today's occupancy snapshot is provisional (no occupancy_runs row), so it is recomputed until the day is invoiced; invoiced days never change.
do $$
declare def text; r record; hits int := 0;
begin
  for r in select p.oid, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('snapshot_occupancy', 'snapshot_occupancy_backfill', 'generate_invoice_draft') loop
    def := pg_get_functiondef(r.oid);
    if r.proname = 'snapshot_occupancy' then
      def := replace(def, 'if p_date >= public.today_ist() then', 'if p_date > public.today_ist() then');
      def := replace(def, 'public.alloc_counts_on(a.start_date, a.end_date, p_date)', '(public.alloc_counts_on(a.start_date, a.end_date, p_date) or (p_date = public.today_ist() and a.end_date = p_date))');
      def := replace(def, 'insert into public.occupancy_runs (occ_date, row_count) values (p_date, v_n)
  on conflict (occ_date) do update set run_at = now(), row_count = excluded.row_count;',
        'if p_date < public.today_ist() then
    insert into public.occupancy_runs (occ_date, row_count) values (p_date, v_n)
    on conflict (occ_date) do update set run_at = now(), row_count = excluded.row_count;
  end if;');
    elsif r.proname = 'snapshot_occupancy_backfill' then
      def := replace(def, 'least(coalesce(p_to, public.today_ist() - 1), public.today_ist() - 1)', 'least(coalesce(p_to, public.today_ist() - 1), public.today_ist())');
    else
      def := replace(def, 'if p_to >= public.today_ist() then', 'if p_to > public.today_ist() then');
      def := replace(def, 'Only finished days can be billed: the period must end on or before %'', public.today_ist() - 1', 'The period cannot end in the future: the last day you can bill is %'', public.today_ist()');
    end if;
    execute def; hits := hits + 1;
  end loop;
  if hits <> 3 then raise exception 'expected to update 3 functions, updated %', hits; end if;
end $$;

create or replace function public.quick_bill(p_client_id uuid, p_warehouse_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_from date; v_to date := public.today_ist(); v_id uuid; v_no text; v_total bigint;
begin
  if not public.is_admin() then raise exception 'Only an administrator can bill' using errcode = '42501'; end if;
  select max(i.period_to) + 1 into v_from from public.invoices i where i.client_id = p_client_id and i.warehouse_id = p_warehouse_id and i.status <> 'CANCELLED';
  if v_from is null then
    select least(
      (select min(a.start_date) from public.slot_allocations a where a.client_id = p_client_id and a.warehouse_id = p_warehouse_id and not a.cancelled),
      (select min((l.created_at at time zone 'Asia/Kolkata')::date) from public.labour_entries l where l.client_id = p_client_id and l.warehouse_id = p_warehouse_id and not l.cancelled)) into v_from;
  end if;
  if v_from is null or v_from > v_to then raise exception 'Nothing to bill: everything up to today is already invoiced.' using errcode = 'WMS20'; end if;
  v_id := public.generate_invoice_draft(p_client_id, p_warehouse_id, v_from, v_to);
  v_no := public.issue_invoice(v_id);
  select grand_total_paise - paid_paise - credit_paise into v_total from public.invoices where id = v_id;
  return jsonb_build_object('invoice_id', v_id, 'invoice_no', v_no, 'due_paise', v_total, 'period_from', v_from, 'period_to', v_to);
end $$;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000016_change_login_role.sql
-- Promote a staff member to warehouse manager (or back). Changing the "job" on the staff page only changed a label before:
-- the login role and the warehouse assignment stayed the same, so nothing changed for the person. This does the whole change.
create or replace function public.change_login_role(p_user_id uuid, p_new_role public.app_role, p_warehouse_id uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare p public.profiles; wh uuid;
begin
  if not public.is_admin() then raise exception 'Only an administrator can change a login role' using errcode = 'WMS03'; end if;
  if p_new_role not in ('STAFF', 'WAREHOUSE_MANAGER') then raise exception 'Only staff and manager roles can be switched here' using errcode = 'WMS08'; end if;
  select * into p from public.profiles where id = p_user_id and deleted_at is null for update;
  if p.id is null then raise exception 'User not found' using errcode = 'P0002'; end if;
  if p.role not in ('STAFF', 'WAREHOUSE_MANAGER') then raise exception 'This login cannot be switched to staff or manager' using errcode = 'WMS08'; end if;
  if p.id = auth.uid() then raise exception 'You cannot change your own role' using errcode = 'WMS51'; end if;
  wh := coalesce(p_warehouse_id, p.warehouse_id, (select warehouse_id from public.warehouse_managers where user_id = p.id and deleted_at is null limit 1));
  if wh is null then raise exception 'Choose a warehouse' using errcode = 'WMS08'; end if;
  if p_new_role = 'WAREHOUSE_MANAGER' then
    update public.profiles set role = 'WAREHOUSE_MANAGER', warehouse_id = null where id = p.id;
    insert into public.warehouse_managers (warehouse_id, user_id) values (wh, p.id) on conflict (warehouse_id, user_id) where deleted_at is null do nothing;
    update public.employees set job_role = 'MANAGER', warehouse_id = wh where user_id = p.id;
  else
    update public.warehouse_managers set deleted_at = now() where user_id = p.id and deleted_at is null;
    update public.profiles set role = 'STAFF', warehouse_id = wh where id = p.id;
    update public.employees set job_role = case when job_role = 'MANAGER' then 'LOADER'::public.job_role else job_role end, warehouse_id = wh where user_id = p.id;
  end if;
end $$;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261119000017_client_warehouses.sql
-- Managers and staff see only the clients that belong to their warehouse. A client "belongs" to a warehouse when it has been linked:
-- automatically (a gate entry, booking, contract, advice or dispatch there; or it was added there), or by the administrator.
create table public.client_warehouses (
  client_id uuid not null references public.clients(id),
  warehouse_id uuid not null references public.warehouses(id),
  created_at timestamptz not null default now(),
  primary key (client_id, warehouse_id)
);
create index client_warehouses_wh_idx on public.client_warehouses (warehouse_id);

-- link what already exists
insert into public.client_warehouses (client_id, warehouse_id)
select distinct client_id, warehouse_id from (
  select client_id, warehouse_id from public.contracts where deleted_at is null
  union select client_id, warehouse_id from public.gate_entries
  union select client_id, warehouse_id from public.space_bookings
  union select client_id, warehouse_id from public.stock_items
  union select client_id, warehouse_id from public.inward_receipts
  union select client_id, warehouse_id from public.dispatch_requests
  union select client_id, warehouse_id from public.slot_allocations
  union select client_id, warehouse_id from public.inward_advices) x
on conflict do nothing;
-- a business with a single warehouse: every client belongs to it
insert into public.client_warehouses (client_id, warehouse_id)
select c.id, w.id from public.clients c cross join (select id from public.warehouses where is_active and deleted_at is null) w
where (select count(*) from public.warehouses where is_active and deleted_at is null) = 1 and c.deleted_at is null
on conflict do nothing;

create or replace function public.link_client_warehouse() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.client_id is not null and new.warehouse_id is not null then
    insert into public.client_warehouses (client_id, warehouse_id) values (new.client_id, new.warehouse_id) on conflict do nothing;
  end if;
  return null;
end $$;
do $$ declare t text; begin
  foreach t in array array['contracts', 'gate_entries', 'space_bookings', 'dispatch_requests', 'inward_advices'] loop
    execute format('create trigger link_client_warehouse after insert on public.%I for each row execute function public.link_client_warehouse()', t);
  end loop;
end $$;

-- a new client is linked to the warehouse of the manager/staff who added it (or to the only warehouse, if there is just one)
create or replace function public.link_new_client() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if public.current_app_role() in ('WAREHOUSE_MANAGER', 'STAFF') then
    insert into public.client_warehouses (client_id, warehouse_id) select new.id, w from unnest(public.readable_warehouse_ids()) w on conflict do nothing;
  end if;
  insert into public.client_warehouses (client_id, warehouse_id)
  select new.id, w.id from public.warehouses w
  where w.is_active and w.deleted_at is null and (select count(*) from public.warehouses where is_active and deleted_at is null) = 1
  on conflict do nothing;
  return null;
end $$;
create trigger link_new_client after insert on public.clients for each row execute function public.link_new_client();

create or replace function public.set_client_warehouses(p_client_id uuid, p_warehouse_ids uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Only an administrator can assign warehouses to a client' using errcode = 'WMS03'; end if;
  delete from public.client_warehouses where client_id = p_client_id and not (warehouse_id = any (coalesce(p_warehouse_ids, '{}')));
  insert into public.client_warehouses (client_id, warehouse_id) select p_client_id, w from unnest(coalesce(p_warehouse_ids, '{}')) w on conflict do nothing;
end $$;

-- who may see a client
create or replace function public.can_see_client(p_client_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_admin() or public.is_accountant()
      or public.is_my_client(p_client_id)
      or (public.current_app_role() in ('WAREHOUSE_MANAGER', 'STAFF')
          and exists (select 1 from public.client_warehouses cw where cw.client_id = p_client_id and cw.warehouse_id = any (public.readable_warehouse_ids())))
$$;

alter table public.client_warehouses enable row level security;
create policy client_warehouses_select on public.client_warehouses for select to authenticated
  using ((select public.is_admin()) or warehouse_id = any (((select public.readable_warehouse_ids())::uuid[])));
revoke all on public.client_warehouses from anon;
revoke insert, update, delete on public.client_warehouses from authenticated;
revoke execute on all functions in schema public from anon, public;

-- >>> 20261123000001_rename_brigade_to_pallet.sql
-- "Brigade" is now called "Pallet" in the app. Only the default type's display name changes; table and column names stay as they are.
update public.brigade_types set name = 'Standard Pallet' where name = 'Standard Brigade';

