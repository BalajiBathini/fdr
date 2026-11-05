-- Run once in Supabase > SQL Editor
create extension if not exists pgcrypto;

create table public.categories(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  name text not null, created_at timestamptz default now(),
  unique(user_id, name));

create table public.people(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  name text not null, created_at timestamptz default now(),
  unique(user_id, name));

create table public.expenses(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  expense_date date not null default current_date,
  description text not null,
  amount numeric(12,2) not null check(amount > 0),
  category_id uuid references public.categories on delete set null,
  paid_for text not null check(paid_for in ('self','others','both')),
  payer_id uuid references public.people on delete set null,
  notes text, created_at timestamptz default now());

-- person_id NULL = my own share (never a receivable)
create table public.expense_allocations(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  expense_id uuid not null references public.expenses on delete cascade,
  person_id uuid references public.people on delete restrict,
  amount numeric(12,2) not null check(amount >= 0));

create table public.repayments(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  person_id uuid not null references public.people on delete cascade,
  amount numeric(12,2) not null check(amount > 0),
  direction text not null default 'received' check (direction in ('received', 'paid')),
  paid_on date not null default current_date,
  note text, created_at timestamptz default now());

create index on public.expenses(user_id, expense_date desc);
create index on public.expenses(payer_id);
create index on public.expense_allocations(expense_id);
create index on public.expense_allocations(person_id);
create index on public.repayments(person_id);

-- Row Level Security: only the owner sees/changes rows
do $$ declare t text; begin
  foreach t in array array['categories','people','expenses','expense_allocations','repayments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy "own rows" on public.%I for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
  end loop; end $$;

-- Atomic insert: expense + allocations in one transaction (SECURITY INVOKER keeps RLS active)
drop function if exists public.add_expense(date, text, numeric, uuid, text, text, jsonb);

create or replace function public.add_expense(p_date date, p_desc text, p_amount numeric,
  p_cat uuid, p_for text, p_notes text, p_allocs jsonb, p_payer uuid default null)
returns uuid language plpgsql security invoker as $$
declare eid uuid; a jsonb; total numeric := 0;
begin
  for a in select * from jsonb_array_elements(p_allocs) loop
    total := total + (a->>'amount')::numeric; end loop;
  if abs(total - p_amount) > 0.01 then
    raise exception 'Allocations (%) must equal the expense amount (%)', total, p_amount; end if;
  insert into expenses(expense_date,description,amount,category_id,paid_for,notes,payer_id)
    values(p_date,p_desc,p_amount,p_cat,p_for,p_notes,p_payer) returning id into eid;
  for a in select * from jsonb_array_elements(p_allocs) loop
    insert into expense_allocations(expense_id,person_id,amount)
      values(eid, nullif(a->>'person_id','')::uuid, (a->>'amount')::numeric); end loop;
  return eid;
end $$;

/* =======================================================================
   MIGRATION FOR EXISTING DATABASES: Run this if your tables already exist!
   =======================================================================
   alter table public.expenses add column if not exists payer_id uuid references public.people on delete set null;
   alter table public.repayments add column if not exists direction text not null default 'received' check (direction in ('received', 'paid'));
   drop function if exists public.add_expense(date, text, numeric, uuid, text, text, jsonb);
   -- then re-run the add_expense function definition above.
*/
