import { request } from './client';

export type CorrectionNotice = { requestId: string; employeeId: string; employeeName: string;
  kind: 'REVIEW_REQUIRED' | 'APPROVED' | 'DECLINED' | 'RESOLVED'; occurredAt: string };
export type CorrectionInbox = { total: number; items: CorrectionNotice[] };
const viewed = new Map<string, Set<string>>();
const active = new Map<string, Promise<void>>();
export const CORRECTIONS_CHANGED = 'epms:corrections-changed';
export function correctionsChanged() { window.dispatchEvent(new Event(CORRECTIONS_CHANGED)); }
export function rememberViewedCorrections(owner: string, ids: string[]) {
  const items = viewed.get(owner) ?? new Set<string>();
  ids.forEach(id => items.add(id));
  viewed.set(owner, items);
}
export function forgetViewedCorrections(owner: string) { viewed.delete(owner); }
export function acknowledgeViewedCorrections(owner: string): Promise<void> {
  const existing = active.get(owner);
  if (existing) return existing;
  const items = [...(viewed.get(owner) ?? [])];
  if (!items.length) return Promise.resolve();
  const completion = (async () => {
    // A failed network request leaves the notification visible in the database.
    for (const id of items) {
      try {
        await request<void>(`/api/employees/correction-inbox/${encodeURIComponent(id)}/acknowledge`, { method: 'POST' });
        viewed.get(owner)?.delete(id);
      } catch { /* No acknowledgment without a successful server response. */ }
    }
    correctionsChanged();
  })().finally(() => active.delete(owner));
  active.set(owner, completion);
  return completion;
}
