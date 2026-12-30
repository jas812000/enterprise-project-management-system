import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Link, Navigate, useNavigate } from 'react-router';
import { recovery, useRecoveryAvailability, useRecoveryEnabled } from '../auth/recovery';
import { useSession } from '../auth/session';
import { Button, PageHeading, Status } from '../components/ui';
import { CredentialField, SessionCheck } from './Authentication';

export function ForgotPassword() {
  const { enabled, assistedEnabled } = useRecoveryAvailability();
  const [assisted, setAssisted] = useState(false);
  const { session } = useSession();
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState(false);
  const [error, setError] = useState('');
  const locked = useRef(false);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current || !enabled) return;
    const form = event.currentTarget;
    locked.current = true; setBusy(true); setError('');
    try {
      await recovery.request(String(new FormData(form).get('email')), assisted && assistedEnabled);
      form.reset(); setSent(true);
    } catch { setError('Password recovery is temporarily unavailable. Please try again later.'); }
    finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'authenticated') return <Navigate replace to="/" />;
  if (session.kind !== 'anonymous') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Forgot Password?</PageHeading>
    {!enabled ? <p>Password recovery is currently unavailable. Contact your security administrator.</p> : sent ?
      <Status>{assisted && assistedEnabled ? 'If an eligible account exists, a recovery request has been recorded. Contact an authorized recovery officer for face-to-face identity verification.' : 'If an eligible account exists, instructions will be sent. Check your email. Privileged accounts require independent identity verification.'}</Status> :
      <>{assisted && assistedEnabled ?
        <p>Request face-to-face recovery. Two independent authorized officers must verify your identity. No password reset link is needed.</p> :
        <p>Have your registered email inbox open. A reset link expires in five minutes. Privileged accounts must use assisted recovery.</p>}
        {error && <Status error>{error}</Status>}
        <form className="auth-form" onSubmit={event => void submit(event)}>
          {assistedEnabled && <fieldset><legend>Recovery method</legend>
            <div><label><input type="radio" name="method" checked={!assisted} disabled={busy} onChange={() => setAssisted(false)} /> Email Password Recovery</label></div>
            <div><label><input type="radio" name="method" checked={assisted} disabled={busy} onChange={() => setAssisted(true)} /> Assisted Account Recovery</label></div>
            {assisted && <p>Prepare a new permanent password. Two independent officers verify your identity face-to-face. Use your temporary password within three minutes and establish your permanent password within five minutes. Never share your permanent password.</p>}
          </fieldset>}
          <CredentialField id="recovery-email" name="email" label="Email address" type="email" autoComplete="email" disabled={busy} />
          <Button intent="primary" pending={busy} type="submit" disabled={busy}>{busy ? 'Requesting…' : assisted && assistedEnabled ? 'Request Assisted Recovery' : 'Send Password Reset Link'}</Button>
        </form></>}
    <p><Link to="/login">Return to Sign In</Link></p></section>;
}

export function ResetPassword() {
  const navigate = useNavigate();
  const enabled = useRecoveryEnabled();
  const { session, clear } = useSession();
  const [token, setToken] = useState(() => new URLSearchParams(window.location.hash.slice(1)).get('token') ?? '');
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  const [error, setError] = useState('');
  const [resetCount, setResetCount] = useState(0);
  const formRef = useRef<HTMLFormElement>(null);
  const locked = useRef(false);
  useEffect(() => {
    // The token stays in component memory only, never browser storage or a URL query parameter.
    window.history.replaceState(window.history.state, '', window.location.pathname + window.location.search);
  }, []);
  useEffect(() => {
    if (resetCount > 0 && !busy) formRef.current?.querySelector<HTMLInputElement>('#recovery-new')?.focus();
  }, [resetCount, busy]);
  useEffect(() => {
    if (!done) return;
    const timeout = window.setTimeout(() => navigate('/login', { replace: true }), 5000);
    return () => window.clearTimeout(timeout);
  }, [done, navigate]);
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current || !enabled) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    const next = String(data.get('next')).normalize('NFC');
    const confirmation = String(data.get('confirmation')).normalize('NFC');
    if (next !== confirmation) {
      form.reset(); setResetCount(value => value + 1);
      setError('New passwords do not match. Please re-enter both password fields.'); return;
    }
    if (Array.from(next).length < 15 || Array.from(next).length > 128) {
      form.reset(); setResetCount(value => value + 1);
      setError('Use 15–128 characters. Please re-enter both password fields.'); return;
    }
    locked.current = true; setBusy(true); setError('');
    try {
      await recovery.complete(token, next);
      form.reset(); setToken(''); setDone(true); clear();
    } catch {
      form.reset(); setResetCount(value => value + 1);
      setError('Password reset rejected. The link may be invalid or expired, or the password may not meet security requirements. Re-enter both password fields or request a new link if necessary.');
    } finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'authenticated') return <section className="panel auth-panel"><PageHeading>Reset Password</PageHeading>
    <p>Sign out and reopen your email reset link in a private browser window.</p><Link to="/">Return to Workspace</Link></section>;
  if (session.kind !== 'anonymous') return <SessionCheck />;
  return <section className="panel auth-panel"><PageHeading>Reset Password</PageHeading>
    {done ? <Status success><span className="auth-notice-lines">{'Password successfully reset.\nSign in using your new password.'}</span></Status> : !enabled || !/^[A-Za-z0-9_-]{43}$/.test(token) ?
      <p>Recovery is unavailable or the link is invalid. Request a new link or contact your security administrator.</p> :
      <><p id="recovery-policy">Use 15–128 characters and choose a different, uncompromised password.</p>
        {error && <Status error>{error}</Status>}
        <form key={resetCount} ref={formRef} className="auth-form" onSubmit={event => void submit(event)}>
          <CredentialField id="recovery-new" name="next" label="New password" autoComplete="new-password" aria-describedby="recovery-policy" disabled={busy} />
          <CredentialField id="recovery-confirm" name="confirmation" label="Confirm new password" autoComplete="new-password" disabled={busy} />
          <Button intent="primary" pending={busy} type="submit" disabled={busy}>{busy ? 'Resetting…' : 'Reset Password'}</Button>
        </form></>}
    {!done && <p><Link to="/forgot-password">Request a New Link</Link></p>}
    <p><Link to="/login">Return to Sign In</Link></p></section>;
}
