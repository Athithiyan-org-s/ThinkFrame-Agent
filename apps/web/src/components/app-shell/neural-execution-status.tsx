import type { NeuralExecutionFacts } from '@/lib/workflows';

export default function NeuralExecutionStatus({ facts, job }: { facts?: NeuralExecutionFacts | null; job?: string }) {
  if (!facts || facts.job_id !== job) return <p>Independent process release information unavailable.</p>;
  const label = (state: string) => state.replaceAll('_', ' ');
  return <div aria-label="Durable execution evidence">
    <p>Processing: {label(facts.processing_state)} · Release: {label(facts.release_state)}</p>
    <p>Publication: {label(facts.publication_state)} · Settlement: {label(facts.settlement_state)}</p>
    <p>{facts.confirmed_attempts} of {facts.attempts} attempts have confirmed release · {facts.primary_holds} primary and {facts.delegated_holds} delegated holds retained.</p>
    {facts.reconciliation_required && <p>Reconciliation required. This is not evidence of native process failure or release.</p>}
    {facts.replacement_state === 'review_required' && <p>Fresh exact replacement review is available. This is not a retry of the prior attempt.</p>}
    {facts.replacement_state === 'blocked' && <p>Replacement is not authorized. Do not retry this attempt.</p>}
  </div>;
}
