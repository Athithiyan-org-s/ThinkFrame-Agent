import { z } from 'zod';

export const usageTimestamp = z
  .string()
  .max(40)
  .regex(
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/,
  )
  .datetime({ offset: true });
const uuid = z.string().uuid();
const count = z.number().int().min(0).max(10000);
const token = z.string().regex(/^(0|[1-9][0-9]{0,19})$/);

export const usageState = z.enum([
  'legacy_reserved',
  'reserved',
  'claimed',
  'cancelled',
  'expired',
  'ambiguous',
  'settled',
]);

export const usageCursor = z
  .object({ reserved_at: usageTimestamp, id: uuid })
  .strict();

const usageRecord = z
  .object({
    request_id: uuid,
    reserved_at: usageTimestamp,
    lifecycle_updated_at: usageTimestamp.nullable(),
    execution_state: usageState,
    input_tokens: token.nullable(),
    output_tokens: token.nullable(),
    total_tokens: token.nullable(),
    cost_status: z.enum(['unknown', 'zero_reported', 'zero_verified']),
  })
  .strict()
  .refine((record) => {
    const values = [
      record.input_tokens,
      record.output_tokens,
      record.total_tokens,
    ];
    if (record.execution_state !== 'settled')
      return (
        record.cost_status === 'unknown' && values.every((v) => v === null)
      );
    if (
      (record.cost_status !== 'zero_reported' &&
        record.cost_status !== 'zero_verified') ||
      record.input_tokens === null ||
      record.output_tokens === null ||
      record.total_tokens === null
    )
      return false;
    if (values.some((v) => !token.safeParse(v).success)) return false;
    const total = BigInt(record.total_tokens);
    return (
      values.every(
        (v) => v !== null && BigInt(v) <= BigInt(Number.MAX_SAFE_INTEGER),
      ) &&
      total >= BigInt(record.input_tokens) &&
      total >= BigInt(record.output_tokens)
    );
  });

export const usageSummarySchema = z
  .object({
    workspace_id: uuid,
    organization_id: uuid.nullable(),
    from_reserved_at: usageTimestamp,
    to_reserved_at: usageTimestamp,
    counts: z
      .object({
        total: count,
        legacy_reserved: count,
        reserved: count,
        claimed: count,
        cancelled: count,
        expired: count,
        ambiguous: count,
        settled: count,
      })
      .strict(),
    settled_usage: z
      .object({
        input_tokens: token,
        output_tokens: token,
        total_tokens: token,
        cost_status: z.enum(['zero_reported', 'zero_verified', 'zero_mixed']),
      })
      .strict()
      .nullable(),
    quota_limit: z.null(),
    history: z.array(usageRecord).max(100),
    next_cursor: usageCursor.nullable(),
  })
  .strict()
  .refine((report) => {
    const { total, ...states } = report.counts;
    const settled = report.settled_usage;
    if (
      Object.values(states).reduce((sum, n) => sum + n, 0) !== total ||
      (states.settled === 0) !== (settled === null) ||
      report.history.length > total
    )
      return false;
    if (
      settled &&
      [settled.input_tokens, settled.output_tokens, settled.total_tokens].some(
        (v) => !token.safeParse(v).success,
      )
    )
      return false;
    if (
      settled &&
      (BigInt(settled.total_tokens) < BigInt(settled.input_tokens) ||
        BigInt(settled.total_tokens) < BigInt(settled.output_tokens))
    )
      return false;
    const seen = new Set<string>();
    const pageCounts = new Map<string, number>();
    const tokens = [BigInt(0), BigInt(0), BigInt(0)];
    for (const row of report.history) {
      const id = row.request_id.toLowerCase();
      if (seen.has(id)) return false;
      seen.add(id);
      const n = (pageCounts.get(row.execution_state) ?? 0) + 1;
      if (n > states[row.execution_state]) return false;
      pageCounts.set(row.execution_state, n);
      if (row.execution_state === 'settled') {
        if (
          [row.input_tokens, row.output_tokens, row.total_tokens].some(
            (v) => !token.safeParse(v).success,
          )
        )
          return false;
        tokens[0] += BigInt(row.input_tokens ?? '0');
        tokens[1] += BigInt(row.output_tokens ?? '0');
        tokens[2] += BigInt(row.total_tokens ?? '0');
      }
    }
    return (
      settled === null ||
      (tokens[0] <= BigInt(settled.input_tokens) &&
        tokens[1] <= BigInt(settled.output_tokens) &&
        tokens[2] <= BigInt(settled.total_tokens))
    );
  });

export type UsageSummary = z.infer<typeof usageSummarySchema>;
export type UsageCursor = z.infer<typeof usageCursor>;
