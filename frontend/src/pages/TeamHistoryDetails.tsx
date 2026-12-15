import { useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { teamApi } from '../api/teams';
import type { TeamHistoryDetail, TeamHistoryEvent, TeamWorkspace, HistoryReview } from '../api/teams';
import { Button, Field, Status } from '../components/ui';
import { teamFailure } from './TeamProfileForm';

function label(code: string) {
  return code.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ');
}

function DisclosureReview({ teamId, event, onSaved }: { teamId: string; event: TeamHistoryEvent; onSaved: (audience: HistoryReview['audience'], decision: HistoryReview['decision']) => void }) {
  const [audience, setAudience] = useState<HistoryReview['audience']>('ORG_ADMIN');
  const [decision, setDecision] = useState<HistoryReview['decision']>('RELEASE');
  const [excerpt, setExcerpt] = useState('');
  const [justification, setJustification] = useState('');
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [blocked, setBlocked] = useState(false);
  const inFlight = useRef(false);
  async function save(e: FormEvent) {
    e.preventDefault();
    if (inFlight.current || blocked || !confirmed || !justification.trim() || (decision === 'RELEASE' && !excerpt.trim())) return;
    inFlight.current = true; setBusy(true); setError('');
    try {
      await teamApi.reviewHistory(teamId, event.eventId, { sourceKind: event.sourceKind, audience, decision,
        excerpt: decision === 'RELEASE' ? excerpt.trim() : null, justification: justification.trim() });
      setConfirmed(false); setExcerpt(''); setJustification('');
      onSaved(audience, decision);
    } catch (cause) { setError(teamFailure(cause)); setBlocked(true); }
    finally { inFlight.current = false; setBusy(false); }
  }
  return <form className="auth-form" onSubmit={save}><fieldset className="organization-fields" disabled={busy || blocked}>
    <legend>Review Disclosure</legend>
    <p>Append a disclosure decision for this specific event. Write only information appropriate for the selected audience. Do not copy security investigations, credentials, confidential disciplinary details for Team Leads, or dormant alternate identities for Team Leads. Unreviewed original reasons remain restricted. Withholding appends a new decision; it never deletes evidence.</p>
    <div className="field"><label htmlFor="history-audience">Disclosure Audience</label><select id="history-audience" value={audience} onChange={e => { setAudience(e.target.value as HistoryReview['audience']); setExcerpt(''); setConfirmed(false); }}>
      <option value="ORG_ADMIN">Organization Administrator — confidential organizational information</option>
      <option value="TEAM_LEAD">Team Lead — nonconfidential operational information only</option>
    </select></div>
    <div className="field"><label htmlFor="history-decision">Disclosure Decision</label><select id="history-decision" value={decision} onChange={e => { setDecision(e.target.value as HistoryReview['decision']); setExcerpt(''); setConfirmed(false); }}>
      <option value="RELEASE">Release Reviewed Information</option><option value="WITHHOLD">Withhold Information</option>
    </select></div>
    {decision === 'RELEASE' && <div className="field"><label htmlFor="history-excerpt">Reviewed Organizational or Operational Information</label><textarea id="history-excerpt" required rows={4} maxLength={500} value={excerpt} onChange={e => { setExcerpt(e.target.value); setConfirmed(false); }} /></div>}
    <Field id="history-review-reason" label="Review Justification" required maxLength={500} value={justification} onChange={e => { setJustification(e.target.value); setConfirmed(false); }} />
    <label className="team-confirmation"><input type="checkbox" checked={confirmed} onChange={e => setConfirmed(e.target.checked)} /> I have reviewed the event and confirm that this decision does not disclose information outside the selected audience's authority.</label>
    <Button intent={decision === 'WITHHOLD' ? 'warning' : 'primary'} pending={busy} type="submit" disabled={!confirmed}>Append Disclosure Decision</Button>
  </fieldset>{busy && <Status>Recording reviewed disclosure…</Status>}{error && <Status error>{error} Close and reload the event before attempting another decision.</Status>}</form>;
}

export function TeamHistoryDetails({ team, event, onClose }: { team: TeamWorkspace; event: TeamHistoryEvent; onClose: () => void }) {
  const [reason, setReason] = useState('');
  const [detail, setDetail] = useState<TeamHistoryDetail | null>(null);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  async function read(e: FormEvent) {
    e.preventDefault();
    if (inFlight.current || (team.canReviewHistory && !reason.trim())) return;
    inFlight.current = true; setBusy(true); setDetail(null); setError(''); setNotice('');
    try { setDetail(await teamApi.historyDetail(team.teamId, event, reason.trim() || 'Authorized Team history inspection')); }
    catch (cause) { setError(teamFailure(cause)); }
    finally { inFlight.current = false; setBusy(false); }
  }
  function reviewed(audience: HistoryReview['audience'], decision: HistoryReview['decision']) {
    const recipient = audience === 'ORG_ADMIN' ? 'Organization Administrator' : 'Team Lead';
    setNotice(`Disclosure decision ${decision} appended for ${recipient} on event ${event.eventId}. Original evidence remains unchanged.`);
    setBusy(true); setError(''); setDetail(null);
    void teamApi.historyDetail(team.teamId, event, reason.trim()).then(setDetail)
      .catch(cause => setError(`Decision was appended, but readback failed: ${teamFailure(cause)}. Reload the event before reviewing again.`))
      .finally(() => setBusy(false));
  }
  return <section className="panel" aria-label="Selected Team event">
    <h3>{label(event.eventKind)} — Details</h3><p>{new Date(event.occurredAt).toLocaleString()}</p><p>Event ID: {event.eventId}</p>
    <Button intent="secondary" onClick={onClose}>Close Event Details</Button>
    <p>Your assigned authority determines the information returned. No separate approval is needed for classified organizational Notes. Each detail access is recorded. Unclassified or mixed historical text requires review.</p>
    <form className="auth-form" onSubmit={read}>
      {team.canReviewHistory && <Field id="history-access-reason" label="Audit Purpose for Original Confidential Record" required maxLength={500} value={reason} disabled={busy} onChange={e => setReason(e.target.value)} />}
      <Button intent="primary" pending={busy} type="submit" disabled={busy || (team.canReviewHistory && !reason.trim())}>View Recorded Details</Button>
    </form>
    {notice && <Status success>{notice}</Status>}{error && <Status error>{error}</Status>}{busy && <Status>Checking event access…</Status>}
    {detail && <><dl className="team-definition">
      {detail.actorName && <><dt>Performed By (current name)</dt><dd>{detail.actorName}</dd></>}
      {detail.targetName && <><dt>Affected Person (current name)</dt><dd>{detail.targetName}</dd></>}
      {detail.successorNames?.length ? <><dt>Resulting Leadership</dt><dd>{detail.successorNames.join(', ')}</dd></> : null}
      {detail.fromStatus && <><dt>Previous Status</dt><dd>{label(detail.fromStatus)}</dd></>}
      {detail.toStatus && <><dt>New Status</dt><dd>{label(detail.toStatus)}</dd></>}
      {detail.reason && <><dt>{detail.disclosureStatus ? 'Notes' : 'Original Notes'}</dt><dd>{detail.reason}</dd></>}
      {detail.disclosureStatus && detail.disclosureStatus !== 'RELEASE' && <><dt>Additional Information</dt><dd>{detail.disclosureStatus === 'WITHHOLD' ? 'Restricted by reviewed decision.' : 'Restricted pending authorized review.'}</dd></>}
      {detail.accountLifecycle && <><dt>Related Account Lifecycle Event</dt><dd>{label(detail.accountLifecycle.eventType)} — {detail.accountLifecycle.reason}</dd></>}
    </dl>
    {team.canReviewHistory && detail.disclosures && <><h4>Current Disclosure Decisions</h4>
      {!detail.disclosures.length ? <p>No disclosure decisions have been recorded.</p> : <ul className="team-directory">{detail.disclosures.map(item => <li key={item.audience}><div>
        <strong>{item.audience === 'ORG_ADMIN' ? 'Organization Administrator' : 'Team Lead'} — {label(item.decision)}</strong>
        {item.excerpt && <p>{item.excerpt}</p>}<p>{new Date(item.occurredAt).toLocaleString()}</p>
      </div></li>)}</ul>}
    </>}
    {team.canReviewHistory && !busy && <DisclosureReview teamId={team.teamId} event={event} onSaved={reviewed} />}</>}
  </section>;
}
