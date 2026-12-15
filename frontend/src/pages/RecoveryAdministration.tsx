import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { useLocation } from 'react-router';
import { ApiError } from '../api/client';
import { recovery, useRecoveryAvailability } from '../auth/recovery';
import type { AssistanceCase } from '../auth/recovery';
import { useSession } from '../auth/session';
import { Button, Status } from '../components/ui';

type RecoveryAction = 'create' | 'review' | 'approve';
const caseReferencePattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function handoffReference(hash: string): string {
  const value = new URLSearchParams(hash.slice(1)).get('recovery-case') ?? '';
  return caseReferencePattern.test(value) ? value : '';
}
function reviewLink(caseId: string): string {
  return `${window.location.origin}/settings#recovery-case=${encodeURIComponent(caseId)}`;
}
function recoveryError(cause: unknown, action: RecoveryAction): string {
  if (cause instanceof ApiError) {
    if (cause.status === 401 || cause.status === 403) return 'Recovery authority or session is no longer valid. Sign in with your own authorized account before continuing.';
    if (cause.status === 0 || cause.status >= 500) return 'Recovery service is unavailable. Check the existing case before retrying; an earlier request may have been recorded.';
    if (cause.status === 429) return 'Too many requests. Wait before trying again; check whether an existing case is still pending.';
    if (action === 'review' && cause.status === 404) return 'Recovery case not found or not available to this account. Ask the first officer for the Copy Review Link from User Settings. Do not use the Reference in a security notification email. Confirm you are signed in as a different authorized officer, not the account owner.';
    if (action === 'review' && cause.status === 400) return 'The recovery case reference is invalid. Use the review link or the generated case reference from the first officer, not an email event reference.';
  }
  if (action === 'create') return 'Recovery case could not be created. Check the target email, independent verification, recovery type, and whether an unexpired case already exists. The target cannot be your own account.';
  if (action === 'review') return 'Recovery case could not be reviewed. Paste the full EPMS-generated Recovery Case Reference, not the verification ticket number. Verify your authority and that you are not the account owner.';
  return 'Recovery approval was not confirmed. Review the case again before retrying. It may be expired, already approved, ineligible, rate-limited, or affected by a delivery failure. A different currently authorized officer must approve it.';
}

export function RecoveryAdministration() {
  const { hash } = useLocation();
  return <RecoveryAdministrationForm key={hash} initialCaseId={handoffReference(hash)} />;
}

function RecoveryAdministrationForm({ initialCaseId }: { initialCaseId: string }) {
  const availability = useRecoveryAvailability();
  const enabled = availability.enabled && !availability.assistedEnabled;
  const { session } = useSession();
  const userId = session.kind === 'authenticated' ? session.user.userId : '';
  const [authority, setAuthority] = useState('');
  const [pending, setPending] = useState<AssistanceCase[]>([]);
  const [caseId, setCaseId] = useState(initialCaseId);
  const [createdCaseId, setCreatedCaseId] = useState('');
  const [current, setCurrent] = useState<AssistanceCase | null>(null);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');
  const [handoffNotice, setHandoffNotice] = useState('');
  const locked = useRef(false);
  useEffect(() => {
    if (!enabled || !userId) return;
    const controller = new AbortController();
    void recovery.capability(controller.signal).then(result => {
      if (!controller.signal.aborted) setAuthority(result?.canAssist ? userId : '');
    }).catch(() => { if (!controller.signal.aborted) setAuthority(''); });
    return () => controller.abort();
  }, [enabled, userId]);
  async function execute(action: () => Promise<void>, operation: RecoveryAction) {
    if (locked.current || !enabled || authority !== userId) return;
    locked.current = true; setBusy(true); setNotice(''); setError('');
    try { await action(); }
    catch (cause) { setError(recoveryError(cause, operation)); }
    finally { locked.current = false; setBusy(false); }
  }
  async function refreshPending() {
    await execute(async () => { setPending(await recovery.pending() ?? []); }, 'review');
  }
  function reviewPending(item: AssistanceCase) {
    setCaseId(item.caseId); setCurrent(null);
    void execute(async () => { setCurrent(await recovery.inspect(item.caseId)); }, 'review');
  }
  function start(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = event.currentTarget; const data = new FormData(form);
    if (locked.current) return;
    const email = String(data.get('email')).trim();
    if (session.kind === 'authenticated' && email.toLowerCase() === session.user.email.toLowerCase()) {
      setNotice(''); setError('You cannot initiate recovery for your own account. Ask a different authorized recovery officer.'); return;
    }
    void execute(async () => {
      const result = await recovery.start(email, data.has('emergency'), String(data.get('reference')).trim(), data.has('verified'));
      if (!result || !caseReferencePattern.test(result.caseId)) throw new Error('Invalid recovery case response');
      setCurrent(null); setCaseId(result.caseId); setCreatedCaseId(result.caseId); setHandoffNotice(''); form.reset();
      setNotice('Recovery case created. Use Copy Review Link below and share it with the second officer through an approved internal channel within 15 minutes. No reset link has been issued yet.');
    }, 'create');
  }
  async function copyReviewLink() {
    setHandoffNotice('');
    try {
      await navigator.clipboard.writeText(reviewLink(createdCaseId));
      setHandoffNotice('Review link copied. The second officer must sign in using their own account before opening it.');
    } catch {
      setHandoffNotice('Automatic copy unavailable. Select and copy the Review Link field manually.');
    }
  }
  function inspect(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked.current) return;
    setCurrent(null);
    const reference = caseId.trim();
    if (!caseReferencePattern.test(reference)) {
      setNotice(''); setError('Enter a complete EPMS recovery case reference, or open the review link from the first officer. A verification ticket is not a recovery case reference.'); return;
    }
    void execute(async () => { setCurrent(await recovery.inspect(reference)); }, 'review');
  }
  function approve(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = event.currentTarget; const data = new FormData(form);
    if (!current?.canApprove) return;
    void execute(async () => {
      await recovery.approve(current.caseId, String(data.get('reference')).trim(), data.has('verified'));
      form.reset(); setCurrent(null); setPending(items => items.filter(item => item.caseId !== current.caseId));
      setNotice('Approved. A five-minute reset link was submitted to the account owner’s registered email. Ask the owner to check their inbox now.');
    }, 'approve');
  }
  if (!enabled || !userId || authority !== userId) return null;
  return <section className="panel"><h2>Account Recovery Administration</h2>
    <p>System Administrators and Cybersecurity personnel may assist account recovery. Two different authorized people, neither of whom is the account owner, must independently verify the owner's identity. Email access alone is not sufficient.</p>
    <ol>
      <li><strong>First Recovery Officer:</strong> Independently verify the account owner using an approved identity-verification procedure. Create a case using the owner's registered email and a non-secret verification ticket reference.</li>
      <li><strong>Second Recovery Officer:</strong> Sign in with your own account, then open the Review Link shared by the first officer through an approved internal channel. Independently verify the account owner, review the case and approve it within 15 minutes. The first officer cannot approve the case.</li>
      <li><strong>Account Owner:</strong> Open the reset link sent to the registered email within five minutes, set a new password and sign in again. The officers never receive the reset token or password.</li>
    </ol>
    <p>Keep the verification record in the approved security record system. EPMS stores the reference and attestations, not identity documents, passwords or verification answers.</p>
    <p><strong>Important:</strong> Security notification emails contain security event references for audit review. Those are not recovery case references and cannot be used to approve a recovery. Use the Review Link generated here after case creation.</p>
    {notice && <Status success>{notice}</Status>}{error && <Status error>{error}</Status>}
    <h3>Pending Independent Approval</h3>
    <p>Load cases awaiting your independent review. Your own cases and cases for your own account are excluded.</p>
    <Button intent="secondary" type="button" disabled={busy} onClick={() => void refreshPending()}>Refresh Pending Cases</Button>
    {pending.map(item => <div key={item.caseId}>
      <p>{item.targetEmail} — Approval deadline: {new Date(item.expiresAt).toLocaleString()}</p>
      <Button intent="primary" type="button" disabled={busy} onClick={() => reviewPending(item)}>Review Pending Case</Button>
    </div>)}
    <h3>Step 1 — Initiate Verified Recovery</h3>
    <form className="auth-form" onSubmit={start}>
      <div className="field"><label htmlFor="assisted-email">Account Email Address</label><input id="assisted-email" name="email" type="email" required maxLength={320} disabled={busy} aria-describedby="assisted-email-help" /><p id="assisted-email-help">Enter the account owner’s registered email address, not your own.</p></div>
      <div className="field"><label htmlFor="assisted-reference">Verification Reference</label><input id="assisted-reference" name="reference" placeholder="SEC-2026-001" aria-describedby="assisted-reference-help" pattern={String.raw`[A-Za-z0-9][A-Za-z0-9._\/\-]{0,79}`} required maxLength={80} disabled={busy} /><p id="assisted-reference-help">Enter your non-secret verification ticket reference, up to 80 characters. Use letters, numbers, periods, underscores, slashes or hyphens; no spaces.</p></div>
      <label><input type="checkbox" name="emergency" aria-describedby="emergency-help" disabled={busy} /> Emergency System Administrator Recovery</label>
      <p id="emergency-help">Select only for a System Administrator account that needs emergency recovery. Leave unchecked for regular assisted recovery, including other privileged accounts. Emergency recovery still requires two independent officers.</p>
      <label><input type="checkbox" name="verified" required disabled={busy} /> I independently verified the account owner's identity.</label>
      <Button intent="primary" pending={busy} type="submit" disabled={busy}>Create Recovery Case</Button>
    </form>
    {createdCaseId && <section className="panel" aria-label="Recovery Case Created">
      <h3>Recovery Case Created — Awaiting Independent Approval</h3>
      <div className="field"><label htmlFor="created-recovery-case">Generated Recovery Case Reference</label><input id="created-recovery-case" value={createdCaseId} readOnly onFocus={event => event.currentTarget.select()} aria-describedby="created-case-help" /><p id="created-case-help">This is the recovery case identifier, not the security event reference in the notification email.</p></div>
      <div className="field"><label htmlFor="created-review-link">Review Link</label><input id="created-review-link" value={reviewLink(createdCaseId)} readOnly onFocus={event => event.currentTarget.select()} /></div>
      <Button intent="secondary" onClick={() => void copyReviewLink()} disabled={busy}>Copy Review Link</Button>
      {handoffNotice && <Status success={handoffNotice.startsWith('Review link copied')} error={!handoffNotice.startsWith('Review link copied')}>{handoffNotice}</Status>}
      <p>Send the link through an approved internal channel. The second officer signs in with their own account, opens the link, independently verifies the account owner, then selects Review Recovery Case. The link contains only the case reference, not a password or reset token.</p>
    </section>}
    <h3>Step 2 — Review and Independently Approve</h3>
    {initialCaseId && <p>Recovery case reference received from the review link. Verify the account owner's identity independently before approving.</p>}
    <form className="auth-form" onSubmit={inspect}>
      <div className="field"><label htmlFor="assisted-case">Recovery Case Reference</label><input id="assisted-case" aria-describedby="assisted-case-help" value={caseId} onChange={event => { setCaseId(event.target.value); setCurrent(null); }} required disabled={busy} /><p id="assisted-case-help">Use the review link from the first officer to fill this field, or paste the generated recovery case reference from Step 1. Do not paste the security event reference from an email or the verification ticket.</p></div>
      <Button intent="primary" pending={busy} type="submit" disabled={busy}>Review Recovery Case</Button>
    </form>
    {current && <><dl><dt>Recovery Case Reference</dt><dd>{current.caseId}</dd><dt>Account</dt><dd>{current.targetEmail}</dd><dt>Recovery Type</dt><dd>{current.mode === 'EMERGENCY' ? 'Emergency' : 'Administrator-Assisted'}</dd><dt>Approval Deadline</dt><dd>{new Date(current.expiresAt).toLocaleString()}</dd><dt>Status</dt><dd>{current.approved ? 'Approved' : 'Pending Independent Approval'}</dd></dl>
      {current.approved && <p>This case has already been approved. Do not approve it again. If the reset email did not arrive, follow the controlled recovery procedure for a new case.</p>}
      {!current.approved && !current.canApprove && <p>Approval is unavailable for this account or case. The initiator cannot approve; a different currently authorized officer must review an unexpired case.</p>}
      {current.canApprove && !current.approved && <form className="auth-form" onSubmit={approve}>
        <div className="field"><label htmlFor="approval-reference">Independent Verification Reference</label><input id="approval-reference" name="reference" placeholder="SEC-2026-001-REVIEW" aria-describedby="approval-reference-help" pattern={String.raw`[A-Za-z0-9][A-Za-z0-9._\/\-]{0,79}`} required maxLength={80} disabled={busy} /><p id="approval-reference-help">Record the reference for your own independent verification, not the first officer’s attestation or the EPMS case reference.</p></div>
        <label><input type="checkbox" name="verified" required disabled={busy} /> I independently verified the account owner's identity and authorize this recovery.</label>
        <Button intent="success" pending={busy} type="submit" disabled={busy}>Approve Recovery</Button>
      </form>}</>}
  </section>;
}
