/** A visible Mac workspace can keep monitoring while another window has focus. */
export function timeStickActivityAllowsWork(state: string | null, macCatalyst: boolean): boolean {
  return state === 'active' || (macCatalyst && state === 'inactive');
}
