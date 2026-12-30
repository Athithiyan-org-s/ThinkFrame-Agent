export type KnowledgeRow=Record<string,any>;
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
const sha=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
const integer=(value:unknown,min:number,max:number)=>typeof value==='number'&&Number.isSafeInteger(value)&&value>=min&&value<=max;
const timestamp=(value:unknown)=>typeof value==='string'&&Number.isFinite(Date.parse(value))&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/.test(value);
export function knowledgeCompareTime(left:string,right:string){
  const a=Date.parse(left),b=Date.parse(right);
  if(a!==b)return a<b?-1:1;
  const x=(left.match(/\.(\d+)/)?.[1]??'').slice(3).padEnd(9,'0'),y=(right.match(/\.(\d+)/)?.[1]??'').slice(3).padEnd(9,'0');
  return x<y?-1:x>y?1:0;
}
function compare(left:KnowledgeRow,right:KnowledgeRow){
  return knowledgeCompareTime(left.created_at,right.created_at)||(left.source_kind<right.source_kind?-1:left.source_kind>right.source_kind?1:0)||
    (left.source_id<right.source_id?-1:left.source_id>right.source_id?1:0);
}
export async function confirmedKnowledgeLifecycle(value:KnowledgeRow,workspace:string,actor:string,command:KnowledgeRow){
  const action=command.action,mutation=['retention','forget'].includes(action);
  if(!value||value.schema!=='thinkframe.knowledge-lifecycle.v1'||value.workspace_id!==workspace||value.actor_id!==actor||value.action!==action||
    !['list','read','citation','retention','forget'].includes(action)||value.command_id!==(command.command_id??null)||
    value.source_kind!==(command.source_kind??null)||value.source_id!==(command.source_id??null)||value.retention_max_days!==90||
    value.historical_copies_retained!==true||typeof value.reused!=='boolean'||value.reused&&!mutation||
    !Array.isArray(value.sources)||value.sources.length>50||!Array.isArray(value.history)||value.history.length>50||
    new Set(value.sources.map((row:KnowledgeRow)=>row.source_kind+row.source_id)).size!==value.sources.length||
    new Set(value.history.map((row:KnowledgeRow)=>row.command_id)).size!==value.history.length||
    (value.receipt!==null)!==mutation)throw Error('Knowledge lifecycle response changed');
  function source(row:KnowledgeRow){
    if(!row||row.workspace_id!==workspace||!uuid(row.source_id)||!uuid(row.author_id)||!sha(row.source_digest)||
      !['document','memory'].includes(row.source_kind)||!integer(row.lifecycle_revision,1,2147483647)||
      typeof row.label!=='string'||[...row.label].length<1||[...row.label].length>160||!['private','workspace'].includes(row.visibility)||
      !['live','expired'].includes(row.state)||typeof row.editable!=='boolean'||!integer(row.chunk_count,0,512)||
      !timestamp(row.created_at)||!timestamp(row.expires_at)||!timestamp(row.retention_ceiling)||knowledgeCompareTime(row.expires_at,row.created_at)<=0||
      Date.parse(row.retention_ceiling)-Date.parse(row.created_at)!==90*86400000||
      (row.retention_ceiling.match(/\.(\d+)/)?.[1]??'').padEnd(9,'0')!==(row.created_at.match(/\.(\d+)/)?.[1]??'').padEnd(9,'0')||
      (row.source_kind==='memory'?row.media_type!==null||row.chunk_count!==0:!['text/plain','text/markdown'].includes(row.media_type)))throw Error('Knowledge source changed');
    if((row.visibility==='private'||row.state==='expired')&&row.author_id!==actor)throw Error('Private source scope changed');
  }
  function receipt(row:KnowledgeRow){
    if(!row||row.schema!=='thinkframe.knowledge-lifecycle-receipt.v1'||row.workspace_id!==workspace||row.actor_id!==actor||
      !uuid(row.command_id)||!uuid(row.source_id)||!sha(row.source_digest)||!['retention','forget'].includes(row.action)||
      !['document','memory'].includes(row.source_kind)||!integer(row.previous_revision,1,2147483646)||row.revision!==row.previous_revision+1||
      !timestamp(row.previous_expires_at)||!timestamp(row.created_at)||row.historical_copies_retained!==true||
      (row.action==='forget'?row.payload_erased!==true||row.expires_at!==null:row.payload_erased!==false||!timestamp(row.expires_at)))throw Error('Knowledge receipt changed');
  }
  value.sources.forEach(source);value.history.forEach(receipt);
  if(value.source!==null){source(value.source);if(value.source.source_kind!==command.source_kind||value.source.source_id!==command.source_id)throw Error('Source identity changed');}
  if(action==='list'){
    if(value.source!==null||value.citation!==null||value.sources.some((row:KnowledgeRow,index:number)=>index>0&&compare(value.sources[index-1],row)<=0)||
      command.before&&value.sources.some((row:KnowledgeRow)=>compare(row,command.before)>=0))throw Error('Knowledge listing changed');
    if(value.next_cursor!==null){
      const cursor=value.next_cursor;
      if(!cursor||!timestamp(cursor.created_at)||!['document','memory'].includes(cursor.source_kind)||!uuid(cursor.source_id)||
        value.sources.length!==50||compare(cursor,value.sources[value.sources.length-1])!==0)throw Error('Knowledge cursor changed');
    }
  }else if(value.sources.length||value.next_cursor!==null)throw Error('Unexpected source listing');
  if((action==='read'||action==='retention'&&!value.reused)&&value.source===null||action==='forget'&&value.source!==null)throw Error('Current source changed');
  if(action==='citation'){
    const current=value.source,citation=value.citation;
    if(!current||!citation||current.state!=='live'||current.source_kind!=='document'||citation.document_id!==current.source_id||
      citation.workspace_id!==workspace||citation.author_id!==current.author_id||citation.revision!==current.source_digest||
      !integer(citation.ordinal,0,511)||citation.ordinal!==command.ordinal||citation.ordinal>=current.chunk_count||
      !integer(citation.start_character,0,262143)||!integer(citation.end_character,1,262144)||typeof citation.content!=='string'||
      [...citation.content].length<1||[...citation.content].length>1024||citation.end_character-citation.start_character!==[...citation.content].length||
      citation.title!==current.label||citation.visibility!==current.visibility||!timestamp(citation.created_at)||!timestamp(citation.expires_at)||
      knowledgeCompareTime(citation.created_at,current.created_at)!==0||knowledgeCompareTime(citation.expires_at,current.expires_at)!==0)throw Error('Exact citation changed');
    const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(citation.content))),byte=>byte.toString(16).padStart(2,'0')).join('');
    if(digest!==citation.content_digest)throw Error('Citation bytes changed');
  }else if(value.citation!==null)throw Error('Unexpected citation');
  if(mutation){
    const accepted=value.receipt;receipt(accepted);
    if(['command_id','action','source_kind','source_id','source_digest'].some(key=>accepted[key]!==command[key])||
      accepted.previous_revision!==command.expected_revision||action==='retention'&&knowledgeCompareTime(accepted.expires_at,command.expires_at)!==0||
      value.source&&(value.source.source_digest!==accepted.source_digest||value.source.lifecycle_revision<accepted.revision||
        value.source.lifecycle_revision===accepted.revision&&knowledgeCompareTime(value.source.expires_at,accepted.expires_at)!==0))throw Error('Exact mutation receipt changed');
  }
  return value;
}
