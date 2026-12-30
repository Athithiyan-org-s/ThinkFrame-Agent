import { z } from 'zod';
import { readTransportJson } from '@/server/python-json';
import { configuredSameOrigin } from '@/server/request-origin';
import { createSupabaseServerClient } from '@/server/supabase/server';

const actor = z.string().uuid();
const command = z.discriminatedUnion('action', [
  z.object({action:z.literal('status'),actor}).strict(),
  z.object({action:z.literal('verify'),actor,factorId:z.string().uuid(),code:z.string().regex(/^[0-9]{6}$/)}).strict(),
  z.object({action:z.literal('others'),actor,confirm:z.literal(true)}).strict(),
]);

function reply(data:object,status=200) {
  return Response.json(data,{status,headers:{'Cache-Control':'private, no-store'}});
}

export async function POST(request:Request) {
  const origin=process.env.NEXT_PUBLIC_APP_URL;
  if (!origin || !configuredSameOrigin(request,origin)) return reply({},403);
  if (request.headers.get('content-type')?.split(';')[0].trim()!=='application/json') return reply({},415);
  try {
    const parsed=command.safeParse(await readTransportJson(request,2048));
    if (!parsed.success) return reply({},400);
    const input=parsed.data;
    const {auth}=await createSupabaseServerClient();
    const {data:{user},error}=await auth.getUser();
    if (error || !user?.email_confirmed_at || user.id!==input.actor) return reply({},401);
    const {data:{session},error:sessionError}=await auth.getSession();
    if (sessionError || !session || session.user.id!==user.id) return reply({},401);
    const verified=(user.factors??[]).filter(f=>f.status==='verified');
    const factors=verified.filter(f=>f.factor_type==='totp').map(f=>({
      id:f.id, name:f.friendly_name?.slice(0,80) || 'Authenticator',
    }));
    const assurance=await auth.mfa.getAuthenticatorAssuranceLevel(session.access_token);
    if (assurance.error || !assurance.data.currentLevel) return reply({},503);
    const elevated=assurance.data.currentLevel==='aal2';
    if (input.action==='verify') {
      if (!factors.some(f=>f.id===input.factorId)) return reply({},403);
      const result=await auth.mfa.challengeAndVerify({factorId:input.factorId,code:input.code});
      if (result.error) return reply({},result.error.status===429?429:422);
      const level=await auth.mfa.getAuthenticatorAssuranceLevel();
      if (level.error || level.data.currentLevel!=='aal2') return reply({},403);
      return reply({verified:true});
    }
    if (input.action==='others') {
      if (!elevated || !verified.length) return reply({},403);
      const result=await auth.signOut({scope:'others'});
      if (result.error) return reply({},503);
      return reply({revoked:true});
    }
    return reply({elevated,factors,count:verified.length});
  } catch {
    return reply({},503);
  }
}
