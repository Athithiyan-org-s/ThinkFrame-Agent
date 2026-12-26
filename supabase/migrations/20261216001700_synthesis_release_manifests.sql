-- A retained release is addressed by the existing route decision. Never
-- publish a private answer or extend its lifetime by copying the text.
alter table private.route_decisions add column synthesis_manifest jsonb;

create function private.lock_synthesis_manifest() returns trigger
language plpgsql set search_path='' as $$
begin
 if old.synthesis_manifest is not null and old.synthesis_manifest is distinct from new.synthesis_manifest then
   raise exception 'Synthesis receipt is immutable' using errcode='23505';
 end if;
 return new;
end $$;
revoke all on function private.lock_synthesis_manifest() from public,anon,authenticated,service_role;
create trigger lock_synthesis_manifest before update of synthesis_manifest on private.route_decisions
 for each row execute function private.lock_synthesis_manifest();

create function private.register_synthesis_release() returns trigger
language plpgsql security definer set search_path='' as $$
declare t private.route_roots%rowtype; d private.route_decisions%rowtype;
 p private.local_prompt_reservations%rowtype; evidence jsonb; part jsonb; manifest jsonb;
begin
 select r.* into t from private.route_legs l join private.route_roots r on r.root_id=l.root_id
   where l.id=new.id and l.graph_node=private.graph_final_node_id(r.graph_plan);
 if not found then return null; end if;
 select * into strict d from private.route_decisions where id=new.id;
 if d.graph_operation_review->>'schema' is distinct from 'thinkframe.graph-model-review.v1' then return null; end if;
 select * into p from private.local_prompt_reservations where run_id=new.id and node='answer'
   and root_id=t.root_id and dispatch_state='settled' and admission_grant_digest=d.graph_authorization_digest
   and input_tokens=(new.result->>'prompt_tokens')::integer
   and actual_output_tokens=(new.result->>'completion_tokens')::integer
   and prompt_digest=d.graph_operation_review#>>'{execution,prompt_measurement,prompt_digest}';
 if not found or d.graph_operation_review->>'graph_digest' is distinct from t.graph_digest then return null; end if;
 part:=private.synthesis_part(new.workspace_id,new.actor_id,t.root_id,private.graph_final_node_id(t.graph_plan));
 if part is null or part->>'job_id' is distinct from new.id::text then return null; end if;
 select jsonb_agg(s-'excerpt' order by i) into evidence
   from jsonb_array_elements(d.graph_operation_review->'sources') with ordinality x(s,i);
 manifest:=(part-'text')||jsonb_build_object('root_id',t.root_id,'graph_digest',t.graph_digest,
   'revision',t.graph_revision,'authorization_digest',d.graph_authorization_digest,
   'prompt_digest',p.prompt_digest,'route_digest',p.route_digest,'profile_digest',p.profile_digest,
   'output_limit',p.output_tokens,'settled_at',p.settled_at,'sources',evidence,
   'registered_at',clock_timestamp());
 update private.route_decisions set synthesis_manifest=manifest where id=new.id and synthesis_manifest is null;
 if found then
   perform private.record_graph_audit_event(new.workspace_id,new.actor_id,'graph.synthesis_released',
     jsonb_build_object('root_id',t.root_id,'graph_revision',t.graph_revision,'graph_digest',t.graph_digest,
       'node',part->>'node','request_id',new.id,'state',part->>'finish_reason',
       'manifest_digest',private.graph_model_payload_digest(manifest)));
 end if;
 return null;
end $$;
revoke all on function private.register_synthesis_release() from public,anon,authenticated,service_role;
create constraint trigger register_synthesis_release after update on private.durable_jobs
 deferrable initially deferred for each row when
 (new.kind='local_chat' and old.state is distinct from new.state and new.state='succeeded')
 execute function private.register_synthesis_release();

alter function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
 rename to review_graph_before_release_manifest;
create function private.review_route_graph_before_audit(
 p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; part jsonb; manifest jsonb; parts jsonb:='[]'; missing jsonb:='[]';
 answer text:=''; source jsonb;
begin
 report:=private.review_graph_before_release_manifest(p_workspace,p_root,p_bind,p_digest);
 if report->>'state' is distinct from 'bound' or not (report ? 'synthesis_parts') then return report; end if;
 for part in select value from jsonb_array_elements(report->'synthesis_parts') loop
   select d.synthesis_manifest into manifest from private.route_decisions d
    where d.id=(part->>'job_id')::uuid and d.synthesis_manifest->>'root_id'=p_root::text
      and d.synthesis_manifest->>'receipt_digest'=part->>'receipt_digest';
   if manifest is not null then
     part:=part||jsonb_build_object('manifest',manifest,'manifest_digest',private.graph_model_payload_digest(manifest));
   end if;
   parts:=parts||jsonb_build_array(part);
   answer:=answer||(part->>'text');
 end loop;
 report:=report||jsonb_build_object('synthesis_parts',parts);
 if report->>'objective_state'='completed' and manifest is not null then
   for source in select value from jsonb_array_elements(manifest->'sources') loop
     if position(lower(source->>'id') in lower(answer))=0 then
       missing:=missing||jsonb_build_array(source->>'id');
     end if;
   end loop;
   if missing<>'[]'::jsonb or manifest->>'finish_reason' is distinct from 'stop'
     or report->>'execution_history_erased'='true'
     or exists(select 1 from jsonb_array_elements(report->'nodes') n
       where n->>'state' not in ('released','skipped')) then
     report:=report||jsonb_build_object('objective_state','partially_completed','missing_citations',missing);
   end if;
 end if;
 return report;
end $$;
revoke all on function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
 from public,anon,authenticated,service_role;
