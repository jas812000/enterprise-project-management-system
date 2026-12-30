import { acknowledgeViewedCorrections, forgetViewedCorrections } from '../api/correctionNotifications';
import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Link, Navigate, useNavigate } from 'react-router';
import { useRecoveryAvailability } from '../auth/recovery';
import { ApiError, auth } from '../api/client';
import { useSession } from '../auth/session';
import { Button, PageHeading, Status } from '../components/ui';

function message(error: unknown, action: 'login' | 'password' | 'logout') {
  if (error instanceof ApiError) {
    if (error.status === 401) return action === 'login' ? 'Invalid email or password.' : 'Your session has expired. Sign in again.';
    if (error.status === 403) return 'Request denied. Check your session and try again.';
    if (error.status === 429) return 'Too many attempts. Try again later.';
    if (error.status === 400 && action === 'password') return 'Password change rejected. Check your current password and choose a different, uncompromised password.';
  }
  return 'EPMS is temporarily unavailable. Try again.';
}
export function SessionCheck() {
  const { session, refresh } = useSession();
  return session.kind === 'unavailable' ? <><PageHeading>Connection unavailable</PageHeading><Status error>Unable to verify your session.</Status><Button intent="secondary" onClick={() => void refresh()}>Try again</Button></> : <Status>Checking session…</Status>;
}
export function CredentialField({ id, name, label, autoComplete, disabled, type = 'password', ...props }: {
  id: string; name: string; label: string; autoComplete: string; disabled: boolean;
  type?: 'email' | 'password'; 'aria-describedby'?: string;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [visible, setVisible] = useState(false);
  function clear() {
    if (input.current) {
      input.current.value = '';
      setVisible(false);
      input.current.focus();
    }
  }
  return <div className="field"><label htmlFor={id}>{label}</label>
    <div className={`password-field ${type === 'email' ? 'email-field' : ''}`}>
      <input ref={input} id={id} name={name} type={type === 'email' ? 'email' : visible ? 'text' : 'password'} autoComplete={autoComplete} required disabled={disabled} {...props} />
      {type === 'password' && <Button intent="plain" className="password-control" aria-label={`${visible ? 'Hide' : 'Show'} ${label.toLowerCase()}`} aria-pressed={visible} disabled={disabled} onClick={() => setVisible(value => !value)}>
        <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z" /><circle cx="12" cy="12" r="3" />
          {visible && <path d="m3 3 18 18" />}
        </svg>
      </Button>}
      <Button intent="plain" className="password-control" aria-label={`Clear ${label.toLowerCase()}`} disabled={disabled} onClick={clear}>
        <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round"><path d="m6 6 12 12M18 6 6 18" /></svg>
      </Button>
    </div>
  </div>;
}
export function Login() {
  const { session, refresh } = useSession();
  const { enabled: recoveryEnabled } = useRecoveryAvailability();
  const navigate = useNavigate();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [resetCount, setResetCount] = useState(0);
  const loginForm = useRef<HTMLFormElement>(null);
  const locked = useRef(false);
  useEffect(() => {
    if (resetCount > 0 && !busy) loginForm.current?.querySelector<HTMLInputElement>('#login-password')?.focus();
  }, [resetCount, busy]);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current) return;
    locked.current = true; setBusy(true); setError('');
    const form = event.currentTarget;
    const data = new FormData(form);
    try {
      const result = await auth.login(String(data.get('email')), String(data.get('password')));
      if (result?.authenticated === false && result.recoveryRequired === true &&
          typeof result.expiresAt === 'string' && Number.isFinite(Date.parse(result.expiresAt))) {
        form.reset();
        navigate('/recovery-password-change', { replace: true });
      } else {
        if (result?.authenticated !== true) throw new Error('Unexpected login response');
        form.reset();
        await refresh();
      }
    } catch (failure) {
      setResetCount(value => value + 1);
      setError(message(failure, 'login'));
    }
    finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'authenticated') return <Navigate replace to={session.user.mustChangePassword ? '/change-password' : '/'} />;
  if (session.kind !== 'anonymous') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Sign in</PageHeading>
    {session.notice && <Status success={session.notice.startsWith('Password changed')} error={!session.notice.startsWith('Password changed')}><span className="auth-notice-lines">{session.notice.replace('Password changed. Sign in', 'Password changed.\nSign in')}</span></Status>}
    {error && <Status error>{error}</Status>}
    <form ref={loginForm} className="auth-form" onSubmit={event => void submit(event)}>
      <CredentialField id="email" name="email" label="Email address" type="email" autoComplete="username" disabled={busy} />
      <CredentialField key={resetCount} id="login-password" name="password" label="Password" autoComplete="current-password" disabled={busy} />
      <Button intent="primary" pending={busy} type="submit" disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</Button>
    </form>{recoveryEnabled && <p><Link to="/forgot-password">Forgot Password?</Link></p>}</section>;
}
export function ChangePassword() {
  const { session, clear } = useSession();
  const [resetCount, setResetCount] = useState(0);
  const passwordForm = useRef<HTMLFormElement>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (resetCount > 0 && !busy) passwordForm.current?.querySelector<HTMLInputElement>('#current')?.focus();
  }, [resetCount, busy]);
  const locked = useRef(false);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    const current = String(data.get('current'));
    const next = String(data.get('next'));
    const normalized = next.normalize('NFC');
    const length = Array.from(normalized).length;
    if (normalized !== String(data.get('confirmation')).normalize('NFC')) {
      form.reset();
      setResetCount(value => value + 1);
      setError('New passwords do not match. Please re-enter all password fields.');
      return;
    }
    if (length < 15 || length > 128 || normalized === current.normalize('NFC')) {
      form.reset();
      setResetCount(value => value + 1);
      setError(length < 15 || length > 128 ? 'Use 15–128 characters. Re-enter all password fields.' : 'Choose a different password. Re-enter all password fields.');
      return;
    }
    locked.current = true; setBusy(true); setError('');
    try {
      await auth.changePassword(current, next);
      form.reset(); clear('Password changed. Sign in with your new password.');
    } catch (failure) {
      form.reset();
      setResetCount(value => value + 1);
      if (failure instanceof ApiError && failure.status === 401) { clear('Your session has expired. Sign in again.'); }
      else setError(`${message(failure, 'password')} Re-enter all password fields.`);
    } finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'anonymous') return <Navigate replace to="/login" />;
  if (session.kind !== 'authenticated') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Change password</PageHeading>
    {session.user.mustChangePassword && <p>You must change your password before accessing EPMS.</p>}
    <p id="password-policy">Use 15–128 characters and choose a different password.</p>
    {error && <Status error>{error}</Status>}
    <form key={resetCount} ref={passwordForm} className="auth-form" onSubmit={event => void submit(event)}>
      <CredentialField id="current" name="current" label="Current password" autoComplete="current-password" disabled={busy} />
      <CredentialField id="next" name="next" label="New password" autoComplete="new-password" aria-describedby="password-policy" disabled={busy} />
      <CredentialField id="confirmation" name="confirmation" label="Confirm new password" autoComplete="new-password" disabled={busy} />
      <Button intent="primary" pending={busy} type="submit" disabled={busy}>{busy ? 'Changing password…' : 'Change password'}</Button>
    </form></section>;
}
export function SignOut() {
  const { session, clear, refresh } = useSession();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const locked = useRef(false);
  async function logout() {
    if (locked.current) return;
    locked.current = true; setBusy(true); setError('');
    const owner = session.kind === 'authenticated' ? session.user.userId : undefined;
    try {
      if (owner) await acknowledgeViewedCorrections(owner);
      await auth.logout(); if (owner) forgetViewedCorrections(owner); clear();
    }
    catch (failure) {
      if (failure instanceof ApiError && failure.status === 401) clear();
      else { setError(message(failure, 'logout')); }
    } finally { locked.current = false; setBusy(false); }
  }
  return <div><Button intent="secondary" pending={busy} disabled={busy} onClick={() => void logout()}>{busy ? 'Signing out…' : 'Sign out'}</Button>{error && <><Status error>{error} Sign-out was not confirmed.</Status><Button intent="secondary" onClick={() => void refresh()}>Check session</Button></>}</div>;
}
