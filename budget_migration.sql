-- Run this once in Supabase > SQL Editor for an existing FDR database.
-- Safe to rerun: existing budget entries are preserved.

begin;

alter table public.expenses
  add column if not exists payment_method text not null default 'cash';

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.expenses'::regclass
      and conname = 'expenses_payment_method_check'
  ) then
    alter table public.expenses
      add constraint expenses_payment_method_check
      check (payment_method in ('cash', 'bank'));
  end if;
end
$$;

create table if not exists public.budget_entries(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  budget_date date not null default current_date,
  payment_method text not null check (payment_method in ('cash', 'bank')),
  amount numeric(12,2) not null check (amount > 0),
  note text,
  created_at timestamptz default now()
);

alter table public.budget_entries enable row level security;
drop policy if exists "own rows" on public.budget_entries;
create policy "own rows" on public.budget_entries
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

create index if not exists budget_entries_user_date_idx
  on public.budget_entries(user_id, budget_date desc);

drop function if exists public.add_expense(date, text, numeric, uuid, text, text, jsonb);
drop function if exists public.add_expense(date, text, numeric, uuid, text, text, jsonb, uuid);
drop function if exists public.add_expense(date, text, numeric, uuid, text, text, jsonb, uuid, text);

create function public.add_expense(
  p_date date,
  p_desc text,
  p_amount numeric,
  p_cat uuid,
  p_for text,
  p_notes text,
  p_allocs jsonb,
  p_payer uuid default null,
  p_payment_method text default 'cash'
)
returns uuid
language plpgsql
security invoker
as $$
declare
  eid uuid;
  a jsonb;
  total numeric := 0;
begin
  if p_payment_method is null or p_payment_method not in ('cash', 'bank') then
    raise exception 'Payment method must be cash or bank';
  end if;

  for a in select * from jsonb_array_elements(p_allocs) loop
    total := total + (a->>'amount')::numeric;
  end loop;

  if abs(total - p_amount) > 0.01 then
    raise exception 'Allocations (%) must equal the expense amount (%)', total, p_amount;
  end if;

  insert into public.expenses(
    expense_date, description, amount, category_id, paid_for, notes, payer_id, payment_method
  )
  values (p_date, p_desc, p_amount, p_cat, p_for, p_notes, p_payer, p_payment_method)
  returning id into eid;

  for a in select * from jsonb_array_elements(p_allocs) loop
    insert into public.expense_allocations(expense_id, person_id, amount)
    values (eid, nullif(a->>'person_id', '')::uuid, (a->>'amount')::numeric);
  end loop;

  return eid;
end
$$;

notify pgrst, 'reload schema';

commit;
