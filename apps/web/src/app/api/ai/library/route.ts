import { dataProfile, groupedTable } from '@/lib/local-ai';
import { createHash } from 'node:crypto';
import { z } from 'zod';
import {
  deliveryCommand,
  inboxSchema,
  boardAction,
  confirmedBoardView,
  libraryCommand,
  versions,
  installationCommand as installations,
  confirmedInstallationCatalog,
  templateReviewCommand,
  confirmedTemplateReview,
} from '@/lib/library';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { marketplaceCommand, confirmedMarketplace } from '@/lib/marketplace';

const documentCommand = z.object({
  operation: z.literal('export_document'),
  kind: z.literal('artifact'),
  workspace_id: z.string().uuid(),
  id: z.string().uuid(),
  revision: z.number().int().min(1).max(100),
  format: z.enum(['pdf', 'docx', 'xlsx', 'pptx']),
}).strict();

const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) =>
  Response.json(
    { error: 'Library operation unavailable' },
    { status, headers },
  );

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers.get('content-type')?.split(';')[0]?.trim() !==
    'application/json'
  )
    return fail(400);
  try {
    const cmd = libraryCommand
      .or(z.object({operation:z.literal('profile_csv'),workspace_id:z.string().uuid(),csv:z.string().min(1).max(16384)}).strict())
      .or(z.object({operation:z.literal('group_csv'),workspace_id:z.string().uuid(),csv:z.string().min(1).max(16384),group_by:z.string().min(1).max(40),measure:z.string().min(1).max(40)}).strict())
      .or(documentCommand)
      .or(boardAction)
      .or(deliveryCommand)
      .or(installations)
      .or(templateReviewCommand)
      .or(marketplaceCommand)
      .parse(JSON.parse(await boundedText(request, 65536)));
    const client = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    if (cmd.operation === 'restore_document' && cmd.actor_id !== user.id) return fail(403);
    if (cmd.operation === 'board' && !['list', 'read'].includes(cmd.action) &&
        request.headers.get('X-ThinkFrame-Actor') !== user.id) return fail(403);
    const {
      data: { session },
      error: sessionError,
    } = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const response = await fetch(
      new URL(
        '/v1/library',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        body: JSON.stringify(cmd),
        redirect: 'error',
        cache: 'no-store',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
      },
    );
    if (response.status !== 200) {
      await response.body?.cancel();
      return fail(
        [400, 401, 403, 404, 409, 413, 422, 429].includes(response.status)
          ? response.status
          : 503,
      );
    }
    if (cmd.operation === 'group_csv') {
      const table = groupedTable.parse(JSON.parse(await boundedText(response, 196608)));
      if (table.group_by !== cmd.group_by || table.measure !== cmd.measure) return fail(502);
      return Response.json(table, {headers});
    }
    if (cmd.operation === 'profile_csv')
      return Response.json(dataProfile.parse(JSON.parse(await boundedText(response, 16384))), {headers});
    if (cmd.operation === 'export_document') {
      const receipt = documentCommand.extend({
        actor_id: z.string().uuid(), sha256: z.string().regex(/^[a-f0-9]{64}$/),
        data: z.string().min(1).max(524288),
      }).parse(JSON.parse(await boundedText(response, 525312)));
      if (receipt.actor_id !== user.id || receipt.workspace_id !== cmd.workspace_id ||
          receipt.id !== cmd.id || receipt.revision !== cmd.revision || receipt.format !== cmd.format)
        return fail(502);
      const bytes = Buffer.from(receipt.data, 'base64');
      const signature = cmd.format === 'pdf' ? '%PDF-' : 'PK\x03\x04';
      if (bytes.toString('base64') !== receipt.data ||
          bytes.subarray(0, signature.length).toString('latin1') !== signature ||
          createHash('sha256').update(bytes).digest('hex') !== receipt.sha256) return fail(502);
      return new Response(new Uint8Array(bytes), { headers: {
        ...headers, 'Content-Type': 'application/octet-stream', 'X-Content-Type-Options': 'nosniff',
        'Content-Disposition': `attachment; filename="thinkframe-v${cmd.revision}.${cmd.format}"`,
      }});
    }
    if (cmd.operation === 'installations') {
      const data = confirmedInstallationCatalog(JSON.parse(await boundedText(response, 1048576)),
        cmd.workspace_id.toLowerCase(), user.id, cmd.kind, cmd.change);
      return Response.json({ data }, { headers });
    }
    if (cmd.operation === 'template_review') {
      const data = confirmedTemplateReview(JSON.parse(await boundedText(response, 65536)), cmd, user.id);
      return Response.json({ data }, { headers });
    }
    if (cmd.operation === 'marketplace_governance') {
      const data = confirmedMarketplace(JSON.parse(await boundedText(response, 2 * 1024 * 1024)), cmd, user.id);
      return Response.json({ data }, { headers });
    }
    if (cmd.operation === 'delivery') {
      const data = inboxSchema.parse(
        JSON.parse(await boundedText(response, 262144)),
      );
      if (
        data.workspace_id !== cmd.workspace_id.toLowerCase() ||
        data.actor_id !== user.id ||
        (data.body !== undefined && cmd.action !== 'review') ||
        (cmd.action !== 'list' &&
          (data.entries.length !== 1 ||
            data.entries[0]?.id !== cmd.id.toLowerCase())) ||
        data.entries.some(
          (row) =>
            row.workspace_id !== data.workspace_id ||
            (!data.admin && row.author !== user.id),
        )
      )
        return fail(502);
      const row = data.entries[0];
      if (
        cmd.action === 'request' &&
        (!row ||
          row.author !== user.id ||
          row.artifact !== cmd.artifact.toLowerCase() ||
          row.revision !== cmd.revision ||
          row.host !== cmd.host ||
          row.objective_id !== cmd.objective_id?.toLowerCase() ||
          row.agent_id !== cmd.agent_id ||
          row.external_action !== cmd.external_action)
      )
        return fail(502);
      if (
        'digest' in cmd &&
        (!row ||
          row.digest !== cmd.digest ||
          row.host !== cmd.host ||
          row.binding_digest !== cmd.binding_digest ||
          row.external_action !== cmd.external_action)
      )
        return fail(502);
      return Response.json({ data }, { headers });
    }
    if (cmd.operation === 'board') {
      const data = confirmedBoardView(JSON.parse(await boundedText(response, 2 * 1024 * 1024)), cmd, user.id);
      return Response.json({ data }, { headers });
    }

    const data = versions.parse(
      JSON.parse(await boundedText(response, 2 * 1024 * 1024)),
    );
    if (cmd.operation === 'restore_document' && (data.length !== 1 || data[0].published ||
        data[0].revision !== cmd.revision + 1 || data[0].restore)) return fail(502);
    if (data.some(row => row.restore && (cmd.operation !== 'history' || row.kind !== 'artifact' ||
        row.restore.revision <= row.revision || row.published))) return fail(502);
    if (
      data.some(
        (row) =>
          row.workspace_id !== cmd.workspace_id.toLowerCase() ||
          row.kind !== cmd.kind ||
          ('id' in cmd && row.id !== cmd.id.toLowerCase()) ||
          (cmd.operation === 'market'
            ? !row.published
            : row.actor_id !== user.id),
      )
    )
      return fail(502);
    return Response.json({ data }, { headers });
  } catch {
    return fail(503);
  }
}
