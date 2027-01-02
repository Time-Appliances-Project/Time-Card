import { describe, it, vi, expect } from 'vitest';
const store = vi.hoisted(()=>({getItem:vi.fn(),setItem:vi.fn(),removeItem:vi.fn()}));
vi.mock('@react-native-async-storage/async-storage',()=>({default:store}));
import {ramPackageStorage} from '../../src/features/timestick/ram-package-storage.web';

describe('Studio private RAM storage',()=>{
  it('uses the same private key to load, replace and remove',async()=>{
    store.getItem.mockResolvedValueOnce('previous');
    expect(await ramPackageStorage.read()).toBe('previous');
    await ramPackageStorage.replace('replacement');
    await ramPackageStorage.clear();
    const key=store.getItem.mock.calls[0][0];
    expect(store.setItem).toHaveBeenCalledWith(key,'replacement');
    expect(store.removeItem).toHaveBeenCalledWith(key);
  });
  it('propagates failed atomic replacements',async()=>{
    store.setItem.mockRejectedValueOnce(new Error('disk full'));
    await expect(ramPackageStorage.replace('replacement')).rejects.toThrow('disk full');
  });
});
