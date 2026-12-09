insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-photos', 'profile-photos', false, 5242880, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Profile photo owner can view" on storage.objects;
create policy "Profile photo owner can view"
on storage.objects for select to authenticated
using (
  bucket_id = 'profile-photos'
  and (
    name = auth.uid()::text || '/avatar'
    or name ~ ('^' || auth.uid()::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](png|jpg|webp)$')
  )
);

drop policy if exists "Profile photo owner can upload" on storage.objects;
create policy "Profile photo owner can upload"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'profile-photos'
  and (
    name = auth.uid()::text || '/avatar'
    or name ~ ('^' || auth.uid()::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](png|jpg|webp)$')
  )
);

drop policy if exists "Profile photo owner can update" on storage.objects;
create policy "Profile photo owner can update"
on storage.objects for update to authenticated
using (
  bucket_id = 'profile-photos'
  and (
    name = auth.uid()::text || '/avatar'
    or name ~ ('^' || auth.uid()::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](png|jpg|webp)$')
  )
)
with check (
  bucket_id = 'profile-photos'
  and (
    name = auth.uid()::text || '/avatar'
    or name ~ ('^' || auth.uid()::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](png|jpg|webp)$')
  )
);

drop policy if exists "Profile photo owner can delete" on storage.objects;
create policy "Profile photo owner can delete"
on storage.objects for delete to authenticated
using (
  bucket_id = 'profile-photos'
  and (
    name = auth.uid()::text || '/avatar'
    or name ~ ('^' || auth.uid()::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](png|jpg|webp)$')
  )
);
