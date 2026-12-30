import Link from 'next/link';
import LocalCatalog from './local-catalog';
import {localMode} from '@/server/ai/python-local';
import ModelActions from './model-actions';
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
            Manage your personal Gemini connection. Model access depends on your workspace and provider limits.
          </p>
          <Link className="button-secondary" href="/app/ai-settings">
            Connect Gemini
          </Link>
          <ModelActions stream={Boolean(localMode())} />
        </header>
        <LocalCatalog />
      </section>
    );
  }
  return <><ModelActions stream={Boolean(localMode())} /><LocalCatalog />{process.env.PYTHON_MODEL_HUB_ENABLED === 'true' ? (
    <ModelHubClient
      preferencesEnabled={
        process.env.PYTHON_MODEL_HUB_PREFERENCES_ENABLED === 'true'
      }
    />
  ) : (
    <ModelsPreview />
  )}</>;
}

