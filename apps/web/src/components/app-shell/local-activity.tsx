import type { DirectResult } from '@/lib/local-ai';

export function LocalActivity({result}:{result:DirectResult['result']}) {
  const planned='steps' in result;
  return <>
    {result.finish_reason==='length' && <p role="status">The response reached its output limit.</p>}
    {planned && result.incomplete_tasks && <p role="status">
      Partial result · unfinished assignments {result.incomplete_tasks.join(', ')}
    </p>}
    <details>
      <summary>{planned?'Agent activity':'Direct response'} · {planned?result.total_prompt_tokens:result.prompt_tokens} input
        {' / '}{planned?result.total_completion_tokens:result.completion_tokens} output tokens · Local</summary>
      <p>No hosted provider charge.</p>
      {planned && <>
        {result.structured && <p>Explicit deliverables supplied the plan. No planning inference was used.</p>}
        {result.planning && <p>Planning · {result.planning.prompt_tokens} input / {result.planning.completion_tokens} output tokens</p>}
        {result.planning?.interpretation && <details>
          <summary>Objective interpretation</summary>
          <ul>{result.planning.interpretation.map((item,i)=><li key={i}>
            {item.intent.replaceAll('_',' ')} · {item.anchor}
            {item.task_ids.length?' · '+item.task_ids.join(', '):''}
          </li>)}</ul>
        </details>}
        <ol>{result.steps.map(step=><li key={step.task_id??step.role}>
          <strong>{step.task_id??step.role}</strong>{step.task_id?' · '+step.role:''}
          {step.after?.length?' · after '+step.after.join(', '):''}
          <p>{step.prompt_tokens} input / {step.completion_tokens} output tokens</p>
          <pre style={{whiteSpace:'pre-wrap',overflowWrap:'anywhere'}}>{step.text}</pre>
        </li>)}</ol>
      </>}
    </details>
  </>;
}
