'use client';

import { useState } from 'react';
import type { BoardAction, BoardTask } from '@/lib/library';

type Review = { id: string; dependencies: string[] };
export default function ProjectTaskDependencies({ workspace, actor, board, revision, task, tasks, limit, busy, send }: {
  workspace: string; actor: string; board: string; revision: number; task: BoardTask;
  tasks: BoardTask[]; limit: number; busy: boolean;
  send: (fields: Partial<BoardAction>) => Promise<void>;
}) {
  const [selected, setSelected] = useState(task.dependencies);
  const [review, setReview] = useState<Review>();
  const [confirmed, setConfirmed] = useState(false);
  const label = (id: string) => {
    const item = tasks.find((value) => value.id === id);
    return item ? item.title + ' · ' + item.state + ' · ' + item.id : 'Unavailable task · ' + id;
  };
  const changed = selected.length !== task.dependencies.length || selected.some((id) => !task.dependencies.includes(id));
  return <details>
    <summary>Prerequisites · {task.readiness}</summary>
    <p>{task.dependency_reason?.replaceAll('_', ' ') ?? 'All current prerequisites are complete.'}</p>
    {task.dependencies.length > 0 ? <ul>{task.dependencies.map((id) => <li key={id}>{label(id)}
      {task.blocked_by.includes(id) ? ' · blocking this task' : ''}</li>)}</ul> : <p>No prerequisites.</p>}
    {task.dependents.length > 0 && <details><summary>Tasks that depend on this task</summary>
      <ul>{task.dependents.map((id) => <li key={id}>{label(id)}</li>)}</ul></details>}
    {task.reopen_blocked_by.length > 0 && <p>Reopening is blocked by active or completed dependent work: {task.reopen_blocked_by.map(label).join('; ')}</p>}
    <p>Task relationships do not authorize AI execution. State changes and dependency edits use the server’s current policy.</p>
    {task.can_edit_dependencies && <fieldset disabled={busy}>
      <legend>Review this task’s prerequisites</legend>
      <p>{selected.length} of {limit} prerequisites selected. Cycles and current task state are checked atomically by the server.</p>
      {tasks.filter((item) => item.id !== task.id).map((item) => <label key={item.id} style={{ display: 'block' }}>
        <input type="checkbox" checked={selected.includes(item.id)}
          disabled={!selected.includes(item.id) && selected.length >= limit}
          onChange={(event) => {
            const checked = event.target.checked;
            setSelected((old) => checked ? [...old, item.id].sort() : old.filter((id) => id !== item.id));
            setReview(undefined); setConfirmed(false);
          }} /> {item.title} · {item.state}
      </label>)}
      <button type="button" disabled={!changed} onClick={() => {
        setReview({ id: crypto.randomUUID(), dependencies: [...selected].sort() }); setConfirmed(false);
      }}>Review prerequisite change</button>
      {review && <section>
        <h6>Exact prerequisite review</h6>
        <p>Workspace {workspace} · Actor {actor} · Board {board} · Revision {revision}</p>
        <p>Task {task.title} · {task.id}</p>
        <p>Requested prerequisites: {review.dependencies.length ? review.dependencies.map(label).join('; ') : 'None'}</p>
        <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} />
          Save exactly this prerequisite set at the displayed board revision.</label>
        <button type="button" disabled={!confirmed} onClick={() => {
          const exact = review; setConfirmed(false); setReview(undefined);
          void send({ board, revision, item: task.id, dependencies: exact.dependencies, command_id: exact.id, consent: true });
        }}>Save reviewed prerequisites</button>
      </section>}
    </fieldset>}
  </details>;
}
