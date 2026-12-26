'use client';
import { useState } from 'react';
import { contentSchema, type Version } from '@/lib/library';
import ProjectLibrary from './project-library';

function Editor({ workspace, kind }: { workspace: string; kind: 'agent' | 'workflow' }) {
  const [draft, setDraft] = useState(kind === 'agent' ? '{\n  "objective": "",\n  "max_output": 256\n}' : '{\n  "plan": []\n}');
  function read(): Version['content'] {
    const content = contentSchema.parse(JSON.parse(draft));
    if (kind !== ('plan' in content ? 'workflow' : 'objective' in content ? 'agent' : 'artifact')) throw Error('Template kind changed');
    return content;
  }
  return <section aria-label={kind + ' template library'}>
    <h2>{kind === 'agent' ? 'Agent definitions' : 'Workflow definitions'}</h2>
    <p>Read saved versions, inspect exact dependencies and permissions, manage private installations, or review publication and private sharing. Saving and installing definitions do not start a model, run a workflow or inherit execution authority.</p>
    <label>Editable template JSON<textarea rows={12} maxLength={65536} value={draft} onChange={(event) => setDraft(event.target.value)} /></label>
    <p>{kind === 'agent' ? 'An agent definition contains an objective, a requested output ceiling of 1–512 tokens and an optional specialist policy. Leaving the support policy unspecified requires later runtime review.' : 'A workflow definition contains up to eight supported typed tool nodes. Inspect every fixed input, predecessor reference and condition before publishing or requesting execution.'}</p>
    <ProjectLibrary workspaceId={workspace} kind={kind} disabled={false} read={read} open={(content) => setDraft(JSON.stringify(content, null, 2))} />
  </section>;
}

export default function MarketplaceWorkspace({ workspace }: { workspace: string }) {
  const [kind, setKind] = useState<'agent' | 'workflow'>('agent');
  return <section aria-label="Workspace template marketplace">
    <h1>Templates and marketplace</h1>
    <p>These records belong to the selected workspace and caller. Capability availability and exact execution approval are evaluated separately when a saved definition is used.</p>
    <label>Template kind<select value={kind} onChange={(event) => setKind(event.target.value as 'agent' | 'workflow')}>
      <option value="agent">Agents</option><option value="workflow">Workflows</option>
    </select></label>
    <Editor key={workspace + kind} workspace={workspace} kind={kind} />
  </section>;
}
