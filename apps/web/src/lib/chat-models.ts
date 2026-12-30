export type Model = {vision?:boolean;knowledge?:boolean;provider_key: string; display_name?:string; model_id: string; maximum_cost_usd?: number; max_output_tokens?:number};
export const key = (model: Model) => model.provider_key + '/' + model.model_id;

function providerModels(signal:AbortSignal,scope:{actor:string;workspace:string}) {
  return fetch('/api/ai/providers/models',{cache:'no-store',signal,
    headers:{'X-ThinkFrame-Actor':scope.actor,'X-ThinkFrame-Workspace':scope.workspace}})
      .then(async response => {
        if (!response.ok) throw Error();
        const {models} = await response.json();
        if (!Array.isArray(models)) throw Error();
        return models.filter((model:Model)=>model && typeof model.model_id==='string' &&
          ((model.provider_key==='local_llama_cpp' && model.maximum_cost_usd===undefined) ||
          (['openai','anthropic','compatible','openrouter','gemini'].includes(model.provider_key)
            && typeof model.maximum_cost_usd==='number' && model.maximum_cost_usd>0))) as Model[];
       });
}
type Scope={actor:string;workspace:string};
async function localModels(signal:AbortSignal,scope:Scope):Promise<Model[]> {
  const response=await fetch('/api/ai/local-status?workspace_id='+encodeURIComponent(scope.workspace),{
    cache:'no-store',signal,headers:{'X-ThinkFrame-Actor':scope.actor,'X-ThinkFrame-View':'chat'}});
  if(response.status===403 || response.status===404)return [];
  if(!response.ok) throw Error();
  const row=await response.json();
  if(row.actor_id!==scope.actor || row.workspace_id!==scope.workspace ||
     !/^[a-f0-9]{64}$/.test(row.route_id))throw Error();
  return [{provider_key:'local',model_id:row.route_id,display_name:'ThinkFrame Local · '+row.route_id.slice(0,8),
           max_output_tokens:row.max_output,vision:row.vision,knowledge:row.knowledge}];
}

export async function discoverModels(signal:AbortSignal,scope:Scope,stream:boolean){
  const [local,providers]=await Promise.allSettled([
    stream?localModels(signal,scope):Promise.resolve([]),providerModels(signal,scope)]);
  const models=[...(local.status==='fulfilled'?local.value:[]),
                ...(providers.status==='fulfilled'?providers.value:[])];
  const warning=[local.status==='rejected'?'Local runtime unavailable.':'',
    providers.status==='rejected'?'Provider discovery unavailable.':''].filter(Boolean).join(' ');
  return {models,warning};
}
