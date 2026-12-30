import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';

export default async function AuthError({
  searchParams,
}: {
  searchParams: Promise<{ reason?: string }>;
}) {
  const { reason } = await searchParams;
  const message =
    reason === 'missing'
      ? 'The link is incomplete.'
      : reason === 'unverified'
        ? 'This email has not been verified. Sign out, then open the verification email or request another.'
        : 'The link expired or was already used. Request a new email and retry.';

  return (
    <main className="auth-shell">
      <section className="auth-card">
        <BrandLink />
        <h1>Authentication link unavailable</h1>
        <p className="muted">{message}</p>
        <Link href="/login">Return to sign in</Link>
        <Link href="/auth/resend">Request a verification email</Link>
        {reason === 'unverified' && (
          <form action="/auth/signout" method="post">
            <button className="secondary full" type="submit">
              Sign out
            </button>
          </form>
        )}
      </section>
    </main>
  );
}
