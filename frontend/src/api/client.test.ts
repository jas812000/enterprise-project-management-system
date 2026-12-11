import { describe, expect, it, vi } from 'vitest';
import { auth, request } from './client';
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });
const csrf = () => json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'test-value' });
function mock(...responses: Response[]) { const fetcher = vi.fn(); responses.forEach(response => fetcher.mockResolvedValueOnce(response)); vi.stubGlobal('fetch', fetcher); return fetcher; }
describe('EPMS API client', () => {
  it('uses relative API paths and same-origin credentials', async () => { const f = mock(json({ userId: 'u' })); await auth.currentUser(); expect(f).toHaveBeenCalledWith('/api/auth/me', expect.objectContaining({ credentials: 'same-origin', redirect: 'error', cache: 'no-store' })); });
  it('fetches fresh CSRF before each mutation and submits form login', async () => { const f = mock(csrf(), json({ authenticated: true }), csrf(), new Response(null, { status: 204 })); await auth.login('user@example.test', 'example'); await auth.logout(); expect(f).toHaveBeenCalledTimes(4); const init = f.mock.calls[1][1] as RequestInit; expect((init.headers as Headers).get('X-CSRF-TOKEN')).toBe('test-value'); expect((init.body as URLSearchParams).get('username')).toBe('user@example.test'); expect(f.mock.calls[2][0]).toBe('/api/auth/csrf'); });
  it('supports JSON mutation and empty response', async () => { const f = mock(csrf(), new Response(null, { status: 204 })); expect(await auth.changePassword('old', 'new')).toBeUndefined(); expect(JSON.parse(f.mock.calls[1][1].body)).toEqual({ currentPassword: 'old', newPassword: 'new' }); });
  it('preserves multipart boundary handling', async () => { const f = mock(csrf(), json({})); const form = new FormData(); form.append('file', new Blob(['data']), 'example.txt'); await request('/api/upload', { method: 'POST', body: form }); expect(f.mock.calls[1][1].body).toBe(form); expect((f.mock.calls[1][1].headers as Headers).has('Content-Type')).toBe(false); });
  it('supports binary downloads', async () => {
    const bytes = [0, 1, 127, 128, 255];
    mock(new Response(new Uint8Array(bytes), { headers: { 'Content-Type': 'application/octet-stream' } }));
    const blob = await request<Blob>('/api/report', { response: 'blob' });
    expect(blob.size).toBe(bytes.length);
    expect(blob.type).toBe('application/octet-stream');
    const content = typeof blob.arrayBuffer === 'function' ? await blob.arrayBuffer() : await new Promise<ArrayBuffer>((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result as ArrayBuffer);
      reader.onerror = () => reject(reader.error);
      reader.onabort = () => reject(new Error('Blob read aborted'));
      reader.readAsArrayBuffer(blob);
    });
    expect(Array.from(new Uint8Array(content))).toEqual(bytes);
  });
  it.each([400,401,403,404,409,429,500,503])('preserves HTTP status %i', async status => { mock(json({ title: 'Rejected' }, status)); await expect(request('/api/example')).rejects.toMatchObject({ status, problem: { title: 'Rejected' } }); });
  it('preserves plain text errors and retry information', async () => { mock(new Response('busy', { status: 429, headers: { 'Retry-After': '10' } })); await expect(request('/api/example')).rejects.toMatchObject({ status: 429, problem: 'busy', retryAfter: '10' }); });
  it('never submits mutation after CSRF failure', async () => { const f = mock(json({}, 403)); await expect(auth.logout()).rejects.toMatchObject({ status: 403 }); expect(f).toHaveBeenCalledTimes(1); });
  it('never retries a failed mutation', async () => { const f = mock(csrf(), json({}, 503)); await expect(auth.logout()).rejects.toMatchObject({ status: 503 }); expect(f).toHaveBeenCalledTimes(2); });
  it.each(['https://outside.test/api/x', '/api/../outside', '//outside.test/api/x'])('rejects unsafe path %s', async path => { const f = mock(); await expect(request(path)).rejects.toBeInstanceOf(TypeError); expect(f).not.toHaveBeenCalled(); });
  it('handles network failure', async () => { vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new TypeError('offline'))); await expect(request('/api/example')).rejects.toMatchObject({ status: 0 }); });
  it('preserves cancellation', async () => { const controller = new AbortController(); controller.abort(); const error = new DOMException('cancelled', 'AbortError'); vi.stubGlobal('fetch', vi.fn().mockRejectedValue(error)); await expect(request('/api/example', { signal: controller.signal })).rejects.toBe(error); });
  it('rejects malformed JSON', async () => { mock(new Response('not JSON')); await expect(request('/api/example')).rejects.toMatchObject({ status: 200 }); });
});
