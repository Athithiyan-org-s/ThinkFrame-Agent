import type {DirectResult} from '@/lib/local-ai';

export type References = Pick<DirectResult,'documents'|'memory_ids'>;

export function ContextReferences({direct}:{direct:References}) {
  return (direct.documents.length > 0 || direct.memory_ids.length > 0) ? (
            <section>
              <h3>Context references</h3>
              {direct.documents.map((ref) => (
                <p key={ref.document_id + ref.ordinal}>
                  Document {ref.document_id} · revision {ref.revision} · excerpt{' '}
                  {ref.ordinal}
                </p>
              ))}
              {direct.memory_ids.map((id) => (
                <p key={id}>Memory {id}</p>
              ))}
            </section>
          ) : null;
}
