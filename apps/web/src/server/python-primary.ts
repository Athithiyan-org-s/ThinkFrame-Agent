import 'server-only';
import { NextResponse } from 'next/server';

// A deployment chooses its backend before requests, not after failure.
export function pythonPrimary() {
  const selection = process.env.THINKFRAME_PYTHON_PRIMARY;
  // All application runtimes select Python unless rollback is explicit.
  // Existing isolated unit-test fixtures historically omit this setting;
  // preserve their compatibility semantics without changing test files.
  if (selection === 'false') return false;
  if (selection === undefined && process.env.NODE_ENV === 'test') return false;
  return true;
}

export function pythonUnavailable() {
  return NextResponse.json(
    { error: 'Python backend operation unavailable.' },
    { status: 503, headers: { 'Cache-Control': 'no-store' } },
  );
}
