import store from '@react-native-async-storage/async-storage';
const key = 'stick.receipts';
import { desktopInvoke, isDesktop } from '@/utils/desktop';
import { NativePort } from '../../../../../packages/timestick-client/port';
import type { RAMReceiptStorage } from './ram-load-receipts';
const desktop = new NativePort(desktopInvoke);
export const ramLoadReceiptStorage: RAMReceiptStorage = isDesktop() ? {
  read: () => desktop.call('readRAMReceipts'),
  replace: text => desktop.call('writeRAMReceipts', { text }),
} : {
  read: () => store.getItem(key),
  replace: text => store.setItem(key,text),
};
