-- Reserve exact, tokenizer-measured local prompts against the existing objective tree.
-- Reservations are immutable and never refunded after an uncertain inference attempt.
begin;

create table private.local_prompt_budgets(
  root_id uuid primary key references private.durable_jobs(id) on delete cascade,
  workspace_id uuid not null,
  actor_id uuid not null,
  input_limit integer not null check(input_limit between 1 and 65536),
  input_reserved integer not null default 0 check(input_reserved between 0 and input_limit),
  output_limit integer not null check(output_limit between 1 and 5120),
  output_reserved integer not null default 0 check(output_reserved between 0 and output_limit),
  created_at timestamptz not null default clock_timestamp()
);
create table private.local_prompt_reservations(
  run_id uuid not null references private.local_ai_runs(id) on delete cascade,
  node text not null check(node ~ '^(planner|answer|[a-z][a-z0-9_-]{0,23})$'),
  root_id uuid not null references private.local_prompt_budgets(root_id) on delete cascade,
  worker_id uuid not null,
  fence bigint not null check(fence>0),
  prompt_digest text not null check(prompt_digest ~ '^[a-f0-9]{64}$'),
  route_digest text not null check(route_digest ~ '^[a-f0-9]{64}$'),
  profile_digest text not null check(profile_digest ~ '^[a-f0-9]{64}$'),
  route jsonb not null,
  profile jsonb not null,
  input_tokens integer not null check(input_tokens between 1 and 4096),
  output_tokens integer not null check(output_tokens between 1 and 512),
  reserved_at timestamptz not null default clock_timestamp(),
  primary key(run_id,node)
);
alter table private.local_prompt_budgets enable row level security;
alter table private.local_prompt_budgets force row level security;
alter table private.local_prompt_reservations enable row level security;
alter table private.local_prompt_reservations force row level security;
revoke all on private.local_prompt_budgets,private.local_prompt_reservations
  from public,anon,authenticated,service_role;

create function public.reserve_local_prompt_tokens(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,
  p_input_tokens integer,p_output_tokens integer,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  r private.local_ai_runs%rowtype;
  j private.durable_jobs%rowtype;
  b private.local_prompt_budgets%rowtype;
  prior private.local_prompt_reservations%rowtype;
  root uuid;
  context_limit integer;
  v_input_limit integer;
  v_output_limit integer;
  route_digest text;
  profile_digest text;
  has_route_root boolean;
begin
  if p_id is null or p_worker is null or p_fence is null or p_fence<1
    or coalesce(p_node,'') !~ '^(planner|answer|[a-z][a-z0-9_-]{0,23})$'
    or coalesce(p_prompt_digest,'') !~ '^[a-f0-9]{64}$'
    or p_input_tokens is null or p_input_tokens not between 1 and 4096
    or p_output_tokens is null or p_output_tokens not between 1 and 512
    or jsonb_typeof(p_route) is distinct from 'object'
    or jsonb_typeof(p_profile) is distinct from 'object' then
    raise exception 'Invalid local prompt reservation' using errcode='22023';
  end if;

  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict j from private.durable_jobs
    where id=p_id and worker_id=p_worker and fence=p_fence
      and state='running' and lease_until>clock_timestamp()
      and deadline>clock_timestamp() and cancel_requested_at is null
    for update;
  select * into strict r from private.local_ai_runs where id=p_id for update;

  if p_route->>'mode' is distinct from 'registered'
    or r.model_route is distinct from p_route
    or r.context_binding is null
    or r.context_binding->'route' is distinct from p_route
    or r.context_binding->'profile' is distinct from p_profile
    or private.local_context_current(p_id,p_worker,p_fence) is not true
    or private.valid_loaded_profile(p_profile,p_route,
         (p_profile->>'effective')::integer,(p_profile->>'slots')::integer) is not true then
    raise exception 'Registered context binding changed' using errcode='42501';
  end if;

  context_limit:=(p_profile->>'effective')::integer;
  if p_input_tokens+p_output_tokens>context_limit then
    raise exception 'Exact prompt exceeds loaded context' using errcode='22023';
  end if;

  root:=coalesce((r.context_binding->>'root')::uuid,
    (select l.root_id from private.route_legs l where l.id=p_id),p_id);
  if root is distinct from p_id and not exists(
    select from private.route_legs l where l.id=p_id and l.root_id=root
  ) then
    raise exception 'Objective root binding changed' using errcode='42501';
  end if;

  select exists(select from private.route_roots where root_id=root) into has_route_root;
  if has_route_root then
    perform 1 from private.route_roots where root_id=root for update;
    -- The shared route tree has a fixed 5,120-token local-output ceiling.
    -- Its local_output_reserved column already tracks consumed output capacity;
    -- it is not the ceiling itself.
    v_output_limit:=5120;
    -- Four graph nodes, each with at most four local model calls, at the
    -- platform's bounded maximum context. This is an aggregate root budget,
    -- not a substitute for each loaded model's actual context.
    v_input_limit:=65536;
  else
    v_input_limit:=context_limit*4;
    v_output_limit:=r.max_output+coalesce((r.agent_policy->>'support_tokens')::integer,768);
  end if;
  if v_output_limit is null or v_output_limit not between 1 and 5120 then
    raise exception 'Local output allocation unavailable' using errcode='42501';
  end if;

  insert into private.local_prompt_budgets(root_id,workspace_id,actor_id,input_limit,output_limit)
    values(root,j.workspace_id,j.actor_id,v_input_limit,v_output_limit)
    on conflict(root_id) do nothing;
  select * into strict b from private.local_prompt_budgets where root_id=root for update;
  if (b.workspace_id,b.actor_id) is distinct from (j.workspace_id,j.actor_id) then
    raise exception 'Objective budget scope changed' using errcode='42501';
  end if;
  if has_route_root then
    update private.local_prompt_budgets
      set output_limit=greatest(private.local_prompt_budgets.output_limit,v_output_limit)
      where root_id=root returning * into b;
  elsif b.input_limit is distinct from v_input_limit or b.output_limit is distinct from v_output_limit then
    raise exception 'Objective budget profile changed' using errcode='23505';
  end if;

  route_digest:=encode(sha256(convert_to(p_route::text,'UTF8')),'hex');
  profile_digest:=encode(sha256(convert_to(p_profile::text,'UTF8')),'hex');
  select * into prior from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if found then
    -- A replacement worker/fence may adopt the exact same measured prompt.
    -- Preserve the original reservation identity and never charge it twice.
    -- Any changed payload, route, profile or token count is a new request and
    -- cannot reuse the original node reservation.
    if (prior.root_id,prior.prompt_digest,prior.route_digest,
        prior.profile_digest,prior.route,prior.profile,prior.input_tokens,prior.output_tokens)
      is distinct from
       (root,p_prompt_digest,route_digest,profile_digest,p_route,p_profile,
        p_input_tokens,p_output_tokens) then
      raise exception 'Prompt reservation replay changed' using errcode='23505';
    end if;
    return jsonb_build_object('root_id',root,'prompt_digest',prior.prompt_digest,
      'route_digest',prior.route_digest,'profile_digest',prior.profile_digest,
      'input_tokens',prior.input_tokens,'output_tokens',prior.output_tokens,
      'input_reserved',b.input_reserved,'output_reserved',b.output_reserved,
      'input_limit',b.input_limit,'output_limit',b.output_limit,
      'route',prior.route,'profile',prior.profile);
  end if;

  update private.local_prompt_budgets set
    input_reserved=input_reserved+p_input_tokens,
    output_reserved=output_reserved+p_output_tokens
    where root_id=root
      and input_reserved<=input_limit-p_input_tokens
      and output_reserved<=output_limit-p_output_tokens
    returning * into b;
  if not found then
    raise exception 'Shared local prompt budget exhausted' using errcode='42501';
  end if;

  insert into private.local_prompt_reservations(
    run_id,node,root_id,worker_id,fence,prompt_digest,route_digest,profile_digest,
    route,profile,input_tokens,output_tokens
  ) values (
    p_id,p_node,root,p_worker,p_fence,p_prompt_digest,route_digest,profile_digest,
    p_route,p_profile,p_input_tokens,p_output_tokens
  );
  return jsonb_build_object('root_id',root,'prompt_digest',p_prompt_digest,
    'route_digest',route_digest,'profile_digest',profile_digest,
    'input_tokens',p_input_tokens,'output_tokens',p_output_tokens,
    'input_reserved',b.input_reserved,'output_reserved',b.output_reserved,
    'input_limit',b.input_limit,'output_limit',b.output_limit,
    'route',p_route,'profile',p_profile);
end
$$;
revoke all on function public.reserve_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.reserve_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  to service_role;
commit;
