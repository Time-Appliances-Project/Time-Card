import { useEffect, useState } from 'react';
import { View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, labStyles as s } from './components';
import { nativeTimeStick, type EthernetAdapter, type EthernetPeerStatus } from './native';

export function WindowsEthernetPeer({role}: {role: 'follower' | 'grandmaster' | 'automatic'}) {
  const api = nativeTimeStick;
  const [ports, setPorts] = useState<EthernetAdapter[]>([]);
  const [selected, setSelected] = useState('');
  const [peer, setPeer] = useState<EthernetPeerStatus>();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (!api?.ethernetPeerStatus) return;
    let mounted = true;
    const read = async () => {
      try { const next = await api.ethernetPeerStatus!(); if (mounted) setPeer(next); }
      catch (e) { if (mounted) setError(String(e)); }
    };
    void read();
    const timer = setInterval(() => void read(), 2000);
    return () => { mounted = false; clearInterval(timer); };
  }, [api]);
  if (!api?.ethernetAdapters || !api.ethernetPeerStart || !api.ethernetPeerStop) return null;
  const action = async (work: () => Promise<void>) => {
    setBusy(true); setError('');
    try { await work(); } catch (e) { setError(String(e)); } finally { setBusy(false); }
  };
  const scan = () => action(async () => {
    const next = (await api.ethernetAdapters!()).filter(n => !n.gateway);
    setPorts(next);
    if (!next.some(n => n.id === selected)) setSelected('');
    if (!next.length) setError('No dedicated physical Ethernet port is available.');
  });
  if (role === 'automatic' && !peer?.active) return null;
  return <View style={{gap: 8}}>
    <Text style={s.strong}>Windows Ethernet peer</Text>
    <Text style={s.body}>For a direct cable back to this PC, select the port connected to the stick. Choose the stick’s role manually. The peer runs the opposite role for 60 seconds on domain 42.</Text>
    <ActionButton kind="secondary" label="Find cable ports" disabled={busy || peer?.active} onPress={() => void scan()} />
    {ports.length ? <Choices label="Cable port" values={ports.map(n => ({ value: n.id, label: n.name + (n.ipv4 ? ' · ' + n.ipv4 : '') }))}
      value={selected} onChange={setSelected} disabled={busy || peer?.active} /> : null}
    {peer?.active ?
      <ActionButton kind="secondary" label="Stop Ethernet peer" disabled={busy} onPress={() => void action(async () => setPeer(await api.ethernetPeerStop!()))} /> :
      <ActionButton kind="secondary" label="Start Ethernet peer" disabled={!selected || busy} onPress={() => role !== 'automatic' && void action(async () => setPeer(await api.ethernetPeerStart!(selected, role)))} />}
    {peer?.message ? <Text selectable style={s.body}>{peer.message}</Text> : null}
    {error ? <Text selectable style={s.body}>{error}</Text> : null}
  </View>;
}
