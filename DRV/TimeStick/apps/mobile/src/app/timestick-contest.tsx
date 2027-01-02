import AsyncStorage from '@react-native-async-storage/async-storage';
import { router, useLocalSearchParams } from 'expo-router';
import { useCallback, useEffect, useRef, useState } from 'react';
import { View } from 'react-native';
import { ActionButton, FormField, ToggleField } from '@/components/forms';
import { Text } from '@/components/text';
import { Screen } from '@/components/ui';
import { TimeStickHeader } from '@/features/timestick/brand';
import { useEvent } from '@/state/event-context';
import { Choices, labStyles as s, Metric, ns, Numeric, Panel } from '@/features/timestick/components';
import { defaultConfig, parseProfile } from '@/features/timestick/model';
import { ContestBoard, loadContest, submitContest, withdrawContest } from '@/features/timestick/community-api';
import { ContestScoreboard } from '@/features/timestick/scoreboard';
import { CONTEST_SCENARIO, contestRules, ContestResult, runContest } from '../../../../packages/timing-lab/contest';

export default function TimeStickContestScreen() {
  const { event, viewer } = useEvent();
  const { view } = useLocalSearchParams<{ view?: string }>();
  return <TimeStickContestScreenContent key={`${event.id}:${viewer?.id ?? 'anonymous'}:${view ?? 'challenge'}`} />;
}

function TimeStickContestScreenContent() {
  const { event, viewer } = useEvent();
  const { view } = useLocalSearchParams<{ view?: string }>();
  const [section, setSection] = useState<'challenge' | 'scoreboard'>(view === 'scoreboard' ? 'scoreboard' : 'challenge');
  const [config, setConfig] = useState(defaultConfig);
  const [result, setResult] = useState<ContestResult | null>(null);
  const [board, setBoard] = useState<ContestBoard | null>(null);
  const [alias, setAlias] = useState('');
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false), [message, setMessage] = useState('');
  const gate = useRef(false), generation = useRef(0);
  const refresh = useCallback(async () => {
    if (!viewer) return;
    const token = generation.current;
    const next = await loadContest(event.id);
    if (token === generation.current) setBoard(next);
  }, [event.id, viewer]);
  useEffect(() => {
    generation.current++; const token = generation.current;
    void loadContestIfSignedIn();
    async function loadContestIfSignedIn() {
      try { if (viewer) { const next = await loadContest(event.id); if (token === generation.current) setBoard(next); } }
      catch (e) { if (token === generation.current) setMessage(e instanceof Error ? e.message : 'Leaderboard unavailable'); }
    }
    return () => { generation.current = token + 1; };
  }, [event.id, viewer]);
  async function act(fn: () => Promise<void>) {
    if (gate.current) return; gate.current = true; setBusy(true); setMessage('');
    try { await fn(); } catch (e) { setMessage(e instanceof Error ? e.message : String(e)); }
    finally { gate.current = false; setBusy(false); }
  }
  const change = (value: Partial<typeof config.servo>) => { setConfig({ ...config, servo: { ...config.servo, ...value } }); setResult(null); };
  return <Screen>
    <TimeStickHeader eyebrow="ISPCS servo challenge" title="Servo Sprint" />
    <View style={s.hero}><Text style={s.badge}>SIMULATION LEAGUE</Text><Text style={s.heroTitle}>Time. Measure. Compare. Have Fun.</Text>
      <Text style={s.heroBody}>Everyone can compete, including attendees without a Time Stick. The server runs the same test for every entry.</Text></View>
    {message ? <View style={s.message}><Text selectable style={s.body}>{message}</Text></View> : null}
    <Choices label="Contest view" value={section} onChange={setSection} values={[{ value: 'challenge', label: 'Challenge' }, { value: 'scoreboard', label: 'Scoreboard' }]} />
    {section === 'challenge' ? <>
    <Panel title="The challenge" detail={contestRules.description}>
      <Text style={s.body}>{contestRules.ranking}</Text>
      <Text style={s.body}>Version {CONTEST_SCENARIO}. Hardware results will need a separate track with a shared reference, board/firmware records and independent PPS measurements. This league accepts simulation tuning only.</Text>
    </Panel>
    <Panel title="Your tuning">
      <Choices label="Contest servo" value={config.servo.kind} values={[{ value: 'pi', label: 'PI' }, { value: 'linreg', label: 'LinReg' }, { value: 'kalman', label: 'Kalman' }, { value: 'adaptive', label: 'Adaptive PI' }]} onChange={(kind) => change({ kind })} />
      <Numeric label="Proportional gain" value={config.servo.kp} onChange={(kp) => change({ kp })} />
      <Numeric label="Integral gain (PI variants)" value={config.servo.ki} onChange={(ki) => change({ ki })} />
      <Numeric label="Regression window" value={config.servo.window} onChange={(window) => change({ window })} />
      <Numeric label="Measurement noise (ns RMS)" value={config.servo.measurementNoiseNs} onChange={(measurementNoiseNs) => change({ measurementNoiseNs })} />
      <Numeric label="Process noise (ppb/√s)" value={config.servo.processNoisePpb} onChange={(processNoisePpb) => change({ processNoisePpb })} />
      <ActionButton label="Use last saved Time Stick profile" kind="secondary" disabled={busy} onPress={() => void act(async () => {
        const saved: unknown = JSON.parse(await AsyncStorage.getItem('ispcs.timestick.profiles.v1') ?? '[]');
        const profile = Array.isArray(saved) ? saved.find(item => item?.model === 'timestick-v3') : undefined;
        if (!profile) throw new Error('Save a profile in Time Stick first.');
        const c = parseProfile(JSON.stringify(profile)); change(c.servo);
      })} />
      <ActionButton label="Run local challenge" icon="play-circle-outline" disabled={busy} onPress={() => void act(async () => { setResult(runContest(config.servo)); })} />
      <Text style={s.body}>The challenge fixes frequency limits, lock threshold, sample count, rejection limit, holdover and stimulus. Changing those in a profile cannot improve your rank.</Text>
    </Panel>
    {result ? <Panel title={result.metrics.eligible ? 'Challenge complete' : 'Keep tuning'} detail={result.metrics.eligible ? 'This tuning meets the qualification rules.' : 'Qualification requires acquisition, recovery and at least 95% lock in the scored window.'}>
      <View style={s.wrap}><Metric label="Steady-state RMS" value={ns(result.metrics.rmsNs)} /><Metric label="95th percentile |offset|" value={ns(result.metrics.p95Ns)} /></View>
      <View style={s.wrap}><Metric label="Acquisition" value={result.metrics.acquisitionSeconds === null ? 'Not acquired' : `${result.metrics.acquisitionSeconds} s`} /><Metric label="Recovery" value={result.metrics.recoverySeconds === null ? 'Not recovered' : `${result.metrics.recoverySeconds} s`} /></View>
      <View style={s.wrap}><Metric label="Lock in scored window" value={`${result.metrics.lockedPercent.toFixed(1)}%`} /><Metric label="End-of-holdover |error|" value={ns(result.metrics.holdoverEndErrorNs)} /></View>
      <View style={s.wrap}><Metric label="Peak |offset|" value={ns(result.metrics.peakNs)} /><Metric label="Mean offset" value={ns(result.metrics.biasNs)} /></View>
      <Text style={s.strong}>{[
        result.metrics.acquisitionSeconds !== null && result.metrics.acquisitionSeconds < 60 ? 'Locked in' : '',
        result.metrics.rmsNs < 100 ? 'Noise ninja' : '',
        result.metrics.recoverySeconds !== null && result.metrics.recoverySeconds < 60 ? 'Comeback clock' : '',
      ].filter(Boolean).join(' · ') || 'Try another tuning and compare your results.'}</Text>
      {viewer ? <>
        <FormField label="Leaderboard name" maxLength={50} value={alias} onChangeText={setAlias} hint="Choose a name you are comfortable sharing with signed-in attendees." />
        <ToggleField label="Share my contest entry" caption="Share this name, servo settings and results with attendees in this edition. Your email and delivery information are excluded." value={consent} onValueChange={setConsent} />
        <ActionButton label="Submit tuning for server verification" disabled={busy || !board?.isOpen || !consent || !alias.trim()} onPress={() => void act(async () => {
          await submitContest(event.id, { scenarioId: CONTEST_SCENARIO, servo: result.servo, alias: alias.trim(), consent });
          await refresh(); setSection('scoreboard'); setMessage('Entry verified by the server and saved. Your latest entry replaces your earlier one.');
        })} />
        <Text style={s.body}>{board?.isOpen ? 'Submissions are open.' : 'Submissions are closed or the contest service is unavailable. Local practice remains available.'}</Text>
      </> : <ActionButton label="Sign in to join the leaderboard" onPress={() => router.push('/sign-in')} />}
    </Panel> : null}
    </> : <ContestScoreboard board={board} signedIn={!!viewer} busy={busy}
      onSignIn={() => router.push('/sign-in')} onRefresh={() => void act(refresh)}
      onTry={servo => { change(servo); setSection('challenge'); }}
      onMore={() => void act(async () => {
        if (board?.nextPage === null || board?.nextPage === undefined) return;
        const more = await loadContest(event.id, board.nextPage);
        const entries = [...new Map([...board.entries, ...more.entries].map(entry => [entry.id, entry])).values()];
        setBoard({ ...more, entries });
      })}
      onWithdraw={() => void act(async () => { await withdrawContest(event.id); await refresh(); setMessage('Your shared entry was removed.'); })} />}
  </Screen>;
}
