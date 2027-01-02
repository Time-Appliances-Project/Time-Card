import { recordedServoName } from "../../../../../packages/timestick-client/app-servo";
import { View } from 'react-native';
import { useState } from 'react';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, Panel, labStyles as s } from './components';
import { CockpitDiagram, CockpitTimestamps } from './cockpit-diagram';
import { TelemetryDashboard } from './telemetry-dashboard';
import { midiDashboard } from './midi-data';
import { MIDITimingControls } from './midi-timing-panel';
import { palette } from '@/theme/tokens';
import { midiSession } from './midi-session';
import type { MIDITimingStatus, MIDIRole } from './native';
import type { MIDITimingController } from './use-midi-timing';
import { PTPProgressPanel } from './ptp-progress-panel';
import { MIDIGMDashboard } from './midi-gm-panel';

export function MIDITimingDashboard({ controller, fullScreen, onToggleFullScreen, saved }: {
  saved?: MIDITimingStatus | null; controller: MIDITimingController; fullScreen: boolean; onToggleFullScreen: () => void;
}) {
  const model = midiDashboard(saved ?? controller.status);
  const [recorded, setRecorded] = useState<{ session?: string; role: MIDIRole }>({ role: 'follower' });
  const recordedRoles = saved?.recordedRoles ?? (saved?.grandmaster ? ['grandmaster' as const] : ['follower' as const]);
  const recordedRole = recorded.session === saved?.sessionID && recordedRoles.includes(recorded.role) ? recorded.role : recordedRoles[0] ?? 'follower';
  const grandmaster = saved ? recordedRole === 'grandmaster' : midiSession(controller.status).grandmaster;
  const servoRuns = (saved ?? controller.status)?.appServoRuns;
  const servoRun = servoRuns?.find(run => run.generation === model.latest?.generation);
  const omitted = grandmaster ? saved?.grandmaster?.droppedSnapshots ?? 0 : saved?.droppedExchanges ?? 0;
  return <View style={{ gap: 16 }}>
    <View style={s.row}><Text accessibilityRole="header" style={[s.heroTitle, { color: palette.ink }]}>PTP dashboard</Text>
      <ActionButton label={fullScreen ? 'Exit full screen' : 'Full screen'} kind="secondary" onPress={onToggleFullScreen} /></View>
    {!saved ? <MIDITimingControls controller={controller} /> : null}
    {saved && recordedRoles.length > 1 ? <Choices label="Recorded role" value={recordedRole} values={recordedRoles.map(value => ({ value, label: value === 'grandmaster' ? 'Grandmaster timestamps' : 'Follower measurements' }))}
      onChange={role => setRecorded({ session: saved.sessionID, role })} /> : null}
    <Text accessibilityLiveRegion="polite" style={s.body}>{saved ? 'Saved hardware session. Viewing this recording does not change the connected device.' : `${midiSession(controller.status).label}. ${controller.message}`}</Text>
    {saved && omitted > 0 ? <Text style={s.body}>This recording omits {omitted.toLocaleString()} older {grandmaster ? 'grandmaster snapshots' : 'follower exchanges'} because of retention limits.</Text> : null}
    {grandmaster ? <MIDIGMDashboard status={saved ?? controller.status} /> : <>
    <TelemetryDashboard key={(saved ?? controller.status)?.sessionID ?? 'none'} samples={model.samples} source="hardware"
      running={model.live} servoName={recordedServoName(servoRuns, model.latest?.generation, (saved ?? controller.status)?.control?.profile === 'AppServo')}
      lockThresholdNs={0} reportsLock={servoRun?.recordsLock} recordedLockSeconds={servoRun?.firstLockSeconds} />
    <Panel title="Timestamp Exchange" detail={model.latest ? `Domain ${model.latest.domain} · Sync ${model.latest.syncSequence} · Delay ${model.latest.delaySequence}` : 'Waiting for a completed hardware exchange'}>
      <CockpitDiagram exchange={model.exchange} source="hardware" completedOnly />
      <CockpitTimestamps exchange={model.exchange} source="hardware" />
      <Text style={s.body}>T2 and T3 are the follower Time Stick MAC timestamps. T1 and T4 are reported by its grandmaster; the grandmaster’s own report establishes their capture source. Absolute timing accuracy and lock are not evaluated.</Text>
    </Panel>
    </>}
    <PTPProgressPanel status={saved ?? controller.status} />
  </View>;
}
