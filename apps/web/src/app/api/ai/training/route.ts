import {createSupabaseServerClient} from '@/server/supabase/server';
import {configuredSameOrigin} from '@/server/request-origin';
import {boundedText} from '@/server/ai/python-offline';
import {privateCoreOrigin} from '@/server/python-core';
import {trainingCommand,confirmedTraining} from '@/lib/training';

const headers={'Cache-Control':'no-store','Referrer-Policy':'no-referrer'};
function fail(status:number){
  return Response.json({error:'Training operation is unconfirmed. Read the same job before reviewing another submission.'},{status,headers});
}

export async function POST(request:Request){
  if(!configuredSameOrigin(request,process.env.NEXT_PUBLIC_APP_URL))return fail(403);
  if(request.headers.get('content-type')?.split(';')[0]?.trim()!=='application/json')return fail(400);
  try{
    const parsed=trainingCommand.safeParse(JSON.parse(await boundedText(request,2048)));
    if(!parsed.success)return fail(400);
    const command=parsed.data;
    const client=await createSupabaseServerClient();
    const {data:{user},error}=await client.auth.getUser();
    if(error||!user?.email_confirmed_at)return fail(401);
    if(request.headers.get('X-ThinkFrame-Actor')!==user.id)return fail(403);
    const {data:{session},error:sessionError}=await client.auth.getSession();
    if(sessionError||session?.user.id!==user.id)return fail(401);
    // Current membership, operator activation, reviewed profile identity and
    // authoritative resource admission remain in Python/PostgreSQL.
    const response=await fetch(new URL('/v1/training',privateCoreOrigin(process.env.PYTHON_CORE_URL??'')),{
      method:'POST',redirect:'error',cache:'no-store',body:JSON.stringify(command),
      headers:{Authorization:'Bearer '+session.access_token,'Content-Type':'application/json'},
      signal:AbortSignal.any([request.signal,AbortSignal.timeout(20000)]),
    });
    if(response.status!==200){
      await response.body?.cancel();
      return fail([400,401,403,404,409,413,422,429,504].includes(response.status)?response.status:503);
    }
    const data=await confirmedTraining(JSON.parse(await boundedText(response,2097152)),command.workspace_id.toLowerCase(),user.id,command);
    return Response.json({data},{headers});
  }catch{return fail(503);}
}
