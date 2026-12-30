'use client';

import { useState } from 'react';
import ProjectLibrary from './project-library';
import type { Version } from '@/lib/library';

type Artifact = Extract<Version['content'], {text:string}>;

export default function AnswerArtifact({workspace,answer}: {workspace:string;answer:string}) {
  const [draft,setDraft]=useState<Artifact>({studio:'documents',text:answer});
  const bytes=new TextEncoder().encode(draft.text).length;
  return <section aria-label="Answer artifact">
    <h3>Private artifact</h3>
    <p>Review the copied text before saving a version. Opening an existing version replaces the draft.</p>
    <label>Editor
      <textarea rows={9} value={draft.text} onChange={event=>setDraft({...draft,text:event.target.value})}/>
    </label>
    <p role="status">{bytes.toLocaleString()} of 12,000 bytes{bytes>12000?' · Shorten the draft to save it.':''}</p>
    <ProjectLibrary standalone workspaceId={workspace} kind="artifact" disabled={!draft.text.trim()||bytes>12000}
      read={()=>draft} open={value=>{if('text' in value)setDraft(value);}}/>
  </section>;
}
