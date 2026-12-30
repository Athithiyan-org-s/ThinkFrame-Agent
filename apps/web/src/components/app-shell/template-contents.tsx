import type { Version } from '@/lib/library';

export default function TemplateContents({ version }: { version: Version }) {
  const content = version.content;
  return <section aria-label="Template permission and dependency review">
    <p>Author {version.actor_id} · Template {version.id} · Revision {version.revision} · Shared within workspace {version.workspace_id}.</p>
    {'plan' in content && <table><caption>Workflow inputs and dependencies</caption>
      <thead><tr><th>Node</th><th>Tool</th><th>Input source</th><th>Condition</th></tr></thead>
      <tbody>{content.plan.map((node) => <tr key={node.id}><th scope="row">{node.id}</th><td>{node.tool}</td>
        <td>{node.from_node ? 'Result of ' + node.from_node : <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{node.input}</pre>}</td>
        <td>{node.when ? node.when.node + '.' + node.when.field + (node.when.matches === null || node.when.matches === undefined ? ' must be present' : ' equals ' + JSON.stringify(node.when.matches)) : 'No condition'}</td>
      </tr>)}</tbody></table>}
    {'objective' in content && <><h5>Agent objective and resource request</h5><p style={{ whiteSpace: 'pre-wrap' }}>{content.objective}</p>
      <p>Requested output ceiling {content.max_output} tokens. A registered local model and separately authorized execution are still required.</p>
      <p>{content.policy ? 'Permitted specialties: ' + (content.policy.roles.join(', ') || 'None') + '; support token ceiling ' + content.policy.support_tokens + '; parallelism ceiling ' + content.policy.parallelism + '.' : 'No custom agent policy is stored in this template. Current backend planning and authorization policy will apply.'}</p></>}
    <p>These are declared template requirements. Installation copies the reviewed definition; it does not run any node or grant access to another author’s credentials, private sources or execution permissions.</p>
  </section>;
}
