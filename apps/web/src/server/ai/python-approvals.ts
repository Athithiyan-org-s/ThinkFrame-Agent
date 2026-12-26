import 'server-only';
export function approvalsAvailable() {
  return process.env.THINKFRAME_APPROVALS_ENABLED === 'true';
}
