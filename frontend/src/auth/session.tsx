import { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { ApiError, auth } from '../api/client';
import type { CurrentUser } from '../api/client';

type Session = { kind: 'checking' | 'unavailable' } | { kind: 'anonymous'; notice?: string } | { kind: 'authenticated'; user: CurrentUser };
type SessionContext = { session: Session; refresh: () => Promise<void>; clear: (notice?: string) => void };
const Context = createContext<SessionContext | null>(null);
export function useSession() {
  const context = useContext(Context);
  if (!context) throw new Error('Missing session provider');
  return context;
}
export function SessionProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session>({ kind: 'checking' });
  const active = useRef<AbortController | null>(null);
  const clear = useCallback((notice?: string) => {
    active.current?.abort();
    active.current = null;
    setSession({ kind: 'anonymous', notice });
  }, []);
  const load = useCallback(async () => {
    active.current?.abort();
    const controller = new AbortController();
    active.current = controller;
    let next: Session;
    try {
      const user = await auth.currentUser(controller.signal);
      if (!user || typeof user.userId !== 'string' || typeof user.email !== 'string' || typeof user.firstName !== 'string' || typeof user.lastName !== 'string' || typeof user.mustChangePassword !== 'boolean') throw new Error('Invalid identity');
      next = { kind: 'authenticated', user };
    } catch (error) {
      next = { kind: error instanceof ApiError && error.status === 401 ? 'anonymous' : 'unavailable' };
    }
    return { controller, next };
  }, []);
  const refresh = useCallback(async () => {
    setSession({ kind: 'checking' });
    const { controller, next } = await load();
    if (!controller.signal.aborted) setSession(next);
  }, [load]);
  useEffect(() => {
    const expire = () => clear();
    window.addEventListener('epms:session-expired', expire);
    void load().then(({ controller, next }) => {
      if (!controller.signal.aborted) setSession(next);
    });
    return () => { active.current?.abort(); window.removeEventListener('epms:session-expired', expire); };
  }, [load, clear]);
  return <Context.Provider value={{ session, refresh, clear }}>{children}</Context.Provider>;
}
