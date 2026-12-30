export type CsrfToken = { headerName: string; parameterName: string; token: string };
export type CurrentUser = { userId: string; email: string; firstName: string; lastName: string; mustChangePassword: boolean; initialAccessRestricted?: boolean; externalStakeholder?: boolean };
type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE' | 'HEAD';
type Options = { method?: Method; body?: unknown; response?: 'json' | 'blob' | 'text'; signal?: AbortSignal };
export class ApiError extends Error {
  constructor(public readonly status: number, public readonly problem: unknown = undefined, public readonly retryAfter: string | null = null) {
    super(status === 0 ? 'Unable to contact EPMS.' : `EPMS request failed (${status}).`);
    this.name = 'ApiError';
  }
}
function apiPath(path: string): string {
  const url = new URL(path, 'https://epms.invalid');
  if (!path.startsWith('/api/') || url.origin !== 'https://epms.invalid' || !url.pathname.startsWith('/api/') || url.hash || path.includes('\\')) throw new TypeError('Only relative EPMS API paths are allowed.');
  return url.pathname + url.search;
}
async function send(path: string, init: RequestInit): Promise<Response> {
  try { return await fetch(path, { ...init, credentials: 'same-origin', redirect: 'error', cache: 'no-store' }); }
  catch (error) { if (init.signal?.aborted || (error instanceof Error && error.name === 'AbortError')) throw error; throw new ApiError(0); }
}
async function check(response: Response): Promise<void> {
  if (response.ok) return;
  let problem: unknown;
  try { problem = response.headers.get('content-type')?.includes('json') ? await response.json() : await response.text(); } catch { /* invalid error body */ }
  throw new ApiError(response.status, problem, response.headers.get('retry-after'));
}
export async function request<T = unknown>(path: string, options: Options = {}): Promise<T> {
  const url = apiPath(path);
  const method = options.method ?? 'GET';
  const headers = new Headers({ Accept: options.response === 'blob' ? '*/*' : options.response === 'text' ? 'text/plain' : 'application/json, application/problem+json' });
  let body: BodyInit | undefined;
  if (options.body !== undefined) {
    if (method === 'GET' || method === 'HEAD') throw new TypeError('Read requests cannot have a body.');
    if (options.body instanceof FormData || options.body instanceof URLSearchParams) body = options.body;
    else { headers.set('Content-Type', 'application/json'); body = JSON.stringify(options.body); }
  }
  if (method !== 'GET' && method !== 'HEAD') {
    const csrf = await request<CsrfToken>('/api/auth/csrf', { signal: options.signal });
    if (!csrf || typeof csrf.headerName !== 'string' || !/^X-[A-Za-z0-9-]+$/i.test(csrf.headerName) || typeof csrf.token !== 'string' || !csrf.token) throw new ApiError(0);
    headers.set(csrf.headerName, csrf.token);
  }
  const result = await send(url, { method, headers, body, signal: options.signal });
  if (result.status === 401 && !['/api/auth/login', '/api/auth/me', '/api/auth/logout', '/api/auth/change-password', '/api/auth/csrf', '/api/auth/recovery/assisted/sign-in', '/api/auth/recovery/assisted/session', '/api/auth/recovery/assisted/change-password'].includes(url)) window.dispatchEvent(new Event('epms:session-expired'));
  await check(result);
  if (method !== 'GET' && method !== 'HEAD' && (/^\/api\/employees(?:\/|$)/.test(url) || url.startsWith('/api/team-notifications/'))) {
    window.dispatchEvent(new Event('epms:employee-actions-changed'));
  }
  if (method !== 'GET' && method !== 'HEAD' && /^\/api\/(projects|project-notifications)(?:\/|$)/.test(url)) {
    window.dispatchEvent(new Event('epms:project-notices-changed'));
  }
  if (result.status === 204 || result.status === 205 || method === 'HEAD') return undefined as T;
  if (options.response === 'blob') return await result.blob() as T;
  const text = await result.text();
  if (!text) return undefined as T;
  if (options.response === 'text') return text as T;
  try { return JSON.parse(text) as T; } catch { throw new ApiError(result.status, 'Invalid JSON response'); }
}
export const auth = {
  csrf: (signal?: AbortSignal) => request<CsrfToken>('/api/auth/csrf', { signal }),
  currentUser: (signal?: AbortSignal) => request<CurrentUser>('/api/auth/me', { signal }),
  login: (username: string, password: string) => request<{ authenticated: boolean; recoveryRequired?: boolean; expiresAt?: string }>('/api/auth/login', { method: 'POST', body: new URLSearchParams({ username, password }) }),
  logout: () => request<void>('/api/auth/logout', { method: 'POST' }),
  changePassword: (currentPassword: string, newPassword: string) => request<void>('/api/auth/change-password', { method: 'POST', body: { currentPassword, newPassword } }),
};
