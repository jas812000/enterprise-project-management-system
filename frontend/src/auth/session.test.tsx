import { act, renderHook, waitFor } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import { SessionProvider, useSession } from './session';

const first = { userId: 'first', email: 'first@example.test', firstName: 'First', lastName: 'Fixture', mustChangePassword: false };
const second = { ...first, userId: 'second', email: 'second@example.test', firstName: 'Second' };
const identity = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
function deferred() {
  let resolve!: (response: Response) => void;
  const promise = new Promise<Response>(done => { resolve = done; });
  return { promise, resolve };
}

it.each([null, {}, { ...first, mustChangePassword: 'false' }, { ...first, userId: null }])('fails closed on an invalid successful identity response (%j)', async value => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(identity(value)));
  const { result } = renderHook(useSession, { wrapper: SessionProvider });
  await waitFor(() => expect(result.current.session).toEqual({ kind: 'unavailable' }));
});

it('ignores a late initial identity after refresh establishes a newer session', async () => {
  const older = deferred();
  const newer = deferred();
  const fetcher = vi.fn().mockReturnValueOnce(older.promise).mockReturnValueOnce(newer.promise);
  vi.stubGlobal('fetch', fetcher);
  const { result } = renderHook(useSession, { wrapper: SessionProvider });
  expect(result.current.session.kind).toBe('checking');
  let refreshing!: Promise<void>;
  act(() => { refreshing = result.current.refresh(); });
  expect(fetcher).toHaveBeenCalledTimes(2);
  expect((fetcher.mock.calls[0][1] as RequestInit).signal?.aborted).toBe(true);
  await act(async () => { newer.resolve(identity(second)); await refreshing; });
  expect(result.current.session).toEqual({ kind: 'authenticated', user: second });
  await act(async () => { older.resolve(identity(first)); await older.promise; });
  expect(result.current.session).toEqual({ kind: 'authenticated', user: second });
});

it('never restores protected identity after expiration while refresh is pending', async () => {
  const late = deferred();
  const fetcher = vi.fn().mockResolvedValueOnce(identity(first)).mockReturnValueOnce(late.promise);
  vi.stubGlobal('fetch', fetcher);
  const { result } = renderHook(useSession, { wrapper: SessionProvider });
  await waitFor(() => expect(result.current.session.kind).toBe('authenticated'));
  let refreshing!: Promise<void>;
  act(() => { refreshing = result.current.refresh(); });
  act(() => { window.dispatchEvent(new Event('epms:session-expired')); });
  expect(result.current.session.kind).toBe('anonymous');
  expect((fetcher.mock.calls[1][1] as RequestInit).signal?.aborted).toBe(true);
  await act(async () => { late.resolve(identity(second)); await refreshing; });
  expect(result.current.session.kind).toBe('anonymous');
});

it('aborts a pending identity request when the session provider unmounts', async () => {
  const late = deferred();
  const fetcher = vi.fn().mockReturnValueOnce(late.promise);
  vi.stubGlobal('fetch', fetcher);
  const { unmount } = renderHook(useSession, { wrapper: SessionProvider });
  const signal = (fetcher.mock.calls[0][1] as RequestInit).signal;
  expect(signal?.aborted).toBe(false);
  unmount();
  expect(signal?.aborted).toBe(true);
  await act(async () => { late.resolve(identity(first)); await late.promise; });
});
