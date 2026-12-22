type Row = Record<string, any>;
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(value);
const timestamp=(value:unknown)=>typeof value==='string'&&/(Z|[+-]\d{2}:\d{2})$/.test(value)&&Number.isFinite(Date.parse(value));
const digest=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown){const node=document.createElement('details');parent.append(node);text(node,title,'summary');text(node,JSON.stringify(value,null,2),'pre');}
function validate(value:Row,workspace:string,actor:string,job:string){
  if(value.schema!=='thinkframe.streaming-captions.v2' || value.workspace_id!==workspace || value.actor_id!==actor || value.job_id!==job || value.origin!=='generated' ||
    value.timing!=='ctc_source_sample_offsets' || typeof value.source_current!=='boolean' ||
    !['queued','running','succeeded','failed','cancelled','reconciliation_required'].includes(value.state) ||
    !uuid(value.root_id) || !/^[a-z][a-z0-9_-]{0,15}$/.test(value.graph_node) ||
    !['graph_digest','grant_digest','source_token','source_sha256'].every(key=>digest(value[key])))throw Error();
  const rate=value.sample_rate,frames=value.frame_count,count=value.chunk_count,chunks=value.chunks;
  const channels=value.channels,width=value.sample_width;
  if(![rate,frames,count,channels,width,value.source_bytes,value.completion_seconds,value.duration_ms,value.completed_count].every(Number.isSafeInteger) || rate<8000 || rate>48000 ||
    frames<=20*rate || frames>600*rate || value.duration_ms!==Math.floor(frames*1000/rate) || count<2 || count>30 ||
    channels<1 || channels>2 || width<1 || width>4 || value.source_bytes<44 || value.source_bytes>33554432 ||
    value.completion_seconds<count*100+60 || value.completion_seconds>3060 || !timestamp(value.deadline) || !timestamp(value.expires_at) ||
    Date.parse(value.deadline)>Date.parse(value.expires_at) ||
    !Array.isArray(chunks) || chunks.length!==count || value.completed_count!==chunks.filter(row=>row.state==='completed').length ||
    (value.state==='succeeded' && value.completed_count!==count))throw Error();
  const maximumFrames=Math.min(20*rate,Math.floor((4194304-44)/(channels*width)));
  if(count!==Math.ceil(frames/maximumFrames))throw Error();
  chunks.forEach((chunk:Row,index:number)=>{
    if(!Number.isSafeInteger(chunk.start_sample)||!Number.isSafeInteger(chunk.end_sample)||chunk.start_sample<0||chunk.end_sample>frames||chunk.end_sample<=chunk.start_sample)throw Error();
    const pcmBytes=(chunk.end_sample-chunk.start_sample)*channels*width;
    if(chunk.ordinal!==index+1 || chunk.start_sample!==Math.floor(index*frames/count) || chunk.end_sample!==Math.floor((index+1)*frames/count) ||
      chunk.end_sample<=chunk.start_sample || chunk.end_sample-chunk.start_sample>maximumFrames || !Number.isSafeInteger(chunk.input_bytes) ||
      chunk.input_bytes<44 || chunk.input_bytes>4194304 || chunk.input_bytes!==44+pcmBytes+(pcmBytes%2) || !digest(chunk.input_sha256) ||
      !['pending','running','completed','interrupted','exhausted'].includes(chunk.state) || !Array.isArray(chunk.attempts) || chunk.attempts.length>1 ||
      chunk.attempts.filter((item:Row)=>item.state==='published').length>1 ||
      (chunk.state==='completed')!==chunk.attempts.some((item:Row)=>item.state==='published'))throw Error();
    chunk.attempts.forEach((attempt:Row,index:number)=>{
      if(attempt.attempt!==1 || index!==0 || !uuid(attempt.id) || !timestamp(attempt.started_at) ||
        (attempt.finished_at!==null&&!timestamp(attempt.finished_at)) || !Number.isSafeInteger(attempt.fence) || attempt.fence<1 ||
        !['started','published','interrupted'].includes(attempt.state) ||
        !['confirmed','unconfirmed'].includes(attempt.process_release) ||
        (attempt.elapsed_ms!==null && (!Number.isInteger(attempt.elapsed_ms)||attempt.elapsed_ms<0||attempt.elapsed_ms>100000)) ||
        (attempt.sha256===null)!==(attempt.bytes===null) ||
        (attempt.state==='published')!==(attempt.sha256!==null && attempt.bytes!==null))throw Error();
      if(attempt.state==='published' && (!digest(attempt.sha256) || !Number.isInteger(attempt.bytes) || attempt.bytes<44 ||
        attempt.bytes>16384 || attempt.finished_at===null || attempt.elapsed_ms===null || attempt.process_release!=='confirmed'))throw Error();
    });
  });
  if(value.export){
    const artifact=value.export,ordinal=artifact.ordinal;
    if(!value.source_current || !Number.isInteger(ordinal) || ordinal<1 || ordinal>count ||
      artifact.source_token!==value.source_token || artifact.source_sha256!==value.source_sha256 ||
      !['srt','vtt'].includes(artifact.format) || artifact.mime!==(artifact.format==='srt'?'application/x-subrip':'text/vtt') ||
      artifact.filename!==`thinkframe-caption-part-${job}-${ordinal}.${artifact.format}` ||
      !Number.isInteger(artifact.bytes) || artifact.bytes<44 || artifact.bytes>16384 || !digest(artifact.sha256) ||
      typeof artifact.data!=='string' || artifact.data.length>21848 ||
      !chunks[ordinal-1].attempts.some((item:Row)=>item.state==='published' && item.sha256===artifact.checkpoint_sha256))throw Error();
  }
}
function sameSource(previous:Row,current:Row){
  return ['root_id','graph_node','graph_digest','grant_digest','source_token','source_sha256','source_bytes','sample_rate','channels','sample_width','frame_count','chunk_count','completion_seconds','deadline','expires_at'].every(key=>previous[key]===current[key]) &&
    previous.chunks.every((chunk:Row,index:number)=>['ordinal','start_sample','end_sample','input_bytes','input_sha256'].every(key=>chunk[key]===current.chunks[index]?.[key]));
}

export async function streamingCaptionMedia(parent:HTMLElement,workspace:string,actor:string,job:string,
  bridge:(payload:Row)=>Promise<Row>,isCurrent:()=>boolean){
  let view:Row|undefined,busy=false;
  text(parent,'Streaming PCM caption progress and private partial exports','h4');
  text(parent,'Independently reviewed private WAV/AIFF PCM over 20 seconds and up to 10 minutes, within 32 MiB. At most 30 source ranges each contain no more than 20 seconds and 4 MiB of normalized PCM. Each range has one fenced attempt; partial publication does not establish parent success.');
  const notice=text(parent,'');notice.setAttribute('role','status');
  const refresh=document.createElement('button');refresh.type='button';refresh.textContent='Read durable chunk progress';parent.append(refresh);
  const content=document.createElement('section');parent.append(content);
  const current=()=>isCurrent() && parent.isConnected;
  function button(node:HTMLElement,label:string,action:()=>void){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=action;node.append(element);}
  async function read(ordinal?:number,format?:string){
    if(busy || !current())return;
    const previous=view,checkpoint=ordinal?previous?.chunks[ordinal-1]?.attempts.find((item:Row)=>item.state==='published'):undefined;
    if(ordinal && (!previous?.source_current || !checkpoint || !format))return;
    busy=true;parent.querySelectorAll('button').forEach(item=>item.disabled=true);
    try{
      const result=await bridge({operation:'streaming_captions',job_id:job,action:ordinal?'export':'read',consent:false,...(ordinal?{chunk:ordinal,format}:{})});
      if(!current())return;
      validate(result,workspace,actor,job);
      if(previous && !sameSource(previous,result))throw Error();
      let prepared:{bytes:Uint8Array<ArrayBuffer>;artifact:Row;caption:string}|undefined;
      if(ordinal){
        const artifact=result.export;
        if(!artifact || artifact.ordinal!==ordinal || artifact.format!==format || artifact.checkpoint_sha256!==checkpoint?.sha256)throw Error();
        const bytes=Uint8Array.from(atob(artifact.data),char=>char.charCodeAt(0));
        const sha=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),byte=>byte.toString(16).padStart(2,'0')).join('');
        if(bytes.length!==artifact.bytes || sha!==artifact.sha256 || btoa(String.fromCharCode(...bytes))!==artifact.data)throw Error();
        prepared={bytes,artifact,caption:new TextDecoder('utf-8',{fatal:true}).decode(bytes)};
      }else if(result.export!==null)throw Error();
      if(!current())return;
      view=result;render();
      if(prepared){
        const {bytes,artifact,caption}=prepared;
        const exportPanel=document.createElement('section');content.append(exportPanel);
        text(exportPanel,'Verified private partial export','h5');text(exportPanel,'Checkpoint '+artifact.checkpoint_sha256+' · Export SHA-256 '+artifact.sha256);text(exportPanel,caption,'pre');
        button(exportPanel,'Save '+artifact.filename,()=>{
          if(!current())return;
          const link=document.createElement('a'),url=URL.createObjectURL(new Blob([bytes],{type:artifact.mime}));
          link.download=artifact.filename;link.href=url;exportPanel.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),30000);
        });
        button(exportPanel,'Close partial export',()=>exportPanel.remove());
      }
      notice.textContent=ordinal?'Private partial export verified against its checkpoint and converted output receipt.':'Current parent state and durable checkpoints loaded.';
    }catch{if(current()){view=undefined;content.replaceChildren();notice.textContent='Progress or export unavailable for this source and session. Read current jobs before continuing.';}}
    finally{if(current()){busy=false;parent.querySelectorAll('button').forEach(item=>item.disabled=false);}}
  }
  function render(){
    content.replaceChildren();if(!view)return;
    const snapshot=view;
    text(content,'Parent state: '+snapshot.state+' · Published chunks '+snapshot.completed_count+'/'+snapshot.chunk_count+' · Expires '+snapshot.expires_at);
    text(content,'Reviewed completion window: '+snapshot.completion_seconds+' seconds · Deadline '+snapshot.deadline+' · Private source '+snapshot.source_bytes+' bytes · '+snapshot.channels+' channels · '+snapshot.sample_width+' bytes per sample');
    text(content,'Source '+snapshot.frame_count+' samples at '+snapshot.sample_rate+' Hz · Duration '+snapshot.duration_ms+' ms. Generated CTC timing uses decoded source sample offsets; subtitle alignment is not independently verified.');
    if(!snapshot.source_current)text(content,'Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.');
    detail(content,'Exact graph and source identity',Object.fromEntries(['job_id','root_id','graph_node','graph_digest','grant_digest','source_token','source_sha256'].map(key=>[key,snapshot[key]])));
    for(const chunk of snapshot.chunks){
      text(content,'Chunk '+chunk.ordinal+' · '+chunk.state,'h5');
      text(content,`Immutable sample range [${chunk.start_sample}, ${chunk.end_sample}) · Source interval ${Math.floor(chunk.start_sample*1000/snapshot.sample_rate)}–${Math.floor(chunk.end_sample*1000/snapshot.sample_rate)} ms`);
      text(content,'Normalized PCM '+chunk.input_bytes+' bytes · Input SHA-256 '+chunk.input_sha256);
      if(!chunk.attempts.length)text(content,'No chunk attempt has been admitted.');
      for(const attempt of chunk.attempts){
        text(content,'Observed attempt wall time: '+(attempt.elapsed_ms===null?'Not reported':attempt.elapsed_ms+' ms')+'. This is not measured CPU utilization.');
        text(content,'Process release: '+attempt.process_release+(attempt.process_release==='unconfirmed'?'. Processing resource holds remain unresolved.':'. Child process release is confirmed.'));
        detail(content,'Attempt '+attempt.attempt+' · '+attempt.state+' · fence '+attempt.fence,attempt);
      }
      if(snapshot.source_current && chunk.state==='completed'){
        button(content,'Prepare private SRT for chunk '+chunk.ordinal,()=>void read(chunk.ordinal,'srt'));
        button(content,'Prepare private WebVTT for chunk '+chunk.ordinal,()=>void read(chunk.ordinal,'vtt'));
      }
    }
    text(content,'Use parent job controls to cancel remaining work or erase retained outputs. The final artifact requires parent success. Published partials retain their source access and retention boundaries.');
  }
  refresh.onclick=()=>void read();await read();
}
