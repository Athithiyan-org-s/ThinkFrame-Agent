import LocalCatalog from './local-catalog';
import Link from 'next/link';
import ModelsPreview from './models-preview';
import ModelHubClient from './model-hub';

export const dynamic = 'force-dynamic';

export default function ModelsPage() {
  if (process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true') {
    return (
      <section className="app-page">
        <header className="dashboard-welcome">
          <p className="page-eyebrow">AI models</p>
          <h2>Google Gemini</h2>
          <p>
            Phase 06 uses one configured Gemini model with your own API key.
            Inference remains disabled until free-tier verification is complete.
          </p>
          <Link className="button-secondary" href="/app/ai-settings">
            Connect Gemini
          </Link>
          <Link className="button-secondary" href="/app/training">Review registered local training</Link>
        </header>
        <LocalCatalog />
      </section>
    );
  }
  return <><LocalCatalog /><Link className="button-secondary" href="/app/training">Managed local training and retained jobs</Link>{process.env.PYTHON_MODEL_HUB_ENABLED === 'true' ? (
    <ModelHubClient
      preferencesEnabled={
        process.env.PYTHON_MODEL_HUB_PREFERENCES_ENABLED === 'true'
      }
    />
  ) : (
    <ModelsPreview />
  )}</>;
}
