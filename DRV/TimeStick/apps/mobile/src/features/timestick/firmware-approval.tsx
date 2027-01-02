import { useState } from 'react';
import { View } from 'react-native';
import { Text } from '@/components/text';
import { ActionButton } from '@/components/forms';
import { labStyles as s } from './components';

// React Native Web's Alert.alert is a no-op in the desktop shell. Keep the
// decision inline and bind it to the visible release and device.
export function FirmwareApproval({ label, warning, disabled, onApprove }: {
  label: string; warning: string; disabled: boolean; onApprove: () => void;
}) {
  const [pending, setPending] = useState(false);
  if (!pending) return <ActionButton label={label} disabled={disabled} onPress={() => setPending(true)} />;
  return <View style={s.divider}>
    <Text accessibilityLiveRegion="polite" style={s.body}>{warning}</Text>
    <ActionButton label={'Confirm ' + label.toLowerCase()} disabled={disabled} onPress={() => { setPending(false); onApprove(); }} />
    <ActionButton label="Cancel" kind="secondary" onPress={() => setPending(false)} />
  </View>;
}
