import store from '@react-native-async-storage/async-storage';
const key = 'stick.package';
import { desktopInvoke, isDesktop } from '@/utils/desktop';
import { NativePort } from '../../../../../packages/timestick-client/port';
import type { RAMCacheStorage } from './ram-package-cache';

const desktop = new NativePort(desktopInvoke);
export const ramPackageStorage: RAMCacheStorage = isDesktop() ? {
  available: true,
  read: () => desktop.call('readRAMCache'),
  replace: text => desktop.call('writeRAMCache', { text }),
  clear: () => desktop.call('clearRAMCache'),
} : {
  available: true,
  clear: () => store.removeItem(key),
  read: () => store.getItem(key),
  replace: text => store.setItem(key,text),
};
