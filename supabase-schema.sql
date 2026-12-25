create table if not exists public.entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  type text not null check (type in ('sale', 'expense', 'debt', 'repayment')),
  amount bigint not null check (amount > 0),
  entry_date date not null default (timezone('Africa/Lome', now()))::date,
  note text,
  customer text,
  payment text check (payment in ('cash', 'mobile')),
  debt_id uuid references public.entries(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint entries_fields_match_type check (
    (type = 'sale' and payment is not null and customer is null and debt_id is null)
    or (type = 'expense' and payment is not null and customer is null and debt_id is null)
    or (type = 'debt' and payment is null and customer is not null and btrim(customer) <> '' and debt_id is null)
    or (type = 'repayment' and payment is not null and customer is null and debt_id is not null)
  )
);

create index if not exists entries_user_date_idx
  on public.entries (user_id, entry_date desc, created_at desc);
create index if not exists entries_debt_id_idx
  on public.entries (debt_id)
  where type = 'repayment';

alter table public.entries enable row level security;

drop policy if exists "Users can read their own entries" on public.entries;
create policy "Users can read their own entries"
  on public.entries for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "Users can add their own entries" on public.entries;
create policy "Users can add their own entries"
  on public.entries for insert to authenticated
  with check (user_id = (select auth.uid()));

drop policy if exists "Users can delete their own entries" on public.entries;
create policy "Users can delete their own entries"
  on public.entries for delete to authenticated
  using (user_id = (select auth.uid()));

grant select, insert, delete on public.entries to authenticated;
revoke all on public.entries from anon;

create or replace function public.check_repayment()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  debt_owner uuid;
  debt_amount bigint;
  repaid_amount bigint;
begin
  if new.type <> 'repayment' then
    return new;
  end if;

  select user_id, amount
    into debt_owner, debt_amount
    from public.entries
    where id = new.debt_id and type = 'debt'
    for update;

  if debt_owner is null or debt_owner <> new.user_id then
    raise exception 'Cette dette ne vous appartient pas ou n’existe pas.';
  end if;

  select coalesce(sum(amount), 0)
    into repaid_amount
    from public.entries
    where type = 'repayment' and debt_id = new.debt_id;

  if new.amount > debt_amount - repaid_amount then
    raise exception 'Le remboursement dépasse le reste à payer.';
  end if;

  return new;
end;
$$;

drop trigger if exists entries_check_repayment on public.entries;
create trigger entries_check_repayment
  before insert on public.entries
  for each row execute function public.check_repayment();
