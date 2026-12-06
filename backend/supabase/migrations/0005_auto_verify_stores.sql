-- 0005 · Approve new stores automatically, for now
--
-- There is no admin dashboard connected yet, so a store left at 'pending' can
-- never be approved by anyone and the seller is stuck. Until review exists, a
-- new store is verified the moment it is created.
--
-- A setting rather than a change to the table's default, so switching review
-- back on is one row and not a migration.

insert into settings (key, value, description) values
  ('stores.auto_verify', 'true'::jsonb,
   'When true a new store is verified on creation, because no one is reviewing
    them yet. Set to false the day staff can approve stores.')
on conflict (key) do update set value = excluded.value, description = excluded.description;

create or replace function auto_verify_store() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select (value #>> '{}')::boolean from settings where key = 'stores.auto_verify'), false) then
    update stores set status = 'verified' where id = new.id and status = 'pending';
  end if;
  return new;
end $$;

create trigger auto_verify_store after insert on stores
  for each row execute function auto_verify_store();

comment on function auto_verify_store is
  'Temporary. Every store that signs up today is trading with no identity check
   behind it, so treat CAC numbers and bank details on these stores as
   unverified claims until someone has actually looked at them.';
