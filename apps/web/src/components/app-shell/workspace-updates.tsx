'use client';

import Link from 'next/link';
import { useEffect, useState } from 'react';
import { z } from 'zod';

const workspaceId = z.string().uuid();
const events = z.array(z.object({
  id: z.string().uuid(),
  workspace_id: workspaceId,
  created_at: z.string().datetime({offset:true}),
  event_type: z.string().regex(/^[a-zA-Z0-9_.:-]{1,128}$/),
})).max(8);
type Feed = {workspace:string; items:z.infer<typeof events>};

export function WorkspaceUpdates({actor,close}:{actor:string;close:()=>void}) {
  const [feed,setFeed] = useState<Feed>();
  const [notice,setNotice] = useState('Loading recent activity…');
  const [revision,refresh] = useState(0);
  useEffect(()=>{
    const controller = new AbortController();
    const options = {
      cache:'no-store',redirect:'error',credentials:'same-origin',
      signal:AbortSignal.any([controller.signal,AbortSignal.timeout(15000)]),
    } as const;
    async function active() {
      const response = await fetch('/api/workspaces/active',options);
      if (!response.ok) throw Error();
      return workspaceId.nullable().parse((await response.json()).activeWorkspaceId);
    }
    async function load() {
      setFeed(undefined);
      setNotice('Loading recent activity…');
      try {
        const workspace = await active();
        if (!workspace) {
          if (!controller.signal.aborted) setNotice('Select a workspace to see updates.');
          return;
        }
        const response = await fetch('/api/workspaces/'+workspace+'/activity?limit=8',{
          ...options,headers:{'X-ThinkFrame-Actor':actor},
        });
        if (!response.ok) {
          if (!controller.signal.aborted) setNotice(response.status===404
            ? 'Workspace activity is disabled here.'
            : [401,403].includes(response.status) ? 'Refresh the page to confirm your account and access.'
            : 'Could not load activity. Try refreshing.');
          return;
        }
        const items = events.parse((await response.json()).events);
        if (items.some(item=>item.workspace_id!==workspace || item.event_type.startsWith('admin.')) ||
            await active()!==workspace) throw Error();
        if (!controller.signal.aborted) {
          setFeed({workspace,items});
          setNotice(items.length ? '' : 'No recent workspace activity.');
        }
      } catch {
        if (!controller.signal.aborted) setNotice('Could not confirm workspace activity. Try refreshing.');
      }
    }
    function visibility() {
      if (document.hidden) {
        controller.abort();
        setFeed(undefined);
        setNotice('Activity paused.');
      } else refresh(n=>n+1);
    }
    document.addEventListener('visibilitychange',visibility);
    if (!document.hidden) void load();
    return ()=>{
      document.removeEventListener('visibilitychange',visibility);
      controller.abort();
    };
  },[actor,revision]);
  return <section className="workspace-updates">
    <header>
      <strong>Recent workspace activity</strong>
      <button type="button" onClick={()=>refresh(n=>n+1)}>Refresh</button>
    </header>
    {notice && <p role="status">{notice}</p>}
    {feed && <>
      {feed.items.length>0 && <ol>{feed.items.map(item=><li key={item.id}>
        <span>{item.event_type.replace(/[_.:-]+/g,' ')}</span>
        <time dateTime={item.created_at}>{new Date(item.created_at).toLocaleString()}</time>
      </li>)}</ol>}
      <Link href={'/app/activity?workspace_id='+feed.workspace} onClick={close}>View workspace activity</Link>
    </>}
  </section>;
}
