import AsyncStorage from '@react-native-async-storage/async-storage';
import { useEffect, useRef, useState } from 'react';
import type { MIDITimingStatus } from '../../../../../packages/timestick-client/types';
import { exportTimeStickFile } from './export';
import { ppsCaptureStoragePrefix, collectPPSCapture, ppsCaptureCSV, readSavedPPSCapture, type PPSCapture, type SavedPPSCapture } from '../../../../../packages/timestick-client/pps-capture';


export function usePPSCapture(status: MIDITimingStatus | null) {
  const history = status?.gnss?.ppsHistory;
  const sessionID = status?.sessionID, generation = status?.control?.generation;
  const [current, setCurrent] = useState<{ capture: PPSCapture; sessionID?: string; generation?: number } | null>(null);
  const live = current?.capture ?? null;
  const captureGeneration = sessionID && current?.sessionID === sessionID ? current.generation : undefined;
  const [saved, setSaved] = useState<SavedPPSCapture[]>([]);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const saving = useRef(false);

  useEffect(() => {
    if (!history) return;
    setCurrent(previous => {
      const capture = collectPPSCapture(previous?.capture ?? null, history);
      if (capture === previous?.capture) return previous;
      if (previous && previous.capture.id === capture.id) return { ...previous, capture };
      return { capture, sessionID, generation };
    });
  }, [history, sessionID, generation]);

  useEffect(() => {
    let active = true;
    void (async () => {
      const keys = (await AsyncStorage.getAllKeys()).filter(key => key.startsWith(ppsCaptureStoragePrefix));
      const captures = (await AsyncStorage.multiGet(keys)).flatMap(([key, text]) => {
        const capture = readSavedPPSCapture(text);
        return capture && key === ppsCaptureStoragePrefix + capture.id ? [capture] : [];
      });
      if (active) setSaved(current => {
        const all = new Map(captures.map(capture => [capture.id, capture]));
        for (const capture of current) all.set(capture.id, capture);
        return [...all.values()].sort((a, b) => b.savedAt.localeCompare(a.savedAt));
      });
    })().catch(() => { if (active) setMessage('Saved PPS captures could not be read.'); });
    return () => { active = false; };
  }, []);

  async function perform(operation: () => Promise<void>, failure: string) {
    if (saving.current) return;
    saving.current = true;
    setBusy(true);
    setMessage('');
    try {
      await operation();
    } catch {
      setMessage(failure);
    } finally {
      saving.current = false;
      setBusy(false);
    }
  }

  return { live, captureGeneration, saved, busy, message,
    save: () => {
      if (!live?.samples.length) return;
      void perform(async () => {
        const capture = { ...live, savedAt: new Date().toISOString() };
        await AsyncStorage.setItem(ppsCaptureStoragePrefix + capture.id, JSON.stringify(capture));
        setSaved(current => [capture, ...current.filter(row => row.id !== capture.id)]);
        setMessage('PPS capture saved in Runs.');
      }, 'Could not save the PPS capture. You can still export it as CSV.');
    },
    exportCSV: (capture: PPSCapture) => void perform(
      () => exportTimeStickFile(`timestick-pps-${capture.id}.csv`, ppsCaptureCSV(capture), 'text/csv'),
      'Could not export the PPS capture.',
    ),
  };
}
export type PPSCaptureController = ReturnType<typeof usePPSCapture>;
