import { request } from '@/services/auth-service';
import type { ContestBoard, TimeStickOrder, TimeStickRequest } from '../../../../../packages/timing-lab/contest';

export type { ContestBoard } from '../../../../../packages/timing-lab/contest';
const path = (eventId: string) => `/v1/events/${encodeURIComponent(eventId)}/timestick`;
export const loadContest = (eventId: string, page = 0) => request<ContestBoard>(`${path(eventId)}/contest?page=${page}`);
export const submitContest = (eventId: string, input: unknown) => request(`${path(eventId)}/contest/entries`, { method: 'POST', body: JSON.stringify(input) });
export const withdrawContest = (eventId: string) => request<void>(`${path(eventId)}/contest/entry`, { method: 'DELETE' });
export const loadOrders = (eventId: string, page = 0) => request<{ orders: TimeStickOrder[]; nextPage: number | null }>(`${path(eventId)}/orders?page=${page}`);
export const createOrder = (eventId: string, input: TimeStickRequest) => request<{ order: TimeStickOrder }>(`${path(eventId)}/orders`, { method: 'POST', body: JSON.stringify(input) });
export const cancelOrder = (eventId: string, order: TimeStickOrder) => request(`${path(eventId)}/orders/${encodeURIComponent(order.id)}/cancel`, { method: 'POST', body: JSON.stringify({ revision: order.revision }) });
