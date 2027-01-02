import { NetworkSnapshot } from './model';

export function diagnosticReport(snapshots: NetworkSnapshot[], baseline: string[] | null, includeAddresses: boolean) {
  return {
    version: 1, source: 'native-interface-diagnostics', exportedAt: new Date().toISOString(),
    addressesIncluded: includeAddresses, baseline,
    note: 'Interface names and flags do not establish device identity, RJ45 carrier, timing support, or synchronization.',
    snapshots: snapshots.slice(-100).map((s) => ({ ...s, interfaces: s.interfaces.map((i) => ({
      ...i, addressCount: i.addresses.length, addresses: includeAddresses ? [...i.addresses] : [],
    })) })),
  };
}
