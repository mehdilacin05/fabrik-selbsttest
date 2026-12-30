-- Erste Migration: eigenes Schema der App (nie public), Tabelle mit RLS im selben Skript.
create schema if not exists selbsttest;

grant usage on schema selbsttest to anon, authenticated, service_role;

create table selbsttest.notizen (
  id bigint generated always as identity primary key,
  owner_id uuid not null default auth.uid() references auth.users (id),
  text text not null check (length(text) between 1 and 500),
  angelegt_am timestamptz not null default now()
);

alter table selbsttest.notizen enable row level security;

create policy notizen_lesen on selbsttest.notizen
  for select to authenticated using (owner_id = (select auth.uid()));
create policy notizen_anlegen on selbsttest.notizen
  for insert to authenticated with check (owner_id = (select auth.uid()));

grant select, insert on selbsttest.notizen to authenticated;
grant all on selbsttest.notizen to service_role;

-- Für /health: antwortet die Datenbank in diesem Schema?
create function selbsttest.gesund() returns boolean
  language sql stable set search_path = '' as $$ select true $$;
grant execute on function selbsttest.gesund() to anon, authenticated, service_role;
