import { appleCall } from '../../../../studio/native';
import { desktopInvoke, isDesktop } from '@/utils/desktop';

export async function exportTimeStickFile(name:string, content:string, mimeType='application/json') {
  if (isDesktop()) await desktopInvoke('exportFile',JSON.stringify({name,content}));
  else if ((window as any).webkit?.messageHandlers?.timeStick) await appleCall('share', name, content);
  else {
    const link = document.createElement('a');
    link.href = URL.createObjectURL(new Blob([content],{type:mimeType}));
    link.download = name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href),1000);
  }
}
