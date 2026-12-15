import { useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { ApiError } from '../api/client';
import { teamApi } from '../api/teams';
import type { TeamProfileChange, TeamSummary, TeamWorkspace } from '../api/teams';
import { Button, Field, Status } from '../components/ui';

export function teamFailure(error: unknown): string {
  if (error instanceof ApiError) {
    if (error.status === 403) return 'Access denied. Reload to check current permissions.';
    if (error.status === 404) return 'Team unavailable or outside your authorized scope.';
    if (error.status === 409) return 'The information conflicts with current data. Reload before trying again.';
    if (error.status === 400) return 'Invalid information. Check the fields and try again.';
  }
  return 'Unable to complete the request. Reload to verify the current information before retrying.';
}

type Conflict = { id: string; name: string };
type Review = { snapshot: string; conflicts: Conflict[] };
function parseReview(snapshot: string): Review {
  const parsed: unknown = JSON.parse(snapshot);
  if (!parsed || typeof parsed !== 'object' || !('conflicts' in parsed) || !Array.isArray(parsed.conflicts)) {
    throw new Error('Invalid Team name review');
  }
  const conflicts: Conflict[] = parsed.conflicts.map((value: unknown) => {
    if (!value || typeof value !== 'object' || !('id' in value) || !('name' in value)
        || typeof value.id !== 'string' || typeof value.name !== 'string') {
      throw new Error('Invalid Team name conflict');
    }
    return { id: value.id, name: value.name };
  });
  return { snapshot, conflicts };
}

export function TeamProfileForm({ profile, onSaved, onCancel }: {
  profile?: TeamSummary; onSaved: (teamId: string) => void; onCancel: () => void;
}) {
  const [name, setName] = useState(profile?.name ?? '');
  const [description, setDescription] = useState(profile?.description ?? '');
  const [reason, setReason] = useState('');
  const [review, setReview] = useState<Review | null>(null);
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [blocked, setBlocked] = useState(false);
  const [error, setError] = useState('');
  const inFlight = useRef(false);
  const create = !profile;
  function changeName(value: string) {
    setName(value); setReview(null); setConfirmed(false); setError('');
  }
  async function save(event: FormEvent) {
    event.preventDefault();
    if (inFlight.current || blocked) return;
    if (!name.trim() || !reason.trim()) { setError('Team Name and Reason are required.'); return; }
    if (review?.conflicts.length && !confirmed) { setError('Review and explicitly confirm the similar names.'); return; }
    inFlight.current = true; setBusy(true); setError('');
    let reviewing = false;
    try {
      let verified = review;
      if ((!profile || name.trim() !== profile.name) && !verified) {
        reviewing = true;
        const response = await teamApi.reviewName(profile?.teamId ?? null, name.trim());
        verified = parseReview(response.reviewedConflicts);
        if (verified.conflicts.length) { setReview(verified); setConfirmed(false); return; }
      }
      reviewing = false;
      const override = Boolean(verified?.conflicts.length);
      const change: TeamProfileChange = {
        name: name.trim(), description: description.trim() ? description : null, reason: reason.trim(),
        override, reviewedConflicts: override ? verified!.snapshot : null,
      };
      if (profile) {
        await teamApi.update(profile.teamId, profile.version, change);
        onSaved(profile.teamId);
      } else {
        const response = await teamApi.create(change);
        onSaved(response.teamId);
      }
    } catch (cause) {
      if (reviewing && cause instanceof ApiError && cause.status === 409) {
        setError('The proposed name conflicts with an existing Team. Exact duplicates cannot be overridden. Choose another name.');
        setReview(null); setConfirmed(false);
      } else {
        setError(teamFailure(cause));
        setBlocked(!(cause instanceof ApiError && cause.status === 400));
      }
    } finally { inFlight.current = false; setBusy(false); }
  }
  return <form className="auth-form" onSubmit={save}>
    <fieldset className="organization-fields" disabled={busy || blocked}>
      <legend>{create ? 'Create Team Profile' : 'Edit Team Profile'}</legend>
      <Field id="team-name" label="Team Name" required maxLength={200} value={name} onChange={e => changeName(e.target.value)} />
      <div className="field"><label htmlFor="team-description">Description</label><textarea id="team-description" rows={4} value={description} onChange={e => setDescription(e.target.value)} /></div>
      <Field id="team-profile-reason" label="Reason" required maxLength={500} value={reason} onChange={e => setReason(e.target.value)} />
      {review && review.conflicts.length > 0 && <div className="team-review">
        <h3>Similar Team Names</h3>
        <p>Review these existing Teams. Proceed only when the proposed Team is distinct and your reason justifies the similarity.</p>
        <ul>{review.conflicts.map(conflict => <li key={conflict.id}>{conflict.name}</li>)}</ul>
        <label className="team-confirmation"><input type="checkbox" checked={confirmed} onChange={e => setConfirmed(e.target.checked)} /> I have reviewed these Teams and confirm this name is intentional.</label>
      </div>}
      <div className="organization-actions">
        <Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit" disabled={Boolean(review?.conflicts.length && !confirmed)}>{review?.conflicts.length ? 'Confirm and Save Team' : create ? 'Create Team' : 'Save Team Profile'}</Button>
        <Button intent="secondary" onClick={onCancel}>Cancel</Button>
      </div>
    </fieldset>
    {busy && <Status>Checking and saving Team profile…</Status>}
    {error && <Status error>{error}</Status>}
  </form>;
}

export function TeamClassificationForm({ team, onSaved }: { team: TeamWorkspace; onSaved: () => void }) {
  const options = team.classificationOptions ?? [];
  const [selected, setSelected] = useState(team.classificationCode ?? '');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [blocked, setBlocked] = useState(false);
  const [error, setError] = useState('');
  const inFlight = useRef(false);
  async function save(event: FormEvent) {
    event.preventDefault();
    if (inFlight.current || blocked) return;
    const option = options.find(item => item.functionCode === selected);
    if (!option || !reason.trim()) { setError('Select a classification and provide a reason.'); return; }
    inFlight.current = true; setBusy(true); setError('');
    try {
      await teamApi.classify(team.teamId, option.sectionId, option.functionCode, team.classificationVersion, reason.trim());
      onSaved();
    } catch (cause) { setError(teamFailure(cause)); setBlocked(!(cause instanceof ApiError && cause.status === 400)); }
    finally { inFlight.current = false; setBusy(false); }
  }
  if (!team.canManageClassification || !options.length) return null;
  return <form className="auth-form" onSubmit={save}><fieldset className="organization-fields" disabled={busy || blocked}>
    <legend>Edit Classification</legend>
    <p>Classification assigns the Team to its operational function. Active Project participation can prevent reclassification.</p>
    <div className="field"><label htmlFor="team-classification">Classification</label><select id="team-classification" value={selected} required onChange={e => setSelected(e.target.value)}>
      <option value="">Select classification</option>{options.map(option => <option key={option.functionCode} value={option.functionCode}>{option.functionName} — {option.sectionName}</option>)}
    </select></div>
    <Field id="classification-reason" label="Classification Reason" value={reason} required maxLength={500} onChange={e => setReason(e.target.value)} />
    <Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit" disabled={selected === team.classificationCode}>Save Classification</Button>
  </fieldset>{busy && <Status>Saving classification…</Status>}{error && <Status error>{error}</Status>}</form>;
}
