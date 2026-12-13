-- PROJECT X PERCENT — balance storage for Supabase.
-- Run this file once in Supabase: SQL Editor -> New query -> paste -> Run.
--
-- The browser never reads or writes this table directly.
-- Only the `balance` Edge Function (service role key) touches it.

create table if not exists public.balances (
  firebase_uid text primary key,
  email text,
  balance_php numeric(14, 8) not null default 0 check (balance_php >= 0),
  total_points bigint not null default 0,
  updated_at timestamptz not null default now()
);

-- Row Level Security on with no policies = no browser access at all.
alter table public.balances enable row level security;

-- Extra columns added after the first release.
alter table public.balances add column if not exists last_seen_at timestamptz not null default now();
alter table public.balances add column if not exists email_verified boolean not null default false;
alter table public.balances add column if not exists welcome_bonus_paid boolean not null default false;

-- Puts an account on the admin list as soon as it signs in, verified or not.
-- It only records the account, so no money moves here.
create or replace function public.register_platform_user(
  p_uid text,
  p_email text,
  p_verified boolean default false
)
returns numeric
language plpgsql
security definer
set search_path = public
as $$
declare
  current_balance numeric;
  welcome_bonus constant numeric := 100;
begin
  insert into public.balances (firebase_uid, email, balance_php, total_points, email_verified, welcome_bonus_paid, last_seen_at, updated_at)
  values (p_uid, p_email, welcome_bonus, 0, coalesce(p_verified, false), true, now(), now())
  on conflict (firebase_uid) do update
    set balance_php = public.balances.balance_php
          + case when public.balances.welcome_bonus_paid then 0 else welcome_bonus end,
        welcome_bonus_paid = true,
        email = coalesce(excluded.email, public.balances.email),
        email_verified = public.balances.email_verified or excluded.email_verified,
        last_seen_at = now(),
        updated_at = now();

  select balance_php into current_balance
    from public.balances
    where firebase_uid = p_uid;

  return coalesce(current_balance, 0);
end;
$$;

revoke all on function public.register_platform_user(text, text, boolean) from public;
revoke all on function public.register_platform_user(text, text, boolean) from anon, authenticated;
grant execute on function public.register_platform_user(text, text, boolean) to service_role;

drop function if exists public.grant_welcome_bonus(text, text);

-- Every new account starts with this welcome bonus, and it is paid only once.
-- Change the amount in one place.
create or replace function public.grant_welcome_bonus(
  p_uid text,
  p_email text,
  p_verified boolean default true
)
returns numeric
language plpgsql
security definer
set search_path = public
as $$
declare
  current_balance numeric;
  welcome_bonus constant numeric := 100;
begin
  insert into public.balances (firebase_uid, email, balance_php, total_points, email_verified, welcome_bonus_paid, last_seen_at, updated_at)
  values (p_uid, p_email, welcome_bonus, 0, coalesce(p_verified, true), true, now(), now())
  on conflict (firebase_uid) do update
    set balance_php = public.balances.balance_php
          + case when public.balances.welcome_bonus_paid then 0 else welcome_bonus end,
        welcome_bonus_paid = true,
        email = coalesce(excluded.email, public.balances.email),
        email_verified = public.balances.email_verified or excluded.email_verified,
        last_seen_at = now(),
        updated_at = now();

  select balance_php into current_balance
    from public.balances
    where firebase_uid = p_uid;

  return coalesce(current_balance, 0);
end;
$$;

revoke all on function public.grant_welcome_bonus(text, text, boolean) from public;
revoke all on function public.grant_welcome_bonus(text, text, boolean) from anon, authenticated;
grant execute on function public.grant_welcome_bonus(text, text, boolean) to service_role;

-- Atomic add (no lost updates when two games finish together).
create or replace function public.credit_balance(
  p_uid text,
  p_email text,
  p_amount numeric,
  p_points integer
)
returns numeric
language plpgsql
security definer
set search_path = public
as $$
declare
  new_balance numeric;
begin
  insert into public.balances (firebase_uid, email, balance_php, total_points, updated_at)
  values (p_uid, p_email, greatest(p_amount, 0), greatest(p_points, 0), now())
  on conflict (firebase_uid) do update
    set balance_php = public.balances.balance_php + greatest(p_amount, 0),
        total_points = public.balances.total_points + greatest(p_points, 0),
        email = coalesce(excluded.email, public.balances.email),
        updated_at = now()
  returning balance_php into new_balance;

  return new_balance;
end;
$$;

-- Only the server (service role) may call this function.
revoke all on function public.credit_balance(text, text, numeric, integer) from public;
revoke all on function public.credit_balance(text, text, numeric, integer) from anon, authenticated;
grant execute on function public.credit_balance(text, text, numeric, integer) to service_role;

-- ============================================================================
-- Withdrawal requests
-- The browser sends a request through the `withdraw` Edge Function. The amount
-- is taken off the balance at once. An admin approves (pays out) or rejects
-- (money goes back) through the `admin` Edge Function.
-- ============================================================================

create table if not exists public.withdrawals (
  id uuid primary key default gen_random_uuid(),
  firebase_uid text not null,
  email text,
  amount_php numeric(14, 8) not null check (amount_php > 0),
  payment_method text not null check (payment_method in ('GCash', 'Maya', 'Bank Transfer')),
  account_number text not null,
  status text not null default 'Pending' check (status in ('Pending', 'Success', 'Rejected')),
  reference_number text,
  admin_note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

create index if not exists withdrawals_status_created_idx
  on public.withdrawals (status, created_at desc);
create index if not exists withdrawals_uid_created_idx
  on public.withdrawals (firebase_uid, created_at desc);

alter table public.withdrawals enable row level security;

-- Takes the amount off the balance and creates a Pending request, in one step.
create or replace function public.request_withdrawal(
  p_uid text,
  p_email text,
  p_amount numeric,
  p_method text,
  p_account text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  new_id uuid;
  new_balance numeric;
begin
  if p_amount is null or p_amount < 100 then
    raise exception 'minimum_withdrawal';
  end if;
  if p_method not in ('GCash', 'Maya', 'Bank Transfer') then
    raise exception 'invalid_method';
  end if;
  if p_account is null or length(trim(p_account)) < 5 then
    raise exception 'invalid_account';
  end if;

  update public.balances
    set balance_php = balance_php - p_amount,
        updated_at = now()
    where firebase_uid = p_uid
      and balance_php >= p_amount
    returning balance_php into new_balance;

  if new_balance is null then
    raise exception 'insufficient_balance';
  end if;

  insert into public.withdrawals (firebase_uid, email, amount_php, payment_method, account_number)
  values (p_uid, p_email, p_amount, p_method, trim(p_account))
  returning id into new_id;

  return new_id;
end;
$$;

-- Marks a request paid or rejected. A rejected amount goes back to the balance.
create or replace function public.review_withdrawal(
  p_id uuid,
  p_status text,
  p_reference text default null,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  req public.withdrawals%rowtype;
begin
  if p_status not in ('Success', 'Rejected') then
    raise exception 'invalid_status';
  end if;

  select * into req from public.withdrawals where id = p_id for update;
  if not found then
    raise exception 'not_found';
  end if;
  if req.status <> 'Pending' then
    raise exception 'already_reviewed';
  end if;

  if p_status = 'Rejected' then
    update public.balances
      set balance_php = balance_php + req.amount_php,
          updated_at = now()
      where firebase_uid = req.firebase_uid;
  end if;

  update public.withdrawals
    set status = p_status,
        reference_number = nullif(trim(coalesce(p_reference, '')), ''),
        admin_note = nullif(trim(coalesce(p_note, '')), ''),
        reviewed_at = now()
    where id = p_id;
end;
$$;

revoke all on function public.request_withdrawal(text, text, numeric, text, text) from public;
revoke all on function public.request_withdrawal(text, text, numeric, text, text) from anon, authenticated;
grant execute on function public.request_withdrawal(text, text, numeric, text, text) to service_role;

revoke all on function public.review_withdrawal(uuid, text, text, text) from public;
revoke all on function public.review_withdrawal(uuid, text, text, text) from anon, authenticated;
grant execute on function public.review_withdrawal(uuid, text, text, text) to service_role;

-- ============================================================================
-- Announcements and the player notification bell
-- The bell shows announcements from the admin panel plus the player's own
-- withdrawal status changes. notifications_read_at marks what the player
-- has already seen.
-- ============================================================================

create table if not exists public.announcements (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  message text not null,
  created_at timestamptz not null default now()
);

create index if not exists announcements_created_idx
  on public.announcements (created_at desc);

alter table public.announcements enable row level security;

alter table public.balances
  add column if not exists notifications_read_at timestamptz not null default now();
