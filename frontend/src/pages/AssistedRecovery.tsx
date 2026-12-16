import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Navigate, useNavigate } from 'react-router';
import { ApiError, auth } from '../api/client';
import { assistedRecovery, useAssistedRecoveryOfficer } from '../auth/recovery';
import type { AssistedRequest } from '../auth/recovery';
import { useSession } from '../auth/session';
import { Button, PageHeading, Status } from '../components/ui';
import { CredentialField, SessionCheck } from './Authentication';

function useRemaining(deadline: string | null) {
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    if (!deadline) return;
    const timer = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, [deadline]);
  return deadline ? Math.max(0, Math.ceil((Date.parse(deadline) - now) / 1000)) : 0;
}
function timeLabel(seconds: number) {
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
}

export function AssistedRecoveryWorkspace() {
  const allowed = useAssistedRecoveryOfficer();
  const [pending, setPending] = useState<AssistedRequest[]>([]);
  const [selected, setSelected] = useState<AssistedRequest | null>(null);
  const [issued, setIssued] = useState<{ temporaryPassword: string; expiresAt: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const locked = useRef(false);
  const remaining = useRemaining(issued?.expiresAt ?? null);
  const approvalRemaining = useRemaining(selected?.approvalDeadline ?? null);
  const [approvalReset, setApprovalReset] = useState(0);
  const approvalForm = useRef<HTMLFormElement>(null);
  useEffect(() => {
    if (approvalReset > 0 && !busy) approvalForm.current?.querySelector<HTMLInputElement>('#officer-password')?.focus();
  }, [approvalReset, busy]);
  useEffect(() => {
    if (!allowed) return;
    const controller = new AbortController();
    const refresh = () => {
      void assistedRecovery.queue(controller.signal).then(result => {
        if (!controller.signal.aborted) setPending(result);
      }).catch(() => { if (!controller.signal.aborted) setError('Unable to load pending recovery requests.'); });
    };
    refresh();
    const timer = window.setInterval(refresh, 15000);
    return () => { controller.abort(); window.clearInterval(timer); };
  }, [allowed]);
  useEffect(() => {
    if (!issued || remaining > 0) return;
    const timer = window.setTimeout(() => setIssued(null), 0);
    return () => window.clearTimeout(timer);
  }, [issued, remaining]);
  async function refresh() {
    try { setPending(await assistedRecovery.queue()); }
    catch { setError('Unable to load pending recovery requests.'); }
  }
  async function approve(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!allowed || !selected || locked.current || issued || approvalRemaining <= 0) return;
    if (!pending.some(item => item.requestId === selected.requestId && item.stage === selected.stage)) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    locked.current = true; setBusy(true); setError(''); setNotice('');
    try {
      const result = await assistedRecovery.approve(selected.requestId, selected.stage,
        String(data.get('officerPassword')), data.has('verified'));
      if (result.stage !== selected.stage) throw new Error('Invalid approval response');
      if (result.stage === 'SECOND') {
        if (!result.temporaryPassword || !result.expiresAt || !Number.isFinite(Date.parse(result.expiresAt))) {
          throw new Error('Invalid temporary credential response');
        }
        setIssued({ temporaryPassword: result.temporaryPassword, expiresAt: result.expiresAt });
        setNotice('Second approval recorded. Communicate the temporary password face-to-face now.');
      } else setNotice('First approval recorded. Other eligible officers are notified automatically.');
      form.reset(); setSelected(null); await refresh();
    } catch {
      setApprovalReset(value => value + 1);
      setError('Approval was not confirmed. Check your own password, identity verification and current authority. Repeated requests may be temporarily rate limited.');
      await refresh();
    } finally { locked.current = false; setBusy(false); }
  }
  if (!allowed) return <section className="panel"><PageHeading>Account Recovery</PageHeading>
    <p>Account recovery is unavailable or you do not have recovery authority.</p></section>;
  return <section className="panel"><PageHeading>Account Recovery</PageHeading>
    <p>Independently verify the account owner face-to-face. First and second approvals must be made by different authorized officers. Never approve your own recovery.</p>
    <p>For second approval, the account owner must have the Sign In page ready and a new permanent password in mind.</p>
    {notice && <Status>{notice}</Status>}{error && <Status error>{error}</Status>}
    {issued && remaining > 0 ? <section className="panel" aria-label="One-time temporary password">
      <h2>Temporary Password Issued</h2>
      <p>Communicate this password directly to the account owner. Do not send it by email, chat or text.</p>
      <p><code aria-label="Temporary password">{issued.temporaryPassword}</code></p>
      <p>Expires in <strong>{timeLabel(remaining)}</strong></p>
      {remaining <= 60 && <Status error>Less than one minute remains.</Status>}
      <p>Ask the owner to enter this password in the usual Sign In page. The password can be used once. Closing this display hides the password permanently. It does not cancel recovery or invalidate the password before its expiration.</p>
      <Button intent="secondary" onClick={() => setIssued(null)}>Close Temporary Password</Button>
    </section> : <>
      <h2>Pending Recovery Requests</h2>
      <Button intent="secondary" disabled={busy} onClick={() => void refresh()}>Refresh Requests</Button>
      {pending.length === 0 && <p>No requests currently require your approval.</p>}
      {(['FIRST', 'SECOND'] as const).map(stage => {
        const requests = pending.filter(item => item.stage === stage);
        const headingId = `recovery-${stage.toLowerCase()}-heading`;
        return <section key={stage} aria-labelledby={headingId}>
          <h3 id={headingId}>{stage === 'FIRST' ? 'Awaiting First Approval' : 'Awaiting Independent Second Approval'}</h3>
          {requests.length === 0 && <p>No requests awaiting this approval.</p>}
          {requests.map(item => {
            const expanded = selected?.requestId === item.requestId && selected.stage === item.stage;
            const reviewId = `review-${item.requestId}-${item.stage}`;
            return <div className="panel" key={item.requestId}>
              <p><strong>{item.targetName}</strong></p>
              <p>Email: {item.targetEmail}</p>
              <p>Role(s): {item.targetRoles || 'None assigned'}</p>
              <p>Department: {item.department || 'Not assigned'}</p>
              <p>Approval deadline: {new Date(item.approvalDeadline).toLocaleString()}</p>
              <Button intent="secondary" disabled={busy} aria-expanded={expanded} aria-controls={reviewId}
                onClick={() => { setSelected(expanded ? null : item); setError(''); }}>
                {expanded ? 'Close Review' : 'Review Recovery Request'}
              </Button>
              <div id={reviewId} hidden={!expanded}>
                {expanded && <form key={reviewId} ref={approvalForm} className="auth-form" onSubmit={event => void approve(event)}>
                  <h4>Review {item.stage === 'FIRST' ? 'First' : 'Second'} Approval</h4>
                  <p><strong>Recovery Reference:</strong> {item.requestId}</p>
                  <p>Approval time remaining: <strong>{timeLabel(approvalRemaining)}</strong></p>
                  {item.firstOfficerName && <p>First approval: {item.firstOfficerName} ({item.firstOfficerRoles || 'Recovery officer'})</p>}
                  <p>EPMS generates the recovery reference automatically. Verify the person face-to-face before approving.</p>
                  <label><input type="checkbox" name="verified" required disabled={busy} /> I independently verified the account owner face-to-face.</label>
                  <CredentialField key={approvalReset} id="officer-password" name="officerPassword" label="Confirm your own EPMS password" autoComplete="current-password" disabled={busy} />
                  <div className="organization-actions"><Button intent="success" pending={busy} type="submit" disabled={busy || approvalRemaining <= 0}>{item.stage === 'FIRST' ? 'Approve First Verification' : 'Approve and Issue Temporary Password'}</Button>
                  <Button intent="secondary" disabled={busy} onClick={() => { setSelected(null); setError(''); }}>Cancel Review</Button></div>
                </form>}
              </div>
            </div>;
          })}
        </section>;
      })}
    </>}
  </section>;
}

export function RestrictedPasswordChange() {
  const { session, clear } = useSession();
  const navigate = useNavigate();
  const [deadline, setDeadline] = useState<string | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [reset, setReset] = useState(0);
  const formRef = useRef<HTMLFormElement>(null);
  const locked = useRef(false);
  const remaining = useRemaining(deadline);
  useEffect(() => {
    const controller = new AbortController();
    void assistedRecovery.status(controller.signal).then(result => {
      if (!controller.signal.aborted && Number.isFinite(Date.parse(result.expiresAt))) setDeadline(result.expiresAt);
    }).catch(() => { if (!controller.signal.aborted) setDeadline(null); })
      .finally(() => { if (!controller.signal.aborted) setLoaded(true); });
    return () => controller.abort();
  }, []);
  useEffect(() => {
    if (reset > 0 && !busy) formRef.current?.querySelector<HTMLInputElement>('#permanent-password')?.focus();
  }, [reset, busy]);
  async function cancel() {
    try { await auth.logout(); clear(); navigate('/login', { replace: true }); }
    catch { setError('Unable to confirm sign out. Close this browser session or wait for recovery to expire.'); }
  }
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current || remaining <= 0) return;
    const form = event.currentTarget;
    const data = new FormData(form);
    const next = String(data.get('next')).normalize('NFC');
    if (next !== String(data.get('confirmation')).normalize('NFC') || Array.from(next).length < 15 || Array.from(next).length > 128) {
      form.reset(); setReset(value => value + 1); setError('Enter matching passwords of 15–128 characters.'); return;
    }
    locked.current = true; setBusy(true); setError('');
    try {
      await assistedRecovery.changePassword(next);
      form.reset(); clear('Password changed. Sign in with your new password.'); navigate('/login', { replace: true });
    } catch (cause) {
      form.reset(); setReset(value => value + 1);
      setError('Password change rejected. Choose a different, uncompromised password. If recovery expired, request again.');
      if (cause instanceof ApiError && cause.status === 401) setDeadline(null);
    } finally { locked.current = false; setBusy(false); }
  }
  if (session.kind === 'authenticated') return <Navigate to="/" replace />;
  if (session.kind !== 'anonymous') return <SessionCheck />;
  return <section className="panel auth-panel restricted-password-panel"><PageHeading>Establish Permanent Password</PageHeading>
    {!loaded ? <Status>Checking restricted recovery session…</Status> : !deadline || remaining <= 0 ?
      <><Status error>Recovery session expired or unavailable. A new independently authorized recovery is required.</Status><Button intent="secondary" disabled={busy} onClick={() => void cancel()}>Clear expired session and return to Sign In</Button></> : <>
        <p>Your restricted session expires in <strong>{timeLabel(remaining)}</strong>. No workspace access is granted.</p>
        {remaining <= 60 && <Status error>Less than one minute remains.</Status>}
        <p>Use 15–128 characters. Never disclose your permanent password to a recovery officer.</p>
        {error && <Status error>{error}</Status>}
        <form key={reset} ref={formRef} className="auth-form" onSubmit={event => void submit(event)}>
          <CredentialField id="permanent-password" name="next" label="New password" autoComplete="new-password" disabled={busy} />
          <CredentialField id="permanent-confirm" name="confirmation" label="Confirm new password" autoComplete="new-password" disabled={busy} />
          <div className="restricted-password-actions">
            <Button intent="primary" pending={busy} type="submit" disabled={busy}>{busy ? 'Changing Password…' : 'Change Password'}</Button>
            <Button intent="secondary" disabled={busy} onClick={() => void cancel()}>Cancel Recovery</Button>
          </div>
        </form>
      </>}
  </section>;
}
