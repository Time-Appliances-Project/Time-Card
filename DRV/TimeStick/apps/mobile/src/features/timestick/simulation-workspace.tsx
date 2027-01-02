import { useState } from 'react';
import { View } from 'react-native';
import { Text } from '@/components/text';
import { TimeStickCockpit } from './cockpit';
import { Choices, Panel, labStyles as s } from './components';
import { TimeStickSettings } from './settings';
import type { useTimeStick } from './use-timestick';

export function SimulationWorkspace({ lab, fullScreen, onToggleFullScreen }: {
  lab: ReturnType<typeof useTimeStick>; fullScreen: boolean; onToggleFullScreen: () => void;
}) {
  const [settings, setSettings] = useState<'servo' | 'ptp'>('servo');
  if (lab.mode !== 'simulation') return <Text style={s.body}>Preparing simulation…</Text>;
  return <View style={{ gap: 16 }}>
    <TimeStickCockpit lab={lab} simulationOnly fullScreen={fullScreen} onToggleFullScreen={onToggleFullScreen} />
    {!fullScreen ? <Panel title="Simulation settings" detail="PI, linear regression, Kalman and adaptive models. Changes apply to the next simulated run and never configure hardware.">
      <Choices label="Settings" value={settings} disabled={lab.running} values={[{ value: 'servo', label: 'Servo' }, { value: 'ptp', label: 'PTP' }]} onChange={setSettings} />
      {lab.running ? <Text style={s.body}>Stop the simulation to change settings.</Text> : <TimeStickSettings section={settings} config={lab.config} onChange={lab.setConfig} />}
    </Panel> : null}
  </View>;
}
