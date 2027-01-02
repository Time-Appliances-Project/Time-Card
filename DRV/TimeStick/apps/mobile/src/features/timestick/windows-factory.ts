import type { TimeStickClient } from '../../../../../packages/timestick-client/client';
import type { FactorySetupProgress } from './factory-setup';

export async function verifyWindowsFactoryBoot(client: TimeStickClient, id: string): Promise<FactorySetupProgress> {
  const match=/^verify:([A-Fa-f0-9]{8}):([0-9a-f]{12})$/.exec(id);
  if (!match || client.status().connected) throw new Error('Disconnect the active timing session before verifying the new stick.');
  const serial=match[1], mac=match[2].match(/../g)!.join(':');
  const ports=(await client.sources()).filter(p=>p.name.endsWith('('+serial+')'));
  if (ports.length!==1) throw new Error('The selected stick has no unique Windows MIDI port. Release USB sharing and check the timing USB driver.');
  await client.connect(ports[0].id);
  try {
    const result=await client.firmwareInfo();
    if (result.status!=='available') throw new Error(result.reason);
    const d=result.device;
    if (d.serial!==serial || d.mac!==mac || d.model!=='TimeStick3' || d.hardwareRevision!=='V3' || d.chip!=='AX88279A' ||
      d.bootState!=='confirmed' || d.confirmedReleaseCounter!==22 || d.releaseCounter!==22 || d.imageVersion!=='1.0.0-beta.74' ||
      d.imageSHA256!=='7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6' || d.confirmedImageSHA256!==d.imageSHA256 ||
      d.recoveryImageSHA256!=='11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7') throw new Error('Live firmware, recovery, or identity does not match the installation receipt.');
    return {state:'complete',busy:false,progress:100,passed:true,bootVerified:true,identityPreserved:true,needsReconnect:false,serial,
      message:serial+': verified running firmware 74, confirmed counter 22, MAC and serial.'};
  } finally {await client.disconnect();}
}
