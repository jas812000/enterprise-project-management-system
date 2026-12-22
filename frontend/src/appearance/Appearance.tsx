import { createContext, useContext, useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { ApiError, request } from '../api/client';
import { useSession } from '../auth/session';
import { Button, PageHeading, Status } from '../components/ui';
import { useFeedback } from '../components/useFeedback';

export type Preferences = { theme: 'SYSTEM' | 'LIGHT' | 'DARK'; density: 'COMFORTABLE' | 'COMPACT'; sidebar: 'EXPANDED' | 'COLLAPSED'; version: number };
const defaults: Preferences = { theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 };
const path = '/api/settings/appearance';
function validated(value: Preferences): Preferences {
  if (!value || !['SYSTEM', 'LIGHT', 'DARK'].includes(value.theme) || !['COMFORTABLE', 'COMPACT'].includes(value.density) || !['EXPANDED', 'COLLAPSED'].includes(value.sidebar) || !Number.isSafeInteger(value.version) || value.version < 0) throw new Error('Invalid appearance response');
  return value;
}
type State = { preferences: Preferences; ready: boolean; error: string; busy: boolean; save: (next: Preferences) => Promise<boolean>; reload: () => void };
const Context = createContext<State | null>(null);
export function useAppearance() { const state = useContext(Context); if (!state) throw new Error('Missing appearance provider'); return state; }
export function AppearanceProvider({ children }: { children: ReactNode }) {
  const { session } = useSession();
  const account = session.kind === 'authenticated' && !session.user.mustChangePassword ? session.user.userId : null;
  return <AccountAppearance key={account ?? 'guest'} enabled={account !== null}>{children}</AccountAppearance>;
}
function AccountAppearance({ children, enabled }: { children: ReactNode; enabled: boolean }) {
  const [preferences, setPreferences] = useState(defaults);
  const [ready, setReady] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [revision, setRevision] = useState(0);
  const active = useRef<AbortController | null>(null);
  const locked = useRef(false);
  useEffect(() => {
    if (!enabled) return;
    const controller = new AbortController();
    active.current = controller;
    void request<Preferences>(path, { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) { setPreferences(validated(value)); setReady(true); setError(''); }
    }).catch(() => { if (!controller.signal.aborted) setError('Unable to load appearance preferences.'); });
    return () => controller.abort();
  }, [enabled, revision]);
  function reload() { setReady(false); setError(''); setRevision(value => value + 1); }
  async function save(next: Preferences) {
    const controller = active.current;
    if (!ready || locked.current || !enabled || !controller || controller.signal.aborted) return false;
    locked.current = true; setBusy(true); setError('');
    try {
      const value = await request<Preferences>(path, { method: 'PUT', body: { ...next, version: preferences.version }, signal: controller.signal });
      if (controller.signal.aborted) return false;
      setPreferences(validated(value));
      return true;
    }
    catch (cause) { if (controller.signal.aborted) return false; setReady(false); setError(cause instanceof ApiError && cause.status === 409 ? 'Appearance changed on another device. Reload preferences before saving.' : 'Unable to save appearance. Reload preferences before trying again.'); return false; }
    finally { locked.current = false; if (!controller.signal.aborted) setBusy(false); }
  }
  return <Context.Provider value={{ preferences, ready, busy, error, save, reload }}>
    <div className="appearance-root" data-theme={preferences.theme.toLowerCase()} data-density={preferences.density.toLowerCase()} data-sidebar={preferences.sidebar.toLowerCase()}>{children}</div>
  </Context.Provider>;
}
export function AppearanceSettings() {
  const {session} = useSession();
  const clockKey = session.kind === 'authenticated' ? 'epms-clock-'+session.user.userId : '';
  const { preferences, ready, busy, error, save, reload } = useAppearance();
  const [draft, setDraft] = useState<Preferences>();
  const [clockDraft, setClockDraft] = useState<string>();
  const [feedback, report] = useFeedback();
  const savedClock = localStorage.getItem(clockKey) ?? '12';
  const next = draft ?? preferences;
  const clock = clockDraft ?? savedClock;
  const changed = next.theme !== preferences.theme || next.density !== preferences.density ||
    next.sidebar !== preferences.sidebar || clock !== savedClock;
  function update(value: Partial<Preferences>) {
    report('');
    setDraft({ ...next, ...value });
  }
  async function persist(restore = false) {
    report('');
    const values = restore ? defaults : next;
    const time = restore ? '12' : clock;
    if (await save(values)) {
      localStorage.setItem(clockKey,time);
      setDraft(undefined);
      setClockDraft(undefined);
      report('Appearance preferences are saved.');
    }
  }
  return <><PageHeading>Settings</PageHeading><section className="panel"><h2>Appearance</h2>
    <p>Appearance preferences are saved to your account and restored when you sign in on another device. Task time format is saved on this device.</p>
    {error && <Status error>{error}</Status>}{!ready && !error && <Status>Loading preferences…</Status>}
    <fieldset disabled={!ready || busy} className="organization-fields"><legend>Display Preferences</legend>
      <label htmlFor="clock">Task time format on this device</label><select id="clock" value={clock} onChange={e => {report('');setClockDraft(e.target.value);}}><option value="12">12-hour</option><option value="24">24-hour</option></select>
      <label htmlFor="appearance-theme">Application Theme</label><select id="appearance-theme" value={next.theme} onChange={e => update({theme:e.target.value as Preferences['theme']})}><option value="SYSTEM">System — Follow device settings</option><option value="LIGHT">Light</option><option value="DARK">Dark</option></select>
      <label htmlFor="appearance-density">Display Density</label><select id="appearance-density" value={next.density} onChange={e => update({density:e.target.value as Preferences['density']})}><option value="COMFORTABLE">Comfortable</option><option value="COMPACT">Compact</option></select>
      <label htmlFor="appearance-sidebar">Sidebar</label><select id="appearance-sidebar" value={next.sidebar} onChange={e => update({sidebar:e.target.value as Preferences['sidebar']})}><option value="EXPANDED">Expanded</option><option value="COLLAPSED">Collapsed</option></select>
      <div className="team-section-nav">
        <Button disabled={!changed || busy} onClick={() => void persist()}>Save Changes</Button>
        <Button intent="secondary" disabled={busy} onClick={() => void persist(true)}>Restore Default Appearance</Button>
      </div>
    </fieldset>{busy && <Status>Saving appearance…</Status>}{feedback && <Status success>{feedback}</Status>}
    <Button intent="secondary" disabled={busy} onClick={() => { report(''); setDraft(undefined); setClockDraft(undefined); reload(); }}>Reload Preferences</Button>
  </section></>;
}
