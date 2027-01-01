import { expect, it, vi } from 'vitest';
import { auth, request } from './client';

const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });
const csrf = () => json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture-token' });
function mock(...responses: Response[]) {
  const fetcher = vi.fn();
  responses.forEach(response => fetcher.mockResolvedValueOnce(response));
  vi.stubGlobal('fetch', fetcher);
  return fetcher;
}

it.each(['/api/%2e%2e/outside', '/api/example#fragment', '/api/example\\outside'])('rejects unsafe API path %s before making a request', async path => {
  const fetcher = mock();
  await expect(request(path)).rejects.toBeInstanceOf(TypeError);
  expect(fetcher).not.toHaveBeenCalled();
});

it.each(['GET', 'HEAD'] as const)('rejects %s bodies without contacting the server', async method => {
  const fetcher = mock();
  await expect(request('/api/example', { method, body: {} })).rejects.toBeInstanceOf(TypeError);
  expect(fetcher).not.toHaveBeenCalled();
});

it.each([
  null,
  { headerName: 'Authorization', token: 'fixture' },
  { headerName: 'X-CSRF-TOKEN', token: '' },
  { headerName: 'X-CSRF-TOKEN', token: 1 },
])('fails closed on malformed CSRF metadata (%j)', async value => {
  const fetcher = mock(json(value));
  await expect(auth.logout()).rejects.toMatchObject({ status: 0 });
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(fetcher).toHaveBeenCalledWith('/api/auth/csrf', expect.objectContaining({ method: 'GET' }));
});

it('preserves encoded queries and explicit text responses', async () => {
  const fetcher = mock(new Response('name,status\nAlpha,ACTIVE', { headers: { 'Content-Type': 'text/plain' } }));
  const path = '/api/projects?query=R%26D&offset=0';
  await expect(request<string>(path, { response: 'text' })).resolves.toBe('name,status\nAlpha,ACTIVE');
  expect(fetcher).toHaveBeenCalledWith(path, expect.objectContaining({ method: 'GET', headers: expect.any(Headers) }));
  const init = fetcher.mock.calls[0][1] as RequestInit;
  expect((init.headers as Headers).get('Accept')).toBe('text/plain');
});

it('supports HEAD and 205 without interpreting an absent response body', async () => {
  const fetcher = mock(new Response(null), csrf(), new Response(null, { status: 205 }));
  await expect(request('/api/example', { method: 'HEAD' })).resolves.toBeUndefined();
  await expect(request('/api/projects/example', { method: 'PUT', body: {} })).resolves.toBeUndefined();
  expect(fetcher.mock.calls.map(call => call[0])).toEqual(['/api/example', '/api/auth/csrf', '/api/projects/example']);
});

it('passes the same cancellation signal through CSRF and the protected mutation', async () => {
  const controller = new AbortController();
  const fetcher = mock(csrf(), new Response(null, { status: 204 }));
  await request('/api/projects/example', { method: 'PATCH', body: {}, signal: controller.signal });
  expect(fetcher.mock.calls).toHaveLength(2);
  for (const [, init] of fetcher.mock.calls) expect((init as RequestInit).signal).toBe(controller.signal);
});

it('does not expire the session for expected auth failures, but expires it for a business 401', async () => {
  const expired = vi.fn();
  window.addEventListener('epms:session-expired', expired);
  try {
    mock(new Response(null, { status: 401 }), csrf(), new Response(null, { status: 401 }), new Response(null, { status: 403 }), new Response(null, { status: 401 }));
    await expect(auth.currentUser()).rejects.toMatchObject({ status: 401 });
    await expect(auth.login('fixture@example.test', 'fixture')).rejects.toMatchObject({ status: 401 });
    await expect(request('/api/projects')).rejects.toMatchObject({ status: 403 });
    expect(expired).not.toHaveBeenCalled();
    await expect(request('/api/projects')).rejects.toMatchObject({ status: 401 });
    expect(expired).toHaveBeenCalledTimes(1);
  } finally { window.removeEventListener('epms:session-expired', expired); }
});

it('notifies the correct workspaces only after successful relevant mutations', async () => {
  const employees = vi.fn();
  const projects = vi.fn();
  window.addEventListener('epms:employee-actions-changed', employees);
  window.addEventListener('epms:project-notices-changed', projects);
  try {
    mock(csrf(), new Response(null, { status: 204 }), csrf(), new Response(null, { status: 204 }), csrf(), json({}, 409), json({}), csrf(), new Response(null, { status: 204 }));
    await request('/api/employees/example', { method: 'PATCH', body: {} });
    expect(employees).toHaveBeenCalledTimes(1);
    expect(projects).not.toHaveBeenCalled();
    await request('/api/project-notifications/example', { method: 'POST', body: {} });
    expect(projects).toHaveBeenCalledTimes(1);
    await expect(request('/api/projects/example', { method: 'PUT', body: {} })).rejects.toMatchObject({ status: 409 });
    await request('/api/employees/example');
    await request('/api/team-notifications/example', { method: 'POST', body: {} });
    expect(projects).toHaveBeenCalledTimes(1);
    expect(employees).toHaveBeenCalledTimes(2);
  } finally {
    window.removeEventListener('epms:employee-actions-changed', employees);
    window.removeEventListener('epms:project-notices-changed', projects);
  }
});
