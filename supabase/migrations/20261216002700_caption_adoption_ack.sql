-- Verify an already committed adoption. Never readopt a regenerated candidate.
create function public.read_caption_adoption_ack(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
 p_expected_version integer,p_expected_sha256 text,p_decision_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare receipt jsonb;
begin
 perform private.caption_revisions_impl(p_workspace,p_job,'history',null,null,false);
 select entry into receipt from private.neural_caption_heads h,
    lateral jsonb_array_elements(h.regeneration_requests) entry
   where h.job_id=p_job and entry->>'request_id'=p_request_id::text
     and entry->>'candidate_job_id'=p_candidate::text and entry->>'decision_digest'=p_decision_digest
     and entry->>'expected_sha256'=p_expected_sha256 and (entry->>'revision')::integer=p_expected_version+1;
 if not found then raise exception 'No matching caption adoption' using errcode='40001'; end if;
 return private.caption_adoption_view(p_workspace,p_job,receipt);
end $$;
revoke all on function public.read_caption_adoption_ack(uuid,uuid,uuid,uuid,integer,text,text)
 from public,anon,authenticated,service_role;
grant execute on function public.read_caption_adoption_ack(uuid,uuid,uuid,uuid,integer,text,text) to authenticated;
