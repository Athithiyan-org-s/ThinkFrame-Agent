import { z } from 'zod';

export const researcher = z
  .object({
    actor_id: z.string().uuid(),
    workspace_id: z.string().uuid(),
    revision: z.number().int().nonnegative(),
    researcher: z
      .string()
      .regex(/^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$/)
      .nullable(),
    linked_at: z.string().datetime({ offset: true }).nullable(),
    authorize_url: z.string().max(2048).nullable(),
    works: z
      .array(
        z
          .object({
            title: z.string().min(1).max(240),
            doi: z
              .string()
              .regex(/^10\.[0-9]{4,9}\/[A-Za-z0-9][A-Za-z0-9._():;-]{0,159}$/),
          })
          .strict(),
      )
      .max(10)
      .nullable(),
    next_cursor: z
      .string()
      .min(1)
      .max(2048)
      .regex(/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$/)
      .nullable(),
  })
  .strict()
  .refine((row) => Boolean(row.researcher) === Boolean(row.linked_at))
  .refine((row) => row.works !== null || row.next_cursor === null);
export type Researcher = z.infer<typeof researcher>;
