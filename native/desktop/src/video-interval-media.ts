type Row=Record<string,any>;
const sha=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
const uuid=(value:unknown)=>typeof value==='string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value);
function text(parent:HTMLElement,value:string,tag='p'){const item=document.createElement(tag);item.textContent=value;parent.append(item);return item;}
function detail(parent:HTMLElement,title:string,value:unknown){const item=document.createElement('details');parent.append(item);text(item,title,'summary');text(item,JSON.stringify(value,null,2),'pre');}
function validate(value:Row,workspace:string,actor:string,job:string){
  if(value.workspace_id!==workspace || value.actor_id!==actor || value.job_id!==job || !uuid(value.root_id) ||
    !/^[a-z][a-z0-9_-]{0,15}$/.test(value.graph_node) || !['graph_digest','source_token','source_sha256'].every(key=>sha(value[key])) ||
    value.coverage!=='bounded_source_pts_window' || value.understanding!=='sampled_frames_with_ctc_audio' ||
    value.full_source_duration_known!==false || value.continuous_comprehension!==false || typeof value.source_current!=='boolean' ||
    value.window_start_ms!==0 || value.window_end_ms!==120000 || value.interval_ms!==20000 || value.interval_count!==6 ||
    !['queued','running','succeeded','failed','cancelled','reconciliation_required'].includes(value.state) ||
    !Array.isArray(value.intervals) || value.intervals.length!==6 || value.completed_count!==value.intervals.filter((entry:Row)=>entry.state==='completed').length ||
    value.state==='succeeded' && (value.completed_count!==6 || !value.intervals.every((entry:Row)=>entry.evidence?.complete===true)))throw Error();
  value.intervals.forEach((entry:Row,index:number)=>{
    if(entry.ordinal!==index+1 || entry.start_ms!==index*20000 || entry.end_ms!==(index+1)*20000 ||
      !['pending','running','completed','interrupted','exhausted'].includes(entry.state) || !Array.isArray(entry.attempts) || entry.attempts.length>1)throw Error();
    const published=entry.attempts.some((attempt:Row)=>attempt.state==='published');
    if((entry.state==='completed')!==published || (entry.evidence!==null)!==published)throw Error();
    for(const attempt of entry.attempts){
      if(!uuid(attempt.id) || attempt.attempt!==1 || !Number.isSafeInteger(attempt.fence) || attempt.fence<1 ||
        !['started','published','interrupted'].includes(attempt.state) || !['confirmed','unconfirmed'].includes(attempt.process_release) ||
        attempt.elapsed_ms!==null && (!Number.isInteger(attempt.elapsed_ms) || attempt.elapsed_ms<0 || attempt.elapsed_ms>300000) ||
        (attempt.sha256===null)!==(attempt.bytes===null) || (attempt.state==='published')!==(attempt.sha256!==null && attempt.bytes!==null))throw Error();
      if(attempt.state==='published' && (!sha(attempt.sha256) || !Number.isInteger(attempt.bytes) || attempt.bytes<44 || attempt.bytes>16384 ||
        attempt.elapsed_ms===null || attempt.finished_at===null || attempt.process_release!=='confirmed'))throw Error();
    }
    if(entry.evidence){
      const evidence=entry.evidence;
      if(!Number.isInteger(evidence.frame_count) || evidence.frame_count<0 || evidence.frame_count>6 ||
        !Number.isInteger(evidence.audio_sample_count) || evidence.audio_sample_count<0 || evidence.audio_sample_count>320000 ||
        !Number.isInteger(evidence.cue_count) || evidence.cue_count<0 || evidence.cue_count>128 ||
        !['timed','empty','short','untranscribed'].includes(evidence.audio_state) || evidence.complete!==['timed','empty'].includes(evidence.audio_state))throw Error();
      if(evidence.frame_count===0?(evidence.first_pts_ms!==null || evidence.last_pts_ms!==null):
        (!Number.isInteger(evidence.first_pts_ms) || !Number.isInteger(evidence.last_pts_ms) || evidence.first_pts_ms<entry.start_ms ||
          evidence.last_pts_ms>=entry.end_ms || evidence.last_pts_ms-evidence.first_pts_ms<(evidence.frame_count-1)*4000))throw Error();
      if(evidence.audio_state==='empty'){
        if(evidence.audio_sample_count!==0 || evidence.audio_start_sample!==null || evidence.audio_end_sample!==null || evidence.cue_count!==0)throw Error();
      }else if(!Number.isInteger(evidence.audio_start_sample) || !Number.isInteger(evidence.audio_end_sample) || evidence.audio_start_sample<0 ||
        evidence.audio_end_sample>1920000 || evidence.audio_end_sample<=evidence.audio_start_sample ||
        evidence.audio_start_sample*1000<entry.start_ms*16000 || evidence.audio_end_sample*1000>entry.end_ms*16000 ||
        evidence.audio_end_sample-evidence.audio_start_sample!==evidence.audio_sample_count)throw Error();
      if(evidence.audio_state==='timed'?(evidence.audio_sample_count<4000 || evidence.cue_count<1):evidence.cue_count!==0)throw Error();
      if(evidence.audio_state==='short' && evidence.audio_sample_count>=4000 || evidence.audio_state==='untranscribed' && evidence.audio_sample_count<4000)throw Error();
    }
  });
  if(value.export){
    const artifact=value.export,ordinal=artifact.ordinal;
    if(!value.source_current || !Number.isInteger(ordinal) || ordinal<1 || ordinal>6 || artifact.source_token!==value.source_token ||
      artifact.source_sha256!==value.source_sha256 || artifact.mime!=='text/plain' || !Number.isInteger(artifact.bytes) || artifact.bytes<44 || artifact.bytes>8192 ||
      typeof artifact.data!=='string' || artifact.data.length>10924 || !sha(artifact.sha256) || artifact.sha256!==artifact.checkpoint_sha256 ||
      artifact.filename!==`thinkframe-video-part-${job}-${ordinal}.txt` ||
      !value.intervals[ordinal-1].attempts.some((attempt:Row)=>attempt.state==='published' && attempt.sha256===artifact.checkpoint_sha256))throw Error();
  }
}
function sameSource(previous:Row,current:Row){
  return ['root_id','graph_node','graph_digest','source_token','source_sha256','expires_at'].every(key=>previous[key]===current[key]) &&
    previous.intervals.every((entry:Row,index:number)=>['ordinal','start_ms','end_ms'].every(key=>entry[key]===current.intervals[index]?.[key]));
}

export async function videoIntervalMedia(parent:HTMLElement,workspace:string,actor:string,job:string,
  bridge:(payload:Row)=>Promise<Row>,isCurrent:()=>boolean){
  let view:Row|undefined,busy=false;
  const current=()=>parent.isConnected && isCurrent();
  text(parent,'Sampled video interval progress and private exports','h4');
  text(parent,'This independently reviewed operation covers a fixed source presentation-time window from 0–120 seconds in six adjacent intervals. It samples up to six frames per interval and retains measured extracted audio clocks with generated CTC evidence. Full-file duration is unknown. These observations do not establish continuous video comprehension.');
  const notice=text(parent,'');notice.setAttribute('role','status');
  const refresh=document.createElement('button');refresh.type='button';refresh.textContent='Read durable interval progress';parent.append(refresh);
  const content=document.createElement('section');parent.append(content);
  function button(node:HTMLElement,label:string,run:()=>void){const item=document.createElement('button');item.type='button';item.textContent=label;item.onclick=run;node.append(item);}
  async function read(ordinal?:number){
    if(busy || !current())return;
    const previous=view,checkpoint=ordinal?previous?.intervals[ordinal-1]?.attempts.find((attempt:Row)=>attempt.state==='published'):undefined;
    if(ordinal && (!previous?.source_current || !checkpoint))return;
    busy=true;parent.querySelectorAll('button').forEach(item=>item.disabled=true);
    try{
      const result=await bridge({operation:'video_intervals',job_id:job,action:ordinal?'export':'read',consent:false,...(ordinal?{interval:ordinal}:{})});
      if(!current())return;
      validate(result,workspace,actor,job);if(previous && !sameSource(previous,result))throw Error();
      let prepared:{artifact:Row;bytes:Uint8Array<ArrayBuffer>;evidence:string}|undefined;
      if(ordinal){
        const artifact=result.export;
        if(!artifact || artifact.ordinal!==ordinal || artifact.checkpoint_sha256!==checkpoint?.sha256)throw Error();
        const bytes=Uint8Array.from(atob(artifact.data),char=>char.charCodeAt(0));
        const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),byte=>byte.toString(16).padStart(2,'0')).join('');
        if(bytes.length!==artifact.bytes || digest!==artifact.sha256 || digest!==artifact.checkpoint_sha256)throw Error();
        prepared={artifact,bytes,evidence:new TextDecoder('utf-8',{fatal:true}).decode(bytes)};
      }else if(result.export!==null)throw Error();
      if(!current())return;
      view=result;render();
      if(prepared){
        const {artifact,bytes,evidence}=prepared,region=document.createElement('section');content.append(region);
        text(region,'Exact checkpoint SHA-256 '+artifact.sha256);text(region,evidence,'pre');
        button(region,'Save '+artifact.filename,()=>{
          if(!current())return;
          const link=document.createElement('a'),url=URL.createObjectURL(new Blob([bytes],{type:artifact.mime}));
          link.download=artifact.filename;link.href=url;region.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),30000);
        });
        button(region,'Close private export',()=>region.remove());
      }
      notice.textContent=ordinal?'Private interval text verified against the exact published checkpoint.':'Current parent state and durable interval progress loaded.';
    }catch{if(current()){view=undefined;content.replaceChildren();notice.textContent='Interval progress or export unavailable for this source and session. Read current parent jobs before continuing.';}}
    finally{if(current()){busy=false;parent.querySelectorAll('button').forEach(item=>item.disabled=false);}}
  }
  function render(){
    content.replaceChildren();if(!view)return;
    const snapshot=view;
    text(content,'Parent state: '+snapshot.state+' · Published intervals '+snapshot.completed_count+'/6 · Expires '+snapshot.expires_at+'. Published partials do not establish parent success.');
    if(!snapshot.source_current)text(content,'Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.');
    detail(content,'Exact source and graph identity',Object.fromEntries(['job_id','root_id','graph_node','graph_digest','source_token','source_sha256'].map(key=>[key,snapshot[key]])));
    for(const entry of snapshot.intervals){
      text(content,'Interval '+entry.ordinal+' · '+entry.state,'h5');text(content,`Immutable source PTS range [${entry.start_ms}, ${entry.end_ms}) ms`);
      if(entry.evidence){
        const evidence=entry.evidence;
        text(content,'Observed frames: '+evidence.frame_count+'. First PTS: '+(evidence.first_pts_ms===null?'not observed':evidence.first_pts_ms+' ms')+'; last PTS: '+(evidence.last_pts_ms===null?'not observed':evidence.last_pts_ms+' ms'));
        text(content,'Audio state: '+evidence.audio_state+' · '+evidence.audio_sample_count+' decoded samples at 16000 Hz · Generated cues '+evidence.cue_count);
        text(content,'Source sample range: '+(evidence.audio_start_sample===null?'unavailable':`[${evidence.audio_start_sample}, ${evidence.audio_end_sample})`));
        text(content,evidence.complete?'This interval satisfies its bounded evidence contract.':'This checkpoint remains partial. Short or untranscribed audio cannot establish complete parent success.');
        text(content,'CTC timing is relative to measured extracted PCM; subtitle alignment is not independently verified.');
      }else text(content,'No interval evidence has been published.');
      if(!entry.attempts.length)text(content,'No interval attempt has been admitted.');
      for(const attempt of entry.attempts){
        text(content,'Observed elapsed wall time: '+(attempt.elapsed_ms===null?'not reported':attempt.elapsed_ms+' ms')+'. This does not measure CPU utilization.');
        text(content,'Process release: '+attempt.process_release+(attempt.process_release==='unconfirmed'?'. Processing resource holds remain unresolved.':'. Child process release is confirmed.'));
        detail(content,'Attempt '+attempt.attempt+' · '+attempt.state+' · fence '+attempt.fence,attempt);
      }
      if(snapshot.source_current && entry.state==='completed')button(content,'Prepare private text for interval '+entry.ordinal,()=>void read(entry.ordinal));
    }
    text(content,'Use parent job controls to cancel remaining work or erase retained outputs. Final private text requires parent success. Video interval evidence is not an editable caption track.');
  }
  refresh.onclick=()=>void read();await read();
}
