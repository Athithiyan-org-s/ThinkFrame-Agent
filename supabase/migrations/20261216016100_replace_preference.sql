begin;
-- Existing citations must never resolve to a different text under the same ID.
create function public.replace_preference(p_workspace uuid,p_memory uuid,p_content text,
    p_visibility text,p_expires timestamptz)
returns uuid language plpgsql security invoker set search_path='' as $$
declare original private.knowledge_memories%rowtype; replacement uuid;
begin
    delete from private.knowledge_memories
    where workspace_id=p_workspace and id=p_memory and author_id=auth.uid()
        and visibility=p_visibility and expires_at=p_expires and expires_at>clock_timestamp()
        and content<>p_content and length(btrim(p_content)) between 1 and 1024
    returning * into original;
    if not found then raise exception 'Memory changed or unavailable' using errcode='23505'; end if;
    insert into private.knowledge_memories(workspace_id,content,visibility,expires_at)
    values(p_workspace,p_content,original.visibility,original.expires_at) returning id into replacement;
    return replacement;
end;
$$;
revoke all on function public.replace_preference(uuid,uuid,text,text,timestamptz) from public,anon,service_role;
grant execute on function public.replace_preference(uuid,uuid,text,text,timestamptz) to authenticated;
commit;
