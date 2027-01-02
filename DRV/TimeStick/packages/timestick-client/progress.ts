import type { MIDITimingStatus } from './types';
import { midiStamp, timingExchanges } from './measurements';
import { validGrandmasterRecord } from './gm-wire';

const number = (n: number | undefined, signed = false) => Number.isFinite(n) ? `${signed && n! >= 0 ? '+' : ''}${n!.toFixed(1)}` : '?';
const clock = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' });
const time = (iso?: string) => iso && Number.isFinite(Date.parse(iso)) ? clock.format(new Date(iso)) : '--:--:--';

/** A bounded view of native acknowledgments and completed, validated exchanges. */
export function ptpProgressRows(status: MIDITimingStatus | null) {
  const rows: { key: string; at: number; text: string }[] = [];
  for (const e of status?.controlEvents ?? []) {
    if (!Number.isInteger(e.sequence) || !Number.isInteger(e.generation) || !Number.isInteger(e.result) || !Number.isInteger(e.error)) continue;
    if (e.profile === 'HostClock' && e.operation >= 8 && e.result === 0 && e.error === 0) continue;
    if (e.operation === 4 && e.result === 0 && e.error === 0 && e.armed && e.phase === 2) continue; // Successful lease renewal is not PTP progress.
    const role = e.profile === 'HostClock' ? 'host clock' : e.profile === 'HardwareGM' ? 'grandmaster' : 'follower';
    const state = e.error === 2 && e.operation === 4 ? 'PTP startup timed out: Ethernet link unavailable or unsupported speed (firmware error 2)' :
      e.error === 41 ? `${role === 'grandmaster' ? 'local PTP clock read' : 'local Delay_Req TX timestamp validation'} failed (firmware error 41; command ${e.operation}, status ${e.result})` :
      e.error || e.result ? `command ${e.operation} rejected: status ${e.result}, error ${e.error}` :
      e.operation === 3 ? (e.nominalAndBuffersRestored && !e.armed ? 'STOP acknowledged, hardware idle' : 'STOP replied, cleanup pending') :
      e.operation === 5 ? `exchange rate ${e.exchangeRateHz ?? '?'} Hz acknowledged` :
      e.armed ? e.profile === 'HostClock' ? (e.phase === 2 ? 'Clock bridge running' : 'Clock bridge starting') : e.phase === 2 ? 'PTP engine active, awaiting completed exchange' : 'START acknowledged, waiting for link' :
      e.nominalAndBuffersRestored ? (e.phase === 9 ? 'STOPPED, hardware idle' : 'IDLE, controls identified') : 'waiting for device cleanup';
    rows.push({ key: `c:${e.sequence}:${e.phase}:${e.result}:${e.error}`, at: Date.parse(e.receivedAt ?? '') || 0,
      text: `${time(e.receivedAt)}  ${role} [${e.generation}]  ${state}` });
  }
  // Use exactly the validated, deduplicated measurements shown in the graphs.
  for (const e of timingExchanges(status?.exchanges)) {
    rows.push({ key: `f:${e.generation}:${e.syncSequence}:${e.delaySequence}:${midiStamp(e.t3)}`, at: Date.parse(e.receivedAt ?? '') || 0,
      text: `${time(e.receivedAt)}  follower [${e.generation}]  offset ${number(e.offsetNanoseconds, true)} ns  delay ${number(e.meanPathDelayNanoseconds)} ns  freq ${number(e.acknowledgedCorrectionPPB, true)} ppb  seq ${e.syncSequence}/${e.delaySequence}` });
  }
  for (const e of status?.grandmaster?.snapshots ?? []) {
    if (!validGrandmasterRecord(e) || !e.hardwareTimestampClaims) continue;
    rows.push({ key: `g:${e.generation}:${e.sequence}`, at: Date.parse(e.receivedAt ?? '') || 0,
      text: `${time(e.receivedAt)}  grandmaster [${e.generation}]  Sync ${e.syncTimestampCount}  Follow_Up ${e.followUpDMACompletions}  Delay_Req ${e.delayRequestTimestampCount}  Delay_Resp ${e.delayResponseDMACompletions}  T1 ${midiStamp(e.t1) ?? '?'}  T4 ${midiStamp(e.t4) ?? '?'}` });
  }
  const seen = new Set<string>();
  return rows.sort((a, b) => a.at - b.at).filter(row => !seen.has(row.key) && !!seen.add(row.key)).slice(-120);
}
