import { request } from './client';

export type MessageFolder = 'INBOX' | 'SENT' | 'ARCHIVED';
export type MessageAction = 'READ' | 'UNREAD' | 'ARCHIVE' | 'RESTORE';
export type Recipient = { id: string; name: string; external: boolean };
export type Message = {
  eventId: string; threadId: string; authorId: string; authorName: string; body: string;
  replyToId: string | null; scope: string; teamId: string | null; occurredAt: string;
  read: boolean; archived: boolean; recipients: { id: string; name: string }[];
  contactReply: boolean; replyRecipients: Recipient[];
};
export const MESSAGES_CHANGED = 'epms:messages-changed';
const path = '/api/messages';

async function command<T>(url: string, body?: unknown, signal?: AbortSignal) {
  const result = await request<T>(url, { method: 'POST', body, signal });
  window.dispatchEvent(new Event(MESSAGES_CHANGED));
  return result;
}
export const messageApi = {
  page: (box: MessageFolder, offset: number, signal?: AbortSignal) =>
    request<Message[]>(path + '/page?box=' + box + '&limit=20&offset=' + offset, { signal }),
  recipients: (query: string, offset: number, signal?: AbortSignal, replyToId?: string) =>
    request<Recipient[]>(path + '/recipients?' + new URLSearchParams({
      query, limit: '20', offset: String(offset), ...(replyToId ? { replyToId } : {}),
    }), { signal }),
  unread: (signal?: AbortSignal) => request<{ unreadCount: number }>(path + '/unread', { signal }),
  send: (recipients: string[], body: string, signal?: AbortSignal) =>
    command<{ eventId: string; threadId: string }>(path, { recipients, body }, signal),
  reply: (replyToId: string, body: string, recipients: string[] | undefined, signal?: AbortSignal) =>
    command<{ eventId: string; threadId: string }>(path, { replyToId, body, ...(recipients ? { recipients } : {}) }, signal),
  state: (id: string, action: MessageAction, signal?: AbortSignal) =>
    command<{ eventId: string; read: boolean; archived: boolean }>(path + '/' + encodeURIComponent(id) + '/state?action=' + action, undefined, signal),
};
