-- Phase 04: atomic profile/personal-workspace provisioning and audit trail.
create unique index if not exists workspaces_one_personal_workspace_per_user on public.workspaces(created_by) where kind='personal';
create table if not exists public.audit_events(id uuid primary key default gen_random_uuid(),actor_user_id uuid references auth.users(id) on delete set null,workspace_id uuid references public.workspaces(id) on delete set null deferrable initially deferred,event_type text not null,metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),created_at timestamptz not null default now());
create index if not exists audit_events_workspace_created_idx on public.audit_events(workspace_id,created_at desc);
alter table public.audit_events enable row level security; alter table public.audit_events force row level security;
revoke all on public.audit_events from anon,public; grant select on public.audit_events to authenticated;
drop policy if exists audit_events_read_admins on public.audit_events;
create policy audit_events_read_admins on public.audit_events for select to authenticated using(workspace_id is not null and private.has_workspace_role(workspace_id,array['owner','admin']::text[]));
create or replace function private.audit_membership_change() returns trigger language plpgsql security definer set search_path='' as $$
begin insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values((select auth.uid()),coalesce(new.workspace_id,old.workspace_id),case when tg_op='INSERT' then 'workspace.member.added' when tg_op='DELETE' then 'workspace.member.removed' else 'workspace.member.updated' end,jsonb_build_object('subject_user_id',coalesce(new.user_id,old.user_id),'role',coalesce(new.role,old.role),'status',coalesce(new.status,old.status),'operation',tg_op)); return coalesce(new,old); end; $$;
create trigger audit_membership_changes after insert or update or delete on public.workspace_members for each row execute function private.audit_membership_change();
create or replace function private.audit_invitation_change() returns trigger language plpgsql security definer set search_path='' as $$
begin insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values((select auth.uid()),coalesce(new.workspace_id,old.workspace_id),case when tg_op='INSERT' then 'workspace.invitation.created' else 'workspace.invitation.'||new.status end,jsonb_build_object('invitation_id',coalesce(new.id,old.id),'email',coalesce(new.invited_email,old.invited_email),'role',coalesce(new.role,old.role))); return coalesce(new,old); end; $$;
create trigger audit_invitation_changes after insert or update on public.invitations for each row execute function private.audit_invitation_change();
create or replace function private.create_profile_and_personal_workspace() returns trigger language plpgsql security definer set search_path='' as $$
declare v_name text:=nullif(trim(new.raw_user_meta_data->>'display_name'),'');
begin insert into public.profiles(user_id,display_name) values(new.id,v_name) on conflict(user_id) do nothing;
insert into public.workspaces(organization_id,name,kind,created_by) values(null,coalesce(v_name||'''s Workspace','Personal Workspace'),'personal',new.id) on conflict do nothing; return new; end; $$;
drop trigger if exists auth_user_profile_created on auth.users;
create trigger auth_user_profile_and_workspace_created after insert on auth.users for each row execute function private.create_profile_and_personal_workspace();
create or replace function public.create_organization_workspace(p_organization_name text,p_slug text,p_workspace_name text) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=(select auth.uid()); v_org uuid; v_workspace uuid;
begin if v_user is null then raise exception 'authentication required' using errcode='42501'; end if;
if length(trim(p_organization_name)) not between 1 and 160 or length(trim(p_workspace_name)) not between 1 and 160 or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(p_slug) not between 2 and 80 then raise exception 'invalid organization/workspace details' using errcode='22023'; end if;
insert into public.organizations(name,slug,created_by) values(trim(p_organization_name),p_slug,v_user) returning id into v_org;
insert into public.workspaces(organization_id,name,kind,created_by) values(v_org,trim(p_workspace_name),'organization',v_user) returning id into v_workspace;
insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values(v_user,v_workspace,'organization.created',jsonb_build_object('organization_id',v_org,'slug',p_slug)); return v_workspace; end; $$;
revoke all on function public.create_organization_workspace(text,text,text) from public,anon; grant execute on function public.create_organization_workspace(text,text,text) to authenticated;
create or replace function private.audit_workspace_creation() returns trigger language plpgsql security definer set search_path='' as $$ begin insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values(new.created_by,new.id,'workspace.created',jsonb_build_object('kind',new.kind,'name',new.name,'organization_id',new.organization_id)); return new; end; $$;
create trigger audit_workspace_created after insert on public.workspaces for each row execute function private.audit_workspace_creation();
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('profile-avatars','profile-avatars',false,2097152,array['image/png','image/jpeg','image/webp']) on conflict(id) do update set public=false,file_size_limit=2097152,allowed_mime_types=excluded.allowed_mime_types;
create policy profile_avatars_select_authenticated on storage.objects for select to authenticated using(bucket_id='profile-avatars' and (storage.foldername(name))[1]=(select auth.uid())::text);
create policy profile_avatars_insert_own on storage.objects for insert to authenticated with check(bucket_id='profile-avatars' and (storage.foldername(name))[1]=(select auth.uid())::text and owner_id=(select auth.uid())::text);
create policy profile_avatars_update_own on storage.objects for update to authenticated using(bucket_id='profile-avatars' and (storage.foldername(name))[1]=(select auth.uid())::text) with check(bucket_id='profile-avatars' and (storage.foldername(name))[1]=(select auth.uid())::text);
create policy profile_avatars_delete_own on storage.objects for delete to authenticated using(bucket_id='profile-avatars' and (storage.foldername(name))[1]=(select auth.uid())::text);

-- Trigger-only SECURITY DEFINER functions are not callable from the Data API.
revoke all on function private.audit_membership_change() from public,anon,authenticated;
revoke all on function private.audit_invitation_change() from public,anon,authenticated;
revoke all on function private.create_profile_and_personal_workspace() from public,anon,authenticated;
revoke all on function private.audit_workspace_creation() from public,anon,authenticated;

-- Additional audit coverage for account creation and profile edits (no secret values).
create or replace function private.audit_auth_signup() returns trigger language plpgsql security definer set search_path='' as $$
begin insert into public.audit_events(actor_user_id,event_type,metadata) values(new.id,'auth.signup',jsonb_build_object('email_confirmed',new.email_confirmed_at is not null)); return new; end; $$;
create trigger audit_auth_signup after insert on auth.users for each row execute function private.audit_auth_signup();
create or replace function private.audit_profile_change() returns trigger language plpgsql security definer set search_path='' as $$
begin insert into public.audit_events(actor_user_id,event_type,metadata) values(new.user_id,'profile.updated',jsonb_build_object('display_name_changed',new.display_name is distinct from old.display_name,'avatar_changed',new.avatar_path is distinct from old.avatar_path,'preferences_changed',new.preferences is distinct from old.preferences)); return new; end; $$;
create trigger audit_profile_changes after update on public.profiles for each row execute function private.audit_profile_change();
revoke all on function private.audit_auth_signup() from public,anon,authenticated;
revoke all on function private.audit_profile_change() from public,anon,authenticated;
