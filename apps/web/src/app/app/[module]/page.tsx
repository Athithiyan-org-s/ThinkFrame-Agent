import ChatStudio from '@/components/app-shell/chat-studio';
import RouteChooser from '@/components/app-shell/route-chooser';
import Link from 'next/link';
import IntegrationsWorkspace from '@/components/app-shell/integrations-workspace';
import ToolConsents from '@/components/app-shell/tool-consents';
import ApprovalWorkspace from '@/components/app-shell/approval-workspace';
import { approvalsAvailable } from '@/server/ai/python-approvals';
import WorkflowWorkspace from '@/components/app-shell/workflow-workspace';
import {
  workflowsAvailable,
  schedulesAvailable,
} from '@/server/ai/python-workflows';
import { cookies } from 'next/headers';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { offlineUiEnabled } from '@/server/ai/python-offline';
import { knowledgeMode } from '@/server/ai/python-knowledge';
import {
  geminiChatAvailable,
  geminiContextAvailable,
} from '@/server/ai/python-gemini-chat';
import GeminiContextWorkspace from '@/components/app-shell/gemini-context-workspace';
import GeminiWorkspace from '@/components/app-shell/gemini-workspace';
import GeminiAgentWorkspace from '@/components/app-shell/gemini-agent-workspace';
import { localMode } from '@/server/ai/python-local';
import LocalWorkspace from '@/components/app-shell/local-workspace';
import ProductivityWorkspace from '@/components/app-shell/productivity-workspace';
import { pythonModuleMembership } from '@/server/workspaces/python-active-workspace';
import KnowledgeWorkspace from '@/components/app-shell/knowledge-workspace';
import AgentWorkspace from '@/components/app-shell/agent-workspace';
import OfflineWorkspace from '@/components/app-shell/offline-workspace';
import { navigationItems } from '@/components/app-shell/routes';
import MarketplaceWorkspace from '@/components/app-shell/marketplace-workspace';
import { connectorHandoff, type ConnectorHandoff } from '@/lib/connectors';
import TrainingWorkspace from '@/components/app-shell/training-workspace';
import KnowledgeLifecyclePanel from '@/components/app-shell/knowledge-lifecycle-panel';

export default async function WorkspaceModule({
  params,
  searchParams,
}: {
  params: Promise<{ module: string }>;
  searchParams?: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { module } = await params;
  let handoff: ConnectorHandoff | null = null;
  let requestedWorkspace: string | undefined;
  if (module === 'integrations') {
    const query = searchParams ? await searchParams : {};
    if (query.workspace_id !== undefined) {
      if (typeof query.workspace_id !== 'string' || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(query.workspace_id))
        return <p role="alert">The requested connection workspace is invalid.</p>;
      requestedWorkspace = query.workspace_id;
    }
    if (query.connector !== undefined || query.intent !== undefined || query.actor_id !== undefined || query.revision !== undefined || query.credential_revision !== undefined) {
      const allowed = ['connector', 'intent', 'workspace_id', 'actor_id', 'revision', 'credential_revision'];
      if (Object.keys(query).some((key) => !allowed.includes(key) || typeof query[key] !== 'string')
          || typeof query.revision !== 'string' || !/^[0-9]{1,10}$/.test(query.revision)
          || query.credential_revision !== undefined && (typeof query.credential_revision !== 'string' || !/^[0-9]{1,10}$/.test(query.credential_revision)))
        return <p role="alert">The connection handoff is invalid. Return to the native connection view and read its current state.</p>;
      const parsed = connectorHandoff.safeParse({...query, revision: Number(query.revision),
        ...(query.credential_revision === undefined ? {} : {credential_revision: Number(query.credential_revision)})});
      if (!parsed.success) return <p role="alert">The connection handoff is incomplete.</p>;
      handoff = parsed.data;
    }
  }
  const marketplace = module === 'marketplace';
  const training = module === 'training';
  const mode = module === 'knowledge' ? knowledgeMode() : null;
  const knowledgeLifecycle = module === 'knowledge';
  const gemini =
    (module === 'chat' || module === 'compare') && geminiChatAvailable();
  const geminiAgent =
    ['agents', 'agent-teams', 'gemini-agents'].includes(module) &&
    geminiChatAvailable();
  const geminiContext = module === 'gemini-context' && geminiContextAvailable();
  const task =
    module === 'research' ||
    module === 'coding' ||
    module === 'documents' ||
    module === 'data' ||
    module === 'creative'
      ? module
      : null;
  const local =
    task || ['chat', 'agents', 'agent-teams', 'local-ai'].includes(module)
      ? localMode()
      : null;
  const workflow =
    (module === 'workflows' || module === 'media') && workflowsAvailable();
  const approvals = module === 'approvals' && approvalsAvailable();
  const connections = module === 'integrations' && {
    orcid: process.env.THINKFRAME_ORCID_ENABLED === 'true',
    github: process.env.THINKFRAME_GITHUB_PROFILE_ENABLED === 'true',
    local: Boolean(localMode()),
    gemini: process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true',
    workflows: workflowsAvailable(),
    approvals: approvalsAvailable(),
  };
  const integrations = connections;
  if (
    module === 'chat' || module === 'compare' ||
    marketplace ||
    training ||
    knowledgeLifecycle ||
    mode ||
    gemini ||
    geminiAgent ||
    geminiContext ||
    workflow ||
    approvals ||
    integrations ||
    local ||
    ((module === 'chat' || module === 'compare' || module === 'agents') &&
      offlineUiEnabled())
  ) {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
    } = await supabase.auth.getUser();
    if (!user?.email_confirmed_at) return null;
    if (handoff && handoff.actor_id !== user.id)
      return <p role="alert">This connection handoff belongs to a different account. Sign in with the account shown in the native application.</p>;
    const store = await cookies();
    const active = requestedWorkspace ?? store.get('active-workspace')?.value;
    const python = await pythonModuleMembership(supabase, user.id, active);
    const { member, error } =
      python ??
      (await (async () => {
        const { data: memberships, error } = await supabase
          .from('workspace_members')
          .select('workspace_id,role')
          .eq('user_id', user.id)
          .eq('status', 'active')
          .order('workspace_id');
        return {
          member:
            memberships?.find((m) => m.workspace_id === active) ??
            memberships?.[0] ??
            null,
          error: Boolean(error),
        };
      })());
    if (
      error ||
      !member ||
      (requestedWorkspace !== undefined && member.workspace_id !== requestedWorkspace) ||
      (member.role === 'viewer' && module !== 'knowledge' && !approvals)
    )
      return <p role="alert">An active writable workspace is required.</p>;
    const chooser = (localMode()?.durable || geminiChatAvailable()) && (
      <RouteChooser
        key={member.workspace_id + '-routes'}
        workspace={member.workspace_id}
      />
    );
    if (marketplace)
      return <MarketplaceWorkspace key={member.workspace_id} workspace={member.workspace_id} />;
    if (training)
      return <TrainingWorkspace key={member.workspace_id + user.id} workspace={member.workspace_id} actor={user.id}
        canStart={['owner', 'admin'].includes(member.role) && process.env.THINKFRAME_TRAINING_ENABLED === 'true'} />;
    if (knowledgeLifecycle && !mode)
      return <section className="app-page"><h2>Knowledge and memory</h2><p>New ingestion is disabled. Current source lifecycle and citation reads remain governed by backend membership and retention policy.</p>
        <KnowledgeLifecyclePanel key={member.workspace_id + user.id} workspace={member.workspace_id} actor={user.id} /></section>;
    if (integrations)
      return (
        <IntegrationsWorkspace
          {...connections}
          key={member.workspace_id}
          workspaceId={member.workspace_id}
          actorId={user.id}
          handoff={handoff}
        />
      );
    if (approvals)
      return (
        <>
        {process.env.THINKFRAME_RUST_TOOLS_ENABLED === 'true' && member.role !== 'viewer' &&
          <ToolConsents key={member.workspace_id + user.id} workspace={member.workspace_id} actor={user.id} role={member.role} />}
        <ApprovalWorkspace
          key={member.workspace_id}
          workspaceId={member.workspace_id}
          actorId={user.id}
          role={member.role}
        />
        </>
      );
    if (workflow)
      return (
        <WorkflowWorkspace
          speech={
            process.env.THINKFRAME_LOCAL_SPEECH === 'true' &&
            process.env.THINKFRAME_SPEECH_WORKSPACE === member.workspace_id
          }
          adaptiveSchedules={
            process.env.THINKFRAME_SCHEDULED_OBJECTIVES === 'true'
          }
          storage={process.env.THINKFRAME_MEDIA_STORAGE_ENABLED === 'true'}
          objectives={Boolean(localMode()?.durable)}
          key={member.workspace_id}
          workspaceId={member.workspace_id}
          schedules={module === 'workflows' && schedulesAvailable()}
          mediaOnly={module === 'media'}
        />
      );
    if (geminiContext)
      return (
        <GeminiContextWorkspace
          key={member.workspace_id}
          workspaceId={member.workspace_id}
        />
      );
    if (geminiAgent)
      return (
        <>
          {chooser}
          <GeminiWorkspace
            hybrid={process.env.THINKFRAME_HYBRID_RECOVERY === 'true'}
            localEvidence={Boolean(localMode()?.durable)}
            key={member.workspace_id + '-objectives'}
            workspaceId={member.workspace_id}
            compare={false}
          />
          <details>
            <summary>Existing staged plans</summary>
            <GeminiAgentWorkspace
              key={member.workspace_id}
              workspaceId={member.workspace_id}
            />
          </details>
          {geminiContextAvailable() && (
            <Link href="/app/gemini-context">
              Preview private context for an objective
            </Link>
          )}
          {local && <Link href="/app/local-ai">Open local AI separately</Link>}
        </>
      );
    if (module === 'chat' || module === 'compare') {
      const runtime = localMode();
      return <>
        <ChatStudio key={member.workspace_id + user.id + module} workspace={member.workspace_id}
          actor={user.id} stream={Boolean(runtime)} compare={module === 'compare'}
          vision={Boolean(runtime && process.env.THINKFRAME_LOCAL_VISION === 'true')} />
        {(gemini || runtime || offlineUiEnabled()) && <details>
          <summary>Advanced model and context controls</summary>
{gemini && (
        <>
          {chooser}
          <GeminiWorkspace
            hybrid={process.env.THINKFRAME_HYBRID_RECOVERY === 'true'}
            localEvidence={Boolean(localMode()?.durable)}
            key={member.workspace_id + module}
            workspaceId={member.workspace_id}
            compare={module === 'compare'}
          />
          {module === 'chat' && geminiContextAvailable() && (
            <Link href="/app/gemini-context">
              Preview private context for a new request
            </Link>
          )}
          {local && <Link href="/app/local-ai">Open local AI separately</Link>}
        </>
      )}

          {!gemini && chooser}
          {runtime && <LocalWorkspace workspaceId={member.workspace_id} mode="chat"
            durable={runtime.durable} semantic={runtime.semantic}
            vision={process.env.THINKFRAME_LOCAL_VISION === 'true'} />}
          {offlineUiEnabled() && <OfflineWorkspace workspaceId={member.workspace_id} compare={module === 'compare'} />}
        </details>}
      </>;
    }
    if (task && local)
      return (
        <>
          {chooser}
          <ProductivityWorkspace
            orcid={process.env.THINKFRAME_ORCID_ENABLED === 'true'}
            key={member.workspace_id + task}
            workspaceId={member.workspace_id}
            task={task}
            semantic={local.semantic}
          />
        </>
      );
    if (local && !offlineUiEnabled())
      return (
        <>
          {chooser}
          <LocalWorkspace
            vision={process.env.THINKFRAME_LOCAL_VISION === 'true'}
            key={member.workspace_id + module}
            workspaceId={member.workspace_id}
            mode={
              module === 'agents' || module === 'agent-teams' ? 'team' : 'chat'
            }
            durable={local.durable}
            semantic={local.semantic}
          />
        </>
      );
    if (module === 'agents')
      return (
        <AgentWorkspace
          key={member.workspace_id}
          workspaceId={member.workspace_id}
        />
      );
    if (module === 'knowledge')
      return (
        <KnowledgeWorkspace
          key={member.workspace_id + user.id}
          workspaceId={member.workspace_id}
          actorId={user.id}
          canWrite={member.role !== 'viewer'}
          semantic={mode === 'semantic'}
        />
      );
    return (
      <OfflineWorkspace
        key={member.workspace_id + module}
        workspaceId={member.workspace_id}
        compare={module === 'compare'}
      />
    );
  }
  const route = '/app/' + module;
  const item = navigationItems.find((entry) => entry.href === route);
  const title =
    item?.label ||
    module
      .split('-')
      .map((word) => word.charAt(0).toUpperCase() + word.slice(1))
      .join(' ');
  const description =
    item?.description ||
    'This workspace module is planned for a later implementation phase.';
  const phaseOwner = item?.phaseOwner;

  return (
    <section
      className="placeholder-page"
      aria-labelledby="module-placeholder-title"
    >
      <div className="placeholder-illustration" aria-hidden="true">
        <span>✦</span>
      </div>
      <p className="placeholder-kicker">
        Planned capability{phaseOwner ? ' · ' + phaseOwner : ''}
      </p>
      <h2 id="module-placeholder-title">{title} is not available yet</h2>
      <p>
        {description}. This is an informational placeholder only. It does not
        execute, save, connect, or display simulated records.
      </p>
      <div className="feedback" role="note">
        <strong>Implementation status</strong>
        <p>
          {phaseOwner
            ? 'Owned by ' + phaseOwner + ' in the platform roadmap.'
            : 'This module has not been assigned an implementation phase in the navigation roadmap.'}{' '}
          The page will become interactive after its underlying capability and
          verification work are complete.
        </p>
      </div>
      <div className="placeholder-actions">
        <Link className="button-secondary" href="/app">
          Return to dashboard
        </Link>
        <Link className="button-primary" href="/app/workspaces">
          Manage workspaces
        </Link>
      </div>
    </section>
  );
}
