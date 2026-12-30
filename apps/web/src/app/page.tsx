import { BrandLink } from '@/components/brand/brand-link';
import { brand } from '@/lib/brand';
import { Button } from '@ai-platform/ui';
const features = [
  ['Model choice', 'Use your authorized Gemini connection or local models.'],
  ['Agent workspace', 'Bounded execution with tools, budgets, and approvals.'],
  [
    'Unified workflows',
    'Bring conversations, knowledge, and automation together.',
  ],
];
export default function Home() {
  return (
    <main className="landing-page">
      <div className="glow" />
      <div className="landing-frame relative mx-auto flex max-w-7xl flex-col px-6 sm:px-10">
        <header className="landing-header flex items-center justify-between">
          <BrandLink />
          <div className="flex gap-3">
            <Button href="/login" variant="secondary">
              Sign in
            </Button>
            <Button href="/signup">Create account</Button>
          </div>
        </header>
        <section className="landing-hero grid flex-1 items-center">
          <div className="mx-auto w-full max-w-4xl text-center">
            <p className="eyebrow">{brand.tagline}</p>
            <h1 className="landing-heading font-semibold tracking-tight">
              Your AI stack.
              <br />
              <span className="gradient">One intelligent space.</span>
            </h1>
            <p className="landing-description text-muted mx-auto max-w-xl">
              Bring models, agents, and workflows into one workspace—designed
              for transparent capabilities, bounded execution, and control of
              your data.
            </p>
            <div className="landing-actions flex flex-wrap justify-center gap-3">
              <Button href="/signup">Get started</Button>
              <Button href="/login" variant="secondary">
                Sign in
              </Button>
            </div>
            <div className="landing-features grid text-left sm:grid-cols-3">
              {features.map(([title, desc]) => (
                <div key={title} className="border-l pl-4">
                  <h2 className="text-sm font-medium">{title}</h2>
                  <p className="text-muted text-sm">{desc}</p>
                </div>
              ))}
            </div>
          </div>
        </section>
        <footer className="landing-footer text-muted flex justify-between border-t text-xs">
          <span>Privacy, safety, and transparent execution.</span>
          <span>Early development</span>
        </footer>
      </div>
    </main>
  );
}
