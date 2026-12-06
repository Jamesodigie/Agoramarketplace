-- 0004 · What has to exist before a real person can sign up
--
-- Supabase creates a row in auth.users. Everything in this schema hangs off
-- `profiles`, so without this the first signup produces an account that cannot
-- own a store, place an order or open a ticket.

create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, phone, role)
  values (
    new.id,
    coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), ''),
    nullif(trim(new.raw_user_meta_data ->> 'phone'), ''),
    case when lower(coalesce(new.raw_user_meta_data ->> 'role', '')) = 'seller'
         then 'seller'::user_role else 'buyer'::user_role end
  )
  on conflict (id) do nothing;
  return new;
end $$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function handle_new_user();

-- 0001 froze everyone's role: the update policy required the new role to equal
-- the current one. Right for 'admin', wrong for everything else, because a
-- buyer who decides to open a shop could never become a seller.
drop policy if exists "update own profile" on profiles;

create policy "update own profile" on profiles for update
  using (id = auth.uid())
  with check (
    id = auth.uid()
    and role in ('buyer', 'seller')
    and (select p.role from profiles p where p.id = auth.uid()) <> 'admin'
  );

create policy "create own profile" on profiles for insert
  with check (id = auth.uid() and role in ('buyer', 'seller'));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-images', 'product-images', true, 5242880,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('store-logos', 'store-logos', true, 2097152,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

insert into storage.buckets (id, name, public, file_size_limit)
values ('kyc', 'kyc', false, 10485760)
on conflict (id) do nothing;

create policy "anyone reads product images" on storage.objects for select
  using (bucket_id in ('product-images', 'store-logos'));

create policy "owner writes own images" on storage.objects for insert
  with check (
    bucket_id in ('product-images', 'store-logos')
    and auth.uid() is not null
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "owner replaces own images" on storage.objects for update
  using (
    bucket_id in ('product-images', 'store-logos')
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "owner removes own images" on storage.objects for delete
  using (
    bucket_id in ('product-images', 'store-logos')
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "own kyc documents" on storage.objects for all
  using (
    bucket_id = 'kyc'
    and ((storage.foldername(name))[1] = auth.uid()::text or is_admin())
  );
