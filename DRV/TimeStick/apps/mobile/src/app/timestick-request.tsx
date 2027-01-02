import { router } from 'expo-router';
import { useEffect, useRef, useState } from 'react';
import { View } from 'react-native';
import { ActionButton, FormField, ToggleField } from '@/components/forms';
import { Text } from '@/components/text';
import { Screen } from '@/components/ui';
import { TimeStickHeader } from '@/features/timestick/brand';
import { useEvent } from '@/state/event-context';
import { Choices, labStyles as s, Panel } from '@/features/timestick/components';
import { cancelOrder, createOrder, loadOrders } from '@/features/timestick/community-api';
import type { TimeStickOrder, TimeStickRequest } from '../../../../packages/timing-lab/contest';

const requestId = () => `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}-${Math.random().toString(36).slice(2)}`;

export default function TimeStickRequestScreen() {
  const { event, viewer } = useEvent();
  return <TimeStickRequestScreenContent key={`${event.id}:${viewer?.id ?? 'anonymous'}`} />;
}

function TimeStickRequestScreenContent() {
  const { event, viewer } = useEvent();
  const [form, setForm] = useState<Omit<TimeStickRequest, 'consent' | 'clientRequestId'>>({
    name: '', email: '', affiliation: '', country: '', phone: '', address: '', quantity: 1, notes: '', model: 'timestick-v3', delivery: 'conference-pickup',
  });
  const [consent, setConsent] = useState(false), [busy, setBusy] = useState(false), [message, setMessage] = useState('');
  const [orders, setOrders] = useState<TimeStickOrder[]>([]), [nextPage, setNextPage] = useState<number | null>(null);
  const gate = useRef(false), id = useRef(requestId()), generation = useRef(0);
  useEffect(() => {
    const token = ++generation.current;
    if (viewer) void loadOrders(event.id).then((data) => { if (token === generation.current) { setOrders(data.orders); setNextPage(data.nextPage); } })
      .catch((e) => { if (token === generation.current) setMessage(e instanceof Error ? e.message : 'Requests unavailable'); });
    return () => { generation.current = token + 1; };
  }, [event.id, viewer]);
  async function refresh() { const data = await loadOrders(event.id); setOrders(data.orders); setNextPage(data.nextPage); }
  async function act(fn: () => Promise<void>) {
    if (gate.current) return; gate.current = true; setBusy(true); setMessage('');
    try { await fn(); } catch (e) { setMessage(e instanceof Error ? e.message : String(e)); }
    finally { gate.current = false; setBusy(false); }
  }
  return <Screen>
    <TimeStickHeader eyebrow="Join the timing laboratory" title="Request a Time Stick" />
    <Panel title="Get a Time Stick" detail="Request one or two Time Stick devices from the ASIX fulfillment team. They will review availability, price and delivery arrangements. Submitting this form does not take payment or guarantee shipment.">
      <Text style={s.body}>You can practice in Servo Sprint while your request is reviewed.</Text>
      <ActionButton label="Try the servo contest" kind="secondary" onPress={() => router.push('/timestick-contest')} />
    </Panel>
    {message ? <View style={s.message}><Text selectable style={s.body}>{message}</Text></View> : null}
    {!viewer ? <ActionButton label="Sign in to request a Time Stick" onPress={() => router.push('/sign-in')} /> : <>
      <Panel title="Your request">
        <ActionButton label="Fill from my conference profile" kind="secondary" disabled={busy} onPress={() => setForm({ ...form, name: viewer.name, email: viewer.email, affiliation: viewer.affiliation, country: viewer.country })} />
        {(['name', 'email', 'affiliation', 'country', 'phone'] as const).map((key) => <FormField key={key}
          label={({ name: 'Full name', email: 'Contact email', affiliation: 'Affiliation (optional)', country: 'Country', phone: 'Phone (optional)' })[key]}
          value={form[key]} editable={!busy} autoCapitalize={key === 'email' ? 'none' : 'words'} maxLength={key === 'phone' ? 40 : 200}
          keyboardType={key === 'email' ? 'email-address' : key === 'phone' ? 'phone-pad' : 'default'} onChangeText={(v) => setForm({ ...form, [key]: v })} />)}
        <Text style={s.strong}>Requested model: Time Stick</Text>
        <Choices label="Quantity" value={String(form.quantity)} disabled={busy} values={[{ value: '1', label: '1 device' }, { value: '2', label: '2 devices' }]} onChange={(quantity) => setForm({ ...form, quantity: quantity === '2' ? 2 : 1 })} />
        <Choices label="Preferred delivery" value={form.delivery} disabled={busy} values={[{ value: 'conference-pickup', label: 'Arrange pickup' }, { value: 'shipping', label: 'Ship to me' }]} onChange={(delivery) => setForm({ ...form, delivery })} />
        {form.delivery === 'shipping' ? <FormField label="Full delivery address, including postal code" multiline value={form.address} maxLength={600} editable={!busy} onChangeText={(address) => setForm({ ...form, address })} /> : null}
        <FormField label="Notes or intended use (optional)" multiline value={form.notes} maxLength={600} editable={!busy} onChangeText={(notes) => setForm({ ...form, notes })} />
        <ToggleField label="Share my request with ASIX" caption="ISPCS organizers and authorized ASIX staff may access these contact and delivery details to fulfill this request. They are not shown to attendees or on the leaderboard." value={consent} onValueChange={setConsent} disabled={busy} />
        <Text style={s.body}>Contact and delivery data are removed from the live request 180 days after fulfillment, cancellation or decline. Deleting your ISPCS account removes its requests. Existing recovery backups follow the ISPCS privacy policy.</Text>
        <ActionButton label="Send Time Stick request" loading={busy} disabled={!consent || !form.name.trim() || !form.email.trim() || !form.country.trim() || (form.quantity !== 1 && form.quantity !== 2) || (form.delivery === 'shipping' && !form.address.trim())}
          onPress={() => void act(async () => {
            const response = await createOrder(event.id, { ...form, consent: true, clientRequestId: id.current });
            id.current = requestId(); setConsent(false);
            setMessage(`Request ${response.order.id} received. Track updates below.`);
            await refresh();
          })} />
        <Text style={s.body}>If submission times out, refresh your requests before retrying. Repeating an unchanged submission uses the same request identifier.</Text>
      </Panel>
      <Panel title="My requests">
        <ActionButton label="Refresh my requests" kind="secondary" disabled={busy} onPress={() => void act(refresh)} />
        {!orders.length ? <Text style={s.body}>No requests loaded.</Text> : orders.map((order) => <View key={order.id} style={s.divider}>
          <Text style={s.strong}>{order.status.toUpperCase()} · {order.personalDataRemoved ? 'Contact details removed' : `${order.quantity} × Time Stick${order.model === 'timestick-v3' ? '' : ' (earlier request)'}`}</Text>
          <Text selectable style={s.body}>Request {order.id}</Text>
          <Text style={s.body}>{new Date(order.createdAt).toLocaleDateString()} · Updated {new Date(order.updatedAt).toLocaleDateString()}</Text>
          {order.tracking ? <Text selectable style={s.body}>Tracking / pickup reference: {order.tracking}</Text> : null}
          {order.fulfillmentNote ? <Text style={s.body}>{order.fulfillmentNote}</Text> : null}
          {['requested', 'accepted'].includes(order.status) ? <ActionButton label="Cancel this request" kind="secondary" disabled={busy} onPress={() => void act(async () => { await cancelOrder(event.id, order); await refresh(); })} /> : null}
        </View>)}
        {nextPage !== null ? <ActionButton label="Load older requests" kind="secondary" disabled={busy} onPress={() => void act(async () => { const data = await loadOrders(event.id, nextPage); setOrders([...orders, ...data.orders]); setNextPage(data.nextPage); })} /> : null}
      </Panel>
    </>}
  </Screen>;
}
