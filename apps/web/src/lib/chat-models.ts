export type Model = {provider_key: string; display_name?:string; model_id: string; maximum_cost_usd?: number; max_output_tokens?:number};
export const key = (model: Model) => model.provider_key + '/' + model.model_id;

export function discoverModels(signal:AbortSignal,scope:{actor:string;workspace:string}) {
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
export function withLocal(stream:boolean,values:Model[]):Model[]{
  return stream ? [{provider_key:'local',model_id:'thinkframe-local'},...values] : values;
}
