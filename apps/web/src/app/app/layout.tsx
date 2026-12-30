import { workspaceCapabilities } from '@/server/ai/workspace-capabilities';
import { redirect } from 'next/navigation';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { AppShell } from '@/components/app-shell/app-shell';

export default async function AppLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) redirect('/login');
  if (!user.email_confirmed_at) redirect('/auth/error?reason=unverified');

  return <AppShell key={user.id} actor={user.id} capabilities={workspaceCapabilities()} userEmail={user.email || ''}>{children}</AppShell>;
}
