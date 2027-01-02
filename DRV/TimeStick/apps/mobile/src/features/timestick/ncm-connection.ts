import type { NetworkSnapshot } from './model';
import type { NCMTimingOptions } from './native';

export type TimingConnection = 'midi' | 'ncm';
/** Local IPv4 candidates only. Unclassified links require native endpoint-scoped wired proof before any timing datagram. */
export function ncmInterfaces(snapshot: NetworkSnapshot | null) {
  return (snapshot?.interfaces ?? []).filter(item => (item.type === 'wired' || item.type === 'unclassified' || item.type === undefined) && item.isUp && item.isRunning)
    .map(item => ({ name: item.name, verifiedWired: item.type === 'wired', addresses: item.addresses.filter(ncmLocalAddress) }))
    .filter(item => item.addresses.length > 0);
}
export function ncmLocalAddress(address: string) {
  const parts = address.split('.');
  return parts.length === 4 && parts.every(part => /^(0|[1-9]\d{0,2})$/.test(part) && Number(part) <= 255) &&
    parts[0] === '169' && parts[1] === '254' && address !== '169.254.100.1' && address !== '169.254.0.0' && address !== '169.254.255.255';
}
export function validateNCMOptions(options: NCMTimingOptions, snapshot: NetworkSnapshot | null): NCMTimingOptions {
  if (!ncmInterfaces(snapshot).some(item => item.name === options.interfaceName && item.addresses.includes(options.localIPv4))) {
    throw new Error('Select a current wired interface and its IPv4 address. Refresh interfaces after reconnecting Time Stick.');
  }
  const mac = options.deviceMAC.trim().toLowerCase();
  if (!/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(mac) || (parseInt(mac.slice(0, 2), 16) & 1) || mac === '00:00:00:00:00:00') {
    throw new Error('Enter the physical Time Stick MAC address, using six colon-separated hexadecimal pairs.');
  }
  return { ...options, deviceMAC: mac };
}
