/** Validate the configured public origin instead of Next's internal URL. */
export function configuredSameOrigin(request: Request, appUrl?: string) {
  try {
    const expected = new URL(appUrl ?? '');
    if (
      !['http:', 'https:'].includes(expected.protocol) ||
      expected.username ||
      expected.password ||
      expected.pathname !== '/' ||
      expected.search ||
      expected.hash
    )
      return false;
    return request.headers.get('origin') === expected.origin;
  } catch {
    return false;
  }
}
