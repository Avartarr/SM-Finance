-- Run once in the Supabase SQL Editor before deploying the matching app code.
-- Direct debit details become effective-dated: a version applies from its month
-- until another version replaces it, without rewriting earlier months.

create table if not exists public.direct_debit_versions (
  id uuid primary key default gen_random_uuid(),
  month_id uuid not null references public.months(id) on delete restrict,
  direct_debit_id uuid not null references public.direct_debits(id) on delete restrict,
  name text not null check (length(trim(name)) > 0),
  amount numeric(12,2) not null check (amount >= 0),
  category text not null,
  is_available boolean not null default true,
  created_by uuid references auth.users(id) default auth.uid(),
  updated_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (month_id, direct_debit_id)
);

create index if not exists debit_versions_month_id_idx
on public.direct_debit_versions(month_id);

create index if not exists debit_versions_debit_id_idx
on public.direct_debit_versions(direct_debit_id);

-- Give each existing debit an initial version in the month closest to when it
-- was created. If that date predates the records, use the earliest saved month.
insert into public.direct_debit_versions (
  month_id,
  direct_debit_id,
  name,
  amount,
  category,
  is_available,
  created_by,
  updated_by,
  created_at,
  updated_at
)
select
  coalesce(created_month.id, first_month.id),
  debit.id,
  debit.name,
  debit.amount,
  debit.category,
  true,
  debit.created_by,
  debit.updated_by,
  debit.created_at,
  debit.updated_at
from public.direct_debits debit
cross join lateral (
  select month.id
  from public.months month
  order by month.month_start asc
  limit 1
) first_month
left join lateral (
  select month.id
  from public.months month
  where month.month_start <= date_trunc('month', debit.created_at)::date
  order by month.month_start desc
  limit 1
) created_month on true
where not exists (
  select 1
  from public.direct_debit_versions version
  where version.direct_debit_id = debit.id
);

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  if tg_table_name in ('budgets', 'direct_debits', 'direct_debit_month_statuses', 'direct_debit_versions', 'credit_card_totals') then
    new.updated_by = auth.uid();
  end if;
  return new;
end;
$$;

drop trigger if exists touch_direct_debit_versions_updated_at on public.direct_debit_versions;
create trigger touch_direct_debit_versions_updated_at
before update on public.direct_debit_versions
for each row execute function public.touch_updated_at();

drop trigger if exists lock_debit_versions_when_month_closed on public.direct_debit_versions;
create trigger lock_debit_versions_when_month_closed
before insert or update or delete on public.direct_debit_versions
for each row execute function public.prevent_closed_month_changes();

drop trigger if exists audit_direct_debit_versions on public.direct_debit_versions;
create trigger audit_direct_debit_versions
after insert or update or delete on public.direct_debit_versions
for each row execute function public.audit_finance_change();

alter table public.direct_debit_versions enable row level security;

drop policy if exists "authorized users read debit versions" on public.direct_debit_versions;
create policy "authorized users read debit versions"
on public.direct_debit_versions for select
using (public.app_is_authorized());

drop policy if exists "authorized users insert debit versions" on public.direct_debit_versions;
create policy "authorized users insert debit versions"
on public.direct_debit_versions for insert
with check (public.app_is_authorized());

drop policy if exists "authorized users update debit versions" on public.direct_debit_versions;
create policy "authorized users update debit versions"
on public.direct_debit_versions for update
using (public.app_is_authorized())
with check (public.app_is_authorized());

drop policy if exists "authorized users delete debit versions" on public.direct_debit_versions;
create policy "authorized users delete debit versions"
on public.direct_debit_versions for delete
using (public.app_is_authorized());

alter table public.direct_debit_versions replica identity full;

do $$
begin
  begin
    alter publication supabase_realtime add table public.direct_debit_versions;
  exception
    when duplicate_object then null;
    when undefined_object then null;
  end;
end $$;
