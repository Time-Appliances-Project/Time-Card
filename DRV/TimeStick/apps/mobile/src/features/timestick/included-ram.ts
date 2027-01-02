import firmware from '../../../assets/timestick/timing-firmware.json';

// This signed package executes only on the external accessory. Every selection
// and load still passes the existing native signature and device checks.
export const INCLUDED_RAM_PACKAGE_SHA256 = '0731f2048b0c483c58c7456ea036f520d234a5018f80560966c46955ce1bae9f';
export const INCLUDED_RAM_PAYLOAD_SHA256 = 'addb766010b44dbea6991bcfacdde418ac5bab2b99dc58af57d36afdd6a25794';
export function includedRAMPackage(): string { return JSON.stringify(firmware); }
