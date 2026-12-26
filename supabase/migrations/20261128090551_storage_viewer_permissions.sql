-- Viewers are read-only for private workspace file storage.
drop policy if exists workspace_files_insert_member_own_folder on storage.objects;
create policy workspace_files_insert_member_own_folder on storage.objects for insert to authenticated
with check (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and owner_id = (select auth.uid())::text
  and (select private.has_workspace_role((storage.foldername(name))[1]::uuid,array['owner','admin','manager','member']::text[]))
);
