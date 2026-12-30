import {z} from 'zod';
import {configuredSameOrigin} from '@/server/request-origin';
import {privateCoreOrigin} from '@/server/python-core';
import {boundedText,sessionToken} from '@/server/ai/python-offline';
import {getActiveWorkspaceId} from '@/server/workspaces/active-workspace';

const headers={'Cache-Control':'private, no-store'};
const fail=(status:number)=>Response.json({error:'Copy operation unavailable'},{status,headers});
const command=z.object({
  workspace_id:z.string().uuid(),actor_id:z.string().uuid(),id:z.string().uuid().optional(),
  action:z.enum(['save','list','read','delete']),confirm:z.boolean(),ciphertext:z.string().max(1398104).optional(),
}).strict();

export async function POST(request:Request){
  if(!configuredSameOrigin(request,process.env.NEXT_PUBLIC_APP_URL))return fail(403);
  if(request.headers.get('content-type')?.split(';')[0].trim()!=='application/json')return fail(415);
  try{
    const body=command.parse(JSON.parse(await boundedText(request,1400000)));
    const token=await sessionToken(body.actor_id);
    if(!token||body.workspace_id!==await getActiveWorkspaceId())return fail(403);
    const response=await fetch(new URL('/v1/chat/copies',privateCoreOrigin(process.env.PYTHON_CORE_URL??'')),{
      method:'POST',redirect:'error',cache:'no-store',body:JSON.stringify(body),
      headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
      signal:AbortSignal.any([request.signal,AbortSignal.timeout(20000)]),
    });
    if(!response.ok){await response.body?.cancel();return fail(response.status);}
    const result=JSON.parse(await boundedText(response,1450000));
    if(result.actor_id!==body.actor_id||result.workspace_id!==body.workspace_id||
      result.action!==body.action||result.id!==(body.id??null))return fail(502);
    return Response.json(result,{headers});
  }catch{return fail(503);}
}
