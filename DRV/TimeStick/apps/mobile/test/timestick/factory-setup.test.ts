import { describe, expect, it } from 'vitest';
import { factorySetupAction, type FactorySetupDevice } from '../../src/features/timestick/factory-setup';

const device = (state: FactorySetupDevice['state'], version: string): FactorySetupDevice => ({
  id: '123:456', serial: 'NEWUNIT1', mac: '02:11:22:33:44:55', location: 1, state, version,
});
describe('factory setup actions', () => {
  it('offers setup for descriptor-identified Ethernet mode, pending native firmware validation', () => {
    expect(factorySetupAction(device('needs-identification', 'unidentified'))).toBe('Install recovery 71 and firmware 74 beta');
    expect(factorySetupAction(device('needs-identification', '010209ff'))).toBeNull();
  });
  it('offers the included install only for the supported factory version', () => {
    expect(factorySetupAction(device('factory', '010209a0'))).toBe('Install recovery 71 and firmware 74 beta');
    expect(factorySetupAction(device('factory', '010209a4'))).toBeNull();
  });
  it('offers verification for current firmware and no install for unknown or inconsistent states', () => {
    expect(factorySetupAction(device('installed', '01027fb5'))).toBe('Verify installed firmware');
    expect(factorySetupAction(device('installed', '01027fb1'))).toBe('Verify installed firmware');
    expect(factorySetupAction(device('installed', '01027fb4'))).toBe('Verify installed firmware');
    expect(factorySetupAction(device('factory', '01027fb4'))).toBeNull();
    expect(factorySetupAction(device('installed', '010209a0'))).toBeNull();
    expect(factorySetupAction(device('unsupported', '01027fb1'))).toBeNull();
  });
});
