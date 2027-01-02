export type FactorySetupDevice = {
  id: string; serial: string; mac: string; version: string; location: number; detail?: string;
  state: 'factory' | 'needs-identification' | 'installed' | 'unsupported';
};
export type FactorySetupSnapshot = {
  available: boolean; devices: FactorySetupDevice[]; reason?: string;
};
export type FactorySetupProgress = {
  available?: boolean; busy?: boolean; state: string; message: string; progress: number;
  passed?: boolean; backupSaved?: boolean; alreadyInstalled?: boolean; identityPreserved?: boolean;
  needsReconnect?: boolean; flashVerified?: boolean; bootVerified?: boolean; serial?: string;
};

export function factorySetupAction(device: FactorySetupDevice): string | null {
  if ((device.state === 'needs-identification' && device.version === 'unidentified') ||
      (device.state === 'factory' && device.version === '010209a0')) return 'Install recovery 71 and firmware 74 beta';
  if (device.state === 'installed' && ['01027fb6', '01027fb5', '01027fb4', '01027fb1'].includes(device.version)) return 'Verify installed firmware';
  return null;
}
