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
