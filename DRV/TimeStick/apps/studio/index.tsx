import { createRoot } from 'react-dom/client';
import { View } from 'react-native';
import { ActionButton } from '@/components/forms';
import Device from '@/app/timestick';
import TimeNIC from '@/app/time-nic';
import { router, useRoute } from './router';

function Workspace() {
  const { pathname } = useRoute();
  if (pathname !== '/time-nic') return <Device />;
  return <>
    <View style={{ padding: 10, alignItems: 'flex-start' }}>
      <ActionButton label="‹ Back" kind="secondary" onPress={router.back} />
    </View>
    <TimeNIC />
  </>;
}

createRoot(document.getElementById('root')!).render(<Workspace />);
