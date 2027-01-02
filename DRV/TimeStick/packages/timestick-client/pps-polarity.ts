export const defaultPPSEdge = '1';

export function ppsEdgeLabel(mode: 'input' | 'output', devicePolarity: number): string {
  const edge = devicePolarity === 1 ? 'Rising edge' : 'Falling edge';
  return mode === 'output' ? `${edge} on the second` : edge;
}

export function ppsEdgeChoices(mode: 'input' | 'output') {
  return [
    { value: defaultPPSEdge, label: ppsEdgeLabel(mode, 1) },
    { value: '0', label: ppsEdgeLabel(mode, 0) },
  ] as const;
}
