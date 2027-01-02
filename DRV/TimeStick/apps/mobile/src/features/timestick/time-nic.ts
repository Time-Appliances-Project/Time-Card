import { desktopInvoke } from '@/utils/desktop';

export type NICRole = 'grandmaster' | 'follower' | 'automatic';
export type NICPin = { index: number; name: string; function: number; channel: number };
export type NICAdapter = {
  id: string; label: string; up: boolean; clock: string; timestampSource: string; canRun: boolean;
  maxPpb?: number; ppsInputs: number; ppsOutputs: number; pins: NICPin[]; reason?: string;
};
export type NICSample = { id: number; seconds: number; offsetNs: number; pathDelayNs: number };
export type NICEvent = { channel: number; seconds: string; nanoseconds: number };
export type NICStatus = {
  active: boolean; error?: string; session?: string; generation?: number; role?: NICRole | 'waiting';
  syncSent?: number; delayResponses?: number; sample?: NICSample; ppsActive?: boolean; ppsEvents?: NICEvent[];
};

export async function nicCall<T>(method: string, args: Record<string, unknown> = {}): Promise<T> {
  return JSON.parse(await desktopInvoke(`timeNIC${method}`, JSON.stringify(args))) as T;
}
