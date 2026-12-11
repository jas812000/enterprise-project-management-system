import { useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Navigate } from 'react-router';
import { ApiError, auth } from '../api/client';
import { useSession } from '../auth/session';
import { Button, Field, PageHeading, Status } from '../components/ui';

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
  return session.kind === 'unavailable' ? <><PageHeading>Connection unavailable</PageHeading><Status error>Unable to verify your session.</Status><Button onClick={() => void refresh()}>Try again</Button></> : <Status>Checking session…</Status>;
}
export function Login() {
  const { session, refresh } = useSession();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [visible, setVisible] = useState(false);
  const locked = useRef(false);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current) return;
    locked.current = true; setBusy(true); setError('');
    const form = event.currentTarget;
    const data = new FormData(form);
    try {
      const result = await auth.login(String(data.get('email')), String(data.get('password')));
      if (result?.authenticated !== true) throw new Error('Unexpected login response');
      form.reset();
      await refresh();
    } catch (failure) { setError(message(failure, 'login')); }
    finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'authenticated') return <Navigate replace to={session.user.mustChangePassword ? '/change-password' : '/'} />;
  if (session.kind !== 'anonymous') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Sign in</PageHeading>
    {session.notice && <Status>{session.notice}</Status>}
    {error && <Status error>{error}</Status>}
    <form className="auth-form" onSubmit={event => void submit(event)}>
      <Field id="email" name="email" label="Email address" type="email" autoComplete="username" required disabled={busy} />
      <Field id="login-password" name="password" label="Password" type={visible ? 'text' : 'password'} autoComplete="current-password" required disabled={busy} />
      <Button aria-pressed={visible} disabled={busy} onClick={() => setVisible(value => !value)}>{visible ? 'Hide password' : 'Show password'}</Button>
      <Button type="submit" disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</Button>
    </form></section>;
}
export function ChangePassword() {
  const { session, clear } = useSession();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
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
    if (length < 15 || length > 128) { setError('Use 15–128 characters.'); return; }
    if (normalized !== String(data.get('confirmation')).normalize('NFC')) { setError('New passwords do not match.'); return; }
    if (normalized === current.normalize('NFC')) { setError('Choose a different password.'); return; }
    locked.current = true; setBusy(true); setError('');
    try {
      await auth.changePassword(current, next);
      form.reset(); clear('Password changed. Sign in with your new password.');
    } catch (failure) {
      if (failure instanceof ApiError && failure.status === 401) { clear('Your session has expired. Sign in again.'); }
      else setError(message(failure, 'password'));
    } finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'anonymous') return <Navigate replace to="/login" />;
  if (session.kind !== 'authenticated') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Change password</PageHeading>
    {session.user.mustChangePassword && <p>You must change your password before accessing EPMS.</p>}
    <p id="password-policy">Use 15–128 characters and choose a different password.</p>
    {error && <Status error>{error}</Status>}
    <form className="auth-form" onSubmit={event => void submit(event)}>
      <Field id="current" name="current" label="Current password" type="password" autoComplete="current-password" required disabled={busy} />
      <Field id="next" name="next" label="New password" type="password" autoComplete="new-password" aria-describedby="password-policy" required disabled={busy} />
      <Field id="confirmation" name="confirmation" label="Confirm new password" type="password" autoComplete="new-password" required disabled={busy} />
      <Button type="submit" disabled={busy}>{busy ? 'Changing password…' : 'Change password'}</Button>
    </form></section>;
}
export function SignOut() {
  const { clear, refresh } = useSession();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const locked = useRef(false);
  async function logout() {
    if (locked.current) return;
    locked.current = true; setBusy(true); setError('');
    try { await auth.logout(); clear(); }
    catch (failure) {
      if (failure instanceof ApiError && failure.status === 401) clear();
      else { setError(message(failure, 'logout')); }
    } finally { locked.current = false; setBusy(false); }
  }
  return <div><Button disabled={busy} onClick={() => void logout()}>{busy ? 'Signing out…' : 'Sign out'}</Button>{error && <><Status error>{error} Sign-out was not confirmed.</Status><Button onClick={() => void refresh()}>Check session</Button></>}</div>;
}
