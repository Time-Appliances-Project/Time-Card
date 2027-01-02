import { appleCall } from './native';
const apple = !!(window as any).webkit?.messageHandlers?.timeStick;
const storage = {
  async getItem(key: string): Promise<string|null> {
    return apple ? appleCall('read',key) : localStorage.getItem(key);
  },
  async setItem(key: string, value: string) {
    if (apple) await appleCall('write',key,value);
    else localStorage.setItem(key,value);
  },
  async removeItem(key: string) {
    if (apple) await appleCall('remove',key);
    else localStorage.removeItem(key);
  },
  async getAllKeys(): Promise<string[]> {
    return apple ? appleCall('keys') : Object.keys(localStorage);
  },
  async multiGet(keys: string[]) {
    return Promise.all(keys.map(async key => [key,await storage.getItem(key)] as const));
  }
};
export default storage;
