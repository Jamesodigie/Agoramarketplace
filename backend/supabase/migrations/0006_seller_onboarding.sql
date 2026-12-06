-- 0006 · Registered and unregistered sellers
--
-- Whether a seller has CAC registration is an attribute of the account, not a
-- branch in a signup form. Storing it here is what lets verification, upgrades
-- and different permissions arrive later without re-asking everyone.

create type seller_registration as enum ('unregistered', 'registered');

alter table stores
  add column registration seller_registration not null default 'unregistered',
  add column lga             text not null default '',
  add column business_email  text,
  add column contact_name    text not null default '',
  add column contact_role    text not null default '',
  add column category        text not null default '';

comment on column stores.registration is
  'Whether the seller has a CAC registration. A store can move from
   unregistered to registered later; it never moves back on its own.';
comment on column stores.cac_number is
  'Claimed, not verified. Nobody has checked this against the CAC register yet,
   so treat it as what the seller told us until someone has.';

-- A registered seller must actually have given a CAC number. An unregistered
-- one must not carry one, so the two states cannot quietly blur together.
alter table stores add constraint registration_matches_cac check (
  (registration = 'registered'   and cac_number is not null and length(trim(cac_number)) > 2)
  or
  (registration = 'unregistered' and (cac_number is null or length(trim(cac_number)) = 0))
);

-- Upgrading is the seller's own move, and only in one direction.
create or replace function upgrade_to_registered(
  p_cac text, p_business_type text, p_business_email text default null)
returns stores language plpgsql security definer set search_path = public as $$
declare s stores;
begin
  select * into s from stores where owner_id = auth.uid();
  if s is null then raise exception 'You do not have a shop yet'; end if;
  if length(trim(coalesce(p_cac, ''))) < 3 then
    raise exception 'Enter your CAC registration number';
  end if;
  update stores
     set registration  = 'registered',
         cac_number    = trim(p_cac),
         business_type = coalesce(nullif(trim(p_business_type), ''), business_type),
         business_email = coalesce(nullif(trim(p_business_email), ''), business_email),
         -- Back to pending: a claim to be a registered business is exactly the
         -- kind of thing a person should look at.
         status = case when status = 'verified' then 'pending'::verify_status else status end
   where id = s.id
   returning * into s;
  return s;
end $$;

-- Phone numbers belong to one account. Two sellers sharing one number is either
-- a mistake or someone opening a second shop to escape a bad record.
create unique index profiles_one_account_per_phone
  on profiles (phone) where phone is not null and phone <> '';
