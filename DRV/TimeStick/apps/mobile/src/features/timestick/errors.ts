/** Show the actionable native cause; the original error stays in diagnostic receipts. */
export function timeStickErrorMessage(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error);
  const cause = raw.split(/\n(?:→\s*)?Caused by:\s*/).at(-1) ?? raw;
  return cause.replace(/^\w*Exception:\s*/, '').replace(/\s+\(at [^\n]+\.swift:\d+\)\s*$/, '').trim() || 'Time Stick could not complete this action. Reconnect and try again.';
}
