import { useState } from 'react';
import { View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { appServoConfigKey, appServoNames, defaultAppServo, validateAppServo, type AppServoConfig, type AppServoKind } from '../../../../../packages/timestick-client/app-servo';
import { Choices, Disclosure, Numeric, labStyles as s } from './components';
import type { MIDITimingController } from './use-midi-timing';
import { midiSession } from './midi-session';

export function ServoSettings({ config, busy, apply }: { config: AppServoConfig; busy: boolean; apply: (config: AppServoConfig) => void }) {
  const [draft, setDraft] = useState(config);
  const set = (key: keyof AppServoConfig, value: number | AppServoKind) => setDraft(current => ({ ...current, [key]: value }));
  let invalid: string | null = null;
  try { validateAppServo(draft); } catch (error) { invalid = error instanceof Error ? error.message : 'Invalid settings.'; }
  const changed = appServoConfigKey(draft) !== appServoConfigKey(config);
  const numeric = (key: Exclude<keyof AppServoConfig, 'kind'>, label: string, hint: string) =>
    <Numeric label={label} value={draft[key]} hint={hint} disabled={busy} onChange={value => set(key, value)} />;
  return <View style={{ gap: 12 }}>
    <Choices label="App servo" value={draft.kind} disabled={busy} onChange={kind => set('kind', kind)}
      values={(Object.keys(appServoNames) as AppServoKind[]).map(value => ({ value, label: appServoNames[value] }))} />
    {numeric('kp', 'Phase gain (1/s)', '0 to 10. The app bounds gain for the actual sample interval.')}
    {draft.kind === 'pi' || draft.kind === 'adaptive' ? numeric('ki', 'Integral gain (1/s²)', '0 to 10. Includes anti-windup at correction limits.') : null}
    {draft.kind === 'linreg' ? numeric('window', 'Regression window (samples)', '4 to 128 accepted exchanges.') : null}
    {draft.kind === 'kalman' || draft.kind === 'adaptive' ? numeric('measurementNoiseNs', 'Measurement noise (ns)', '0.1 to 1,000,000. Standard deviation.') : null}
    {draft.kind === 'kalman' ? numeric('processNoisePpb', 'Frequency process noise (ppb/√s)', '0.001 to 100,000. Drift random-walk intensity.') : null}
    {numeric('maxPpb', 'Frequency limit (ppb)', '1 to 100,000. Absolute correction bound.')}
    {numeric('maxStepPpb', 'Correction step limit (ppb/exchange)', '1 to 10,000, up to the frequency limit.')}
    {numeric('outlierNs', 'Offset rejection limit (ns)', '1 to 1,000,000. A rejected measurement stops the app servo.')}
    {numeric('lockThresholdNs', 'Offset threshold (ns)', 'For the stability indicator only; does not establish absolute accuracy.')}
    {numeric('lockSamples', 'Consecutive samples within threshold', '1 to 1,000. This indicator is not independent lock verification.')}
    {invalid ? <Text accessibilityLiveRegion="polite" style={s.body}>{invalid}</Text> : changed ? <Text style={s.body}>Changes are pending. Apply settings before starting the next run.</Text> : <Text style={s.body}>These settings are saved for the next follower run.</Text>}
    <View style={s.wrap}>
      <ActionButton label="Apply servo settings" disabled={busy || !!invalid || !changed} onPress={() => apply(draft)} />
      <ActionButton label="Restore defaults" kind="secondary" disabled={busy} onPress={() => setDraft({ ...defaultAppServo, kind: draft.kind })} />
    </View>
  </View>;
}
export function AppServoPanel({ controller: c }: { controller: MIDITimingController }) {
  const session = midiSession(c.status), servo = c.status?.appServo;
  if (!c.status?.connected || session.selectedRole !== 'follower') return null;
  if (servo?.availability !== 'available') return <Text style={s.body}>This connection uses onboard PI. App servo selection requires compatible timing firmware and app support.</Text>;
  return <Disclosure title={`App servo: ${appServoNames[servo.config.kind]}`} subtitle="PI, linear regression, Kalman and adaptive PI run in Time Card Studio.">
    {session.ready ? <ServoSettings key={appServoConfigKey(servo.config)} config={servo.config} busy={c.busy || !!c.status.commandBusy} apply={config => void c.configureServo(config)} /> :
      <Text style={s.body}>Stop and confirm cleanup to edit the servo settings. {servo.state === 'running' ? `${servo.acknowledgedCorrections ?? 0} corrections acknowledged. Current correction: ${servo.correctionPpb ?? 0} ppb.` : ''}</Text>}
    <Text style={s.body}>Settings persist in the app and are recorded with each run. Time Stick supplies hardware timestamps and applies acknowledged frequency corrections. If app corrections stop, responsive firmware requests Stop after 2 seconds. Keep Time Card Studio visible during timing.</Text>
  </Disclosure>;
}
