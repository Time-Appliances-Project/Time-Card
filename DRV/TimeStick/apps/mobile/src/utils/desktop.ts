type DesktopWindow = Window & { __TAURI_INTERNALS__?: { invoke<T>(command: string, args: Record<string, unknown>): Promise<T> } };
export const isDesktop = () => typeof window !== 'undefined' && !!(window as DesktopWindow).__TAURI_INTERNALS__;
export function desktopInvoke(method: string, argument: string): Promise<string> {
  const ipc = typeof window !== 'undefined' && (window as DesktopWindow).__TAURI_INTERNALS__;
  if (!ipc) return Promise.reject(new Error('The Time Stick desktop bridge is unavailable.'));
  return ipc.invoke<string>('timestick', { method, argument });
}
