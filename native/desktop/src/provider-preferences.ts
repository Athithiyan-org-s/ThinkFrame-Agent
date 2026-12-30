type Row = Record<string, any>;
type Button = (parent: HTMLElement, label: string, run: () => Promise<void>) => void;

export function personalProviders(panel: HTMLElement, call: (payload: Row) => Promise<Row>, button: Button) {
  const paidProviders = ['openai', 'anthropic', 'gemini', 'openrouter', 'compatible'];
  const line = (label: string, tag = 'p') => {
    const el = document.createElement(tag);
    el.textContent = label;
    panel.append(el);
    return el;
  };
  const input = (label: string, type: string, value = '') => {
    const el = document.createElement('input');
    el.type = type;
    el.autocomplete = 'off';
    el.value = value;
    line(label, 'label').append(el);
    return el;
  };
  async function refresh() {
    panel.replaceChildren();
    line('Personal providers', 'h3');
    button(panel, 'Refresh settings and usage', refresh);
    const {policy} = await call({action:'policy'});
    const paid = input('Enable paid providers', 'checkbox');
    paid.checked = policy.paid_enabled;
    const daily = input('Daily limit in USD', 'number', policy.daily_spend_limit_usd ?? '0');
    const monthly = input('Monthly limit in USD', 'number', policy.monthly_spend_limit_usd ?? '0');
    line('Optional paid token limits · UTC. Requests reserve full model token ceilings. Blank removes a personal cap.');
    const dailyTokens=input('Daily paid tokens','text',String(policy.daily_token_limit??''));
    const monthlyTokens=input('Monthly paid tokens','text',String(policy.monthly_token_limit??''));
    const allowed=paidProviders.map(name=>{
      const field=input('Authorize '+name,'checkbox');
      field.checked=policy.allowed_providers?.includes(name)===true;
      return {name,field};
    });
    const consent = input('I authorize paid requests within these limits', 'checkbox');
    for(const control of [daily,monthly,dailyTokens,monthlyTokens,paid,...allowed.map(p=>p.field)]){
      control.oninput=()=>{consent.checked=false;};
    }
    button(panel, 'Save policy', async () => {
      if(![dailyTokens.value,monthlyTokens.value].every(v=>!v||(/^[1-9][0-9]{0,12}$/.test(v)&&Number(v)<=1e12))){
        line('Enter whole token limits from 1 to one trillion or leave blank.');return;
      }
      const selected=allowed.filter(p=>p.field.checked).map(p=>p.name);
      if (paid.checked && (!consent.checked||!selected.length||!(+daily.value>0)||!(+monthly.value>0))) {
        line('Select providers and positive limits, then confirm consent.');
        return;
      }
      await call({action:'save', expected_updated_at:policy.updated_at??null, default_mode:policy.default_mode, paid_enabled:paid.checked,
        explicit_consent:consent.checked, allow_fallback_to_paid:false,
        daily_token_limit:dailyTokens.value?Number(dailyTokens.value):null,
        monthly_token_limit:monthlyTokens.value?Number(monthlyTokens.value):null,
        daily_spend_limit_usd:Number(daily.value), monthly_spend_limit_usd:Number(monthly.value),
        allowed_providers:['local_llama_cpp','gemini_free',...(paid.checked ? selected : [])]});
      await refresh();
    });
    const provider = document.createElement('select');
    for(const name of paidProviders){
      if(name!=='compatible')provider.add(new Option(name,name));
      else if(policy.compatible_destination)provider.add(new Option('Compatible · '+policy.compatible_destination.origin,name));
    }
    line('Personal key provider','label').append(provider);
    const label = input('Key label','text');
    const key = input('API key','password');
    provider.onchange=()=>{key.value='';};
    button(panel,'Save personal paid key',async () => {
      const api_key = key.value;
      key.value = '';
      await call({action:'key',provider_key:provider.value,
        destination_revision:provider.value==='compatible'?policy.compatible_destination.revision:undefined,label:label.value || provider.value,api_key,is_paid:true});
      await refresh();
    });
    const {credentials} = await call({action:'byok'});
    for (const item of credentials) {
      line(item.provider_key+' · '+item.label+' · ****'+item.secret_last4+(item.requires_reentry?' · Re-enter key':''));
      button(panel,'Revoke key',async () => {
        await call({action:'revoke',id:item.id});
        await refresh();
      });
    }
    line('Chat or compare · choose one or two models','h4');
    const prompt=document.createElement('textarea');
    prompt.maxLength=8000;
    line('Message','label').append(prompt);
    const {models}=await call({action:'models'});
    const choices:Array<{model:Row;target:string;toggle:HTMLInputElement}>=[];
    for(const model of models){
      const {provider_key,model_id,maximum_cost_usd}=model;
      const paid=provider_key!=='local_llama_cpp';
      if(paid&&(!policy.paid_enabled||!(maximum_cost_usd>0)))continue;
      const target=provider_key+' · '+model_id+(paid?' · up to $'+maximum_cost_usd:' · free');
      const toggle=input(target,'checkbox');
      choices.push({model,target,toggle});
    }
    const answers=document.createElement('section');
    if(!choices.length)line('No eligible provider models. Refresh after checking your settings.');
    else button(panel,'Review and send',async()=>{
      const message=prompt.value;
      const selected=choices.filter(item=>item.toggle.checked);
      if(!message.trim()||new TextEncoder().encode(message).length>8000||selected.length<1||selected.length>2){
        answers.textContent='Choose one or two models and enter up to 8,000 bytes.';return;
      }
      if(!window.confirm('Send the same message to each selected model? Paid requests reserve the amounts shown using your keys.\n'+
        selected.map(item=>item.target).join('\n')))return;
      answers.replaceChildren();
      await Promise.all(selected.map(async({model,target})=>{
        const {provider_key,model_id,maximum_cost_usd}=model;
        const request_id=crypto.randomUUID();
        const heading=document.createElement('h4');
        heading.textContent=target;
        const answer=document.createElement('pre');
        answer.textContent='Waiting for response…';
        answers.append(heading,answer);
        const start=performance.now();
        try{
          const result=await call({action:'chat',comparison:selected.length===2,max_tokens:Math.min(256,model.max_output_tokens??256),
            provider_key,model_id,maximum_cost_usd,request_id,paid_consent:provider_key!=='local_llama_cpp',
            messages:[{role:'user',content:message}]});
          if(result.model_id!==model_id || result.provider_key!==provider_key ||
             !['stop','length'].includes(result.finish_reason))throw Error();
          answer.textContent=result.content+(result.finish_reason==='length'?'\nOutput limit reached.':'')+
            '\n'+result.output_tokens+' output tokens · $'+result.cost_usd+' · '+((performance.now()-start)/1000).toFixed(2)+
            ' s elapsed\nReceipt '+result.receipt_id;
        }catch{
          answer.textContent='Response unconfirmed. Check receipts for request '+request_id+' before retrying.';
        }
      }));
      await usage();
    });
    panel.append(answers);
    line('Personal receipts · search this page','h4');
    const query=input('Find request, receipt, model or status','search');
    const list = line('','pre');
    const navigation=document.createElement('div');
    panel.append(navigation);
    let version=0;
    async function usage(history:string[] = []) {
      const generation=++version;
      const before=history.at(-1);
      const {receipts,next} = await call(before?{action:'olderUsage',before}:{action:'usage'});
      if(generation!==version || !panel.contains(navigation))return;
      navigation.replaceChildren();
      if(history.length)button(navigation,'Newer receipts',()=>usage(history.slice(0,-1)));
      if(next)button(navigation,'Older receipts',()=>usage([...history,next]));
      const lines=receipts.map((r:Row) => [
        r.created_at,r.provider_key,r.model_id,r.settlement_status,'$'+r.estimated_cost_usd,
        r.settlement_status==='reserved'?'Held':r.input_tokens+' in / '+r.output_tokens+' out',
        r.reservation_tokens?'Original token reservation '+r.reservation_tokens:'',
        'Workspace '+(r.workspace_id??'unavailable'),'Receipt '+r.id,r.request_id?'Request '+r.request_id:''
      ].filter(Boolean).join(' · '));
      const show=()=>{list.textContent=lines.filter((value:string)=>value.toLowerCase()
        .includes(query.value.trim().toLowerCase())).join('\n\n')||'No matching receipts.';};
      query.oninput=show;show();
    }
    await usage();
  }
  void refresh().catch(() => line('Personal provider settings unavailable.'));
}
