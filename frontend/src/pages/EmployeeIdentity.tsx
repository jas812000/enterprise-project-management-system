import { useEffect, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { ApiError, request } from '../api/client';
import { Button, Field, Status } from '../components/ui';
import { acknowledgeViewedCorrections, correctionsChanged, rememberViewedCorrections } from '../api/correctionNotifications';

export function PersonnelStatus({ positive, children }: { positive: boolean; children: ReactNode }) {
  return <span className="personnel-status" data-positive={positive}>{children}</span>;
}

type Identity = { version: number; middleName: string | null; dateOfBirth: string | null; photo: string | null };
const MAX_PHOTO_BYTES = 25 * 1048576;
const MAX_PIXELS = 50_000_000;
const MAX_SIDE = 12_000;
// Use the browser's image decoder for phone formats before uploading a bounded JPEG.
// Some browsers support HEIC through HTMLImageElement but not createImageBitmap.
async function openPhoto(file: File): Promise<{ source: CanvasImageSource; width: number; height: number; close: () => void }> {
  if (typeof createImageBitmap === 'function') {
    try {
      const bitmap = await createImageBitmap(file);
      return { source: bitmap, width: bitmap.width, height: bitmap.height, close: () => bitmap.close() };
    } catch { /* Try the browser's alternate native image decoding path. */ }
  }
  const url = URL.createObjectURL(file);
  try {
    const image = new Image();
    image.src = url;
    await image.decode();
    return { source: image, width: image.naturalWidth, height: image.naturalHeight, close: () => URL.revokeObjectURL(url) };
  } catch {
    URL.revokeObjectURL(url);
    throw new Error('This browser cannot decode this photograph. For HEIC/HEIF, use a browser with native support or export a JPEG from Photos or Preview.');
  }
}
export async function preparePhoto(file: File): Promise<File> {
  const convert = /\.(heic|heif|webp|avif)$/i.test(file.name) || /image\/(heic|heif|webp|avif)/i.test(file.type);
  if (!convert) return file;
  const decoded = await openPhoto(file);
  try {
    const { width, height } = decoded;
    if (!width || !height || width > MAX_SIDE || height > MAX_SIDE || width * height > MAX_PIXELS) {
      throw new Error('Photo dimensions exceed 12,000 pixels per side or 50 megapixels.');
    }
    const ratio = Math.min(1, 2048 / Math.max(width, height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(width * ratio));
    canvas.height = Math.max(1, Math.round(height * ratio));
    const context = canvas.getContext('2d');
    if (!context) throw new Error('Image conversion is unavailable in this browser.');
    context.fillStyle = '#fff'; context.fillRect(0, 0, canvas.width, canvas.height);
    context.drawImage(decoded.source, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise<Blob>((resolve, reject) => canvas.toBlob(value => {
      if (value) resolve(value); else reject(new Error('Image conversion failed.'));
    }, 'image/jpeg', 0.9));
    if (!blob.size || blob.size > MAX_PHOTO_BYTES) throw new Error('Converted photograph exceeds the upload limit.');
    return new File([blob], 'profile.jpg', { type: 'image/jpeg' });
  } finally { decoded.close(); }
}
const PAGE_SIZE = 5;
function failure(cause: unknown) {
  if (cause instanceof ApiError) {
    if (cause.status === 403) return 'Access denied.';
    if (cause.status === 409) {
      const code = (cause.problem as { code?: string } | undefined)?.code;
      if (code === 'VERIFICATION_REQUIRED') return 'Work email requires verified identity changes. The request remains pending.';
      return 'This record changed or was already reviewed. Reload before retrying.';
    }
    if (cause.status === 503) return 'The service is temporarily unavailable. No changes were saved.';
    if (cause.status === 400) {
      const code = (cause.problem as { code?: string } | undefined)?.code;
      if (code === 'PHOTO_REJECTED') return 'The photograph did not pass security screening. Choose another image.';
      return 'The entered information or image is invalid. Check the field requirements.';
    }
  }
  return 'Request could not be completed. No confirmation was received.';
}
function photoFailure(cause: unknown) {
  if (cause instanceof ApiError) {
    if (cause.status === 413) return 'The server rejected the photograph because the upload exceeds its configured limit. The previous photograph is unchanged.';
    if (cause.status === 415) return 'This photograph format is not supported by the upload endpoint.';
    if (cause.status === 0) return 'The connection was interrupted during the photograph upload. Reload your profile to verify whether it was saved.';
    if (cause.status === 401) return 'Your session has expired. Sign in again before uploading a photograph.';
    if (cause.status >= 500 && cause.status !== 503) return `The photograph upload failed on the server (HTTP ${cause.status}). Reload before retrying.`;
    if (![400, 403, 409, 503].includes(cause.status)) return `Photograph upload was not confirmed (HTTP ${cause.status}). Reload before retrying.`;
  }
  return failure(cause);
}
export function EmployeeIdentity({ id, management, display = 'both', initials = '', summary }: {
  id: string; management: boolean; display?: 'identity' | 'photo' | 'both'; initials?: string; summary?: ReactNode;
}) {
  const url = `/api/employees/${encodeURIComponent(id)}`;
  const [identity, setIdentity] = useState<Identity | null>(null);
  const [revision, setRevision] = useState(0);
  const [mode, setMode] = useState<'view' | 'identity' | 'photo'>('view');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ message: string; error: boolean } | null>(null);
  useEffect(() => {
    const controller = new AbortController();
    void request<Identity>(`${url}/identity`, { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) setIdentity(value);
    }).catch(cause => { if (!controller.signal.aborted) setNotice({ message: failure(cause), error: true }); });
    return () => controller.abort();
  }, [url, revision]);
  function refresh(message: string) {
    setIdentity(null); setMode('view'); setNotice({ message, error: false }); setRevision(value => value + 1);
  }
  async function saveIdentity(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (!identity || busy) return;
    const form = new FormData(event.currentTarget);
    setBusy(true); setNotice(null);
    try {
      await request<void>(`${url}/identity`, { method: 'POST', body: {
        version: identity.version, middleName: String(form.get('middleName') ?? '').trim() || null,
        dateOfBirth: String(form.get('dateOfBirth') ?? '') || null, reason: String(form.get('reason') ?? '').trim(),
      } });
      refresh('Identity information saved successfully.');
    } catch (cause) { setNotice({ message: failure(cause), error: true }); }
    finally { setBusy(false); }
  }
  async function savePhoto(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (!identity || busy) return;
    const input = event.currentTarget.elements.namedItem('photo');
    const file = input instanceof HTMLInputElement ? input.files?.[0] : undefined;
    if (!(file instanceof File) || file.size === 0 || file.size > MAX_PHOTO_BYTES) {
      setNotice({ message: 'Select a supported photograph no larger than 25 MB.', error: true }); return;
    }
    setBusy(true); setNotice(null);
    let selected: File;
    try { selected = await preparePhoto(file); }
    catch (cause) {
      setNotice({ message: cause instanceof Error ? cause.message : 'The photograph could not be decoded.', error: true });
      setBusy(false); return;
    }
    const form = new FormData();
    form.set('photo', selected, selected.name);
    form.set('version', String(identity.version));
    form.set('remove', 'false');
    try { await request<void>(`${url}/photo`, { method: 'POST', body: form }); refresh('Profile photograph saved successfully.'); }
    catch (cause) { setNotice({ message: photoFailure(cause), error: true }); }
    finally { setBusy(false); }
  }
  async function removePhoto() {
    if (!identity || busy) return;
    const body = new FormData(); body.set('version', String(identity.version)); body.set('remove', 'true');
    setBusy(true); setNotice(null);
    try { await request<void>(`${url}/photo`, { method: 'POST', body }); refresh('Profile photograph removed.'); }
    catch (cause) { setNotice({ message: photoFailure(cause), error: true }); }
    finally { setBusy(false); }
  }
  const showIdentity = display !== 'photo';
  const showPhoto = display !== 'identity';
  const photograph = identity?.photo
    ? <img className="employee-profile-photo" src={`data:image/jpeg;base64,${identity.photo}`} alt="Employee profile photograph" />
    : <span className="employee-profile-initials" aria-label="No profile photograph assigned">{initials || '—'}</span>;
  return <div className="personnel-section">{display === 'both' && <h4>Identity and Profile Photograph</h4>}
    {display === 'identity' && <h4>Identity Information</h4>}
    {display === 'photo' && <div className="employee-profile-summary">{photograph}<div>{summary}</div></div>}
    {notice && <Status error={notice.error} success={!notice.error}>{notice.message}</Status>}
    {!identity ? <><p>Identity information is loading or unavailable.</p><Button intent="secondary" onClick={() => setRevision(value => value + 1)}>Reload Identity</Button></> : <>
      {showIdentity && <><dl className="employee-definition"><dt>Middle Name</dt><dd>{identity.middleName || 'Not assigned'}</dd><dt>Date of Birth</dt><dd>{identity.dateOfBirth || 'Not assigned'}</dd></dl>
      <p>Legal identity information is management-controlled. Employees may request a correction.</p></>}
      {display === 'both' && photograph}
      {mode === 'view' && <div className="employee-form-actions">{showIdentity && management && <Button intent="primary" onClick={() => { setNotice(null); setMode('identity'); }}>Edit Identity Information</Button>}
        {showPhoto && <Button intent="primary" onClick={() => { setNotice(null); setMode('photo'); }}>{identity.photo ? 'Change Photograph' : 'Add Photograph'}</Button>}</div>}
      {mode === 'identity' && showIdentity && management && <form className="employee-spaced-form personnel-section" onSubmit={event => void saveIdentity(event)}><fieldset disabled={busy}>
        <Field id={`middle-${id}`} name="middleName" label="Middle Name" maxLength={100} defaultValue={identity.middleName ?? ''} />
        <Field id={`birth-${id}`} name="dateOfBirth" label="Date of Birth" type="date" defaultValue={identity.dateOfBirth ?? ''} />
        <Field id={`identity-reason-${id}`} name="reason" label="Identity Change Reason" required maxLength={500} />
        <div className="employee-form-actions"><Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit">Save Identity Information</Button><Button intent="secondary" onClick={() => setMode('view')}>Cancel</Button></div>
      </fieldset></form>}
      {mode === 'photo' && showPhoto && <form className="employee-spaced-form personnel-section" onSubmit={event => void savePhoto(event)}><fieldset disabled={busy}>
        <p>JPEG, PNG, GIF (first frame), BMP and TIFF, up to 25 MB, 12,000 pixels per side and 50 megapixels. WebP, HEIC/HEIF and AVIF are converted locally where your browser supports decoding. Uploaded images are scanned and re-encoded before storage.</p>
        <Field id={`photo-${id}`} name="photo" label="Profile Photograph" type="file" accept="image/jpeg,image/png,image/gif,image/bmp,image/tiff,image/webp,image/heic,image/heif,image/avif,.heic,.heif,.tif,.tiff,.bmp,.webp,.avif" required />
        <div className="employee-form-actions"><Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit">Save Photograph</Button>{identity.photo && <Button intent="danger" pending={busy} onClick={() => void removePhoto()}>Remove Photograph</Button>}<Button intent="secondary" onClick={() => setMode('view')}>Cancel</Button></div>
      </fieldset></form>}
    </>}
  </div>;
}

const correctionFields = [
  ['firstName', 'First Name'], ['middleName', 'Middle Name'], ['lastName', 'Last Name'], ['dateOfBirth', 'Date of Birth'],
  ['employeeNumber', 'Employee Number'], ['email', 'Work Email'], ['jobTitle', 'Job Title'], ['department', 'Department'],
  ['supervisor', 'Organizational Supervisor'], ['workPhone', 'Work Phone'],
  ['employmentStartDate', 'Employment Start Date'], ['employmentType', 'Employment Type'],
] as const;
type Correction = { requestId: string; field: string; requestedValue: string; reason: string; createdAt: string;
  status: 'PENDING' | 'APPROVED' | 'RESOLVED' | 'DECLINED'; reviewReason: string | null; reviewedAt: string | null;
  currentValue?: string | null; originalValue?: string | null; hasSnapshot?: boolean };
type CorrectionPage = { total: number; requests: Correction[] };
export function EmployeeCorrections({ id, management = false, changed }: { id: string; management?: boolean; changed?: () => void }) {
  const [open, setOpen] = useState(false);
  function toggle() {
    if (open && !management) void acknowledgeViewedCorrections(id);
    setOpen(!open);
  }
  return <section className="panel personnel-section"><h3>{management ? 'Employee Information Corrections' : 'My Correction Requests'}</h3>
    <Button intent="secondary" aria-expanded={open} aria-controls={`corrections-${id}`} onClick={toggle}>{open ? 'Close Correction Requests' : 'View Correction Requests'}</Button>
    {open && <div id={`corrections-${id}`} className="personnel-section"><CorrectionList id={id} management={management} changed={changed} /></div>}
  </section>;
}
export function CorrectionList({ id, management, requestId, changed }: {
  id: string; management: boolean; requestId?: string; changed?: () => void;
}) {
  const url = `/api/employees/${encodeURIComponent(id)}/corrections`;
  const [data, setData] = useState<CorrectionPage | null>(null);
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [notice, setNotice] = useState<{ message: string; error: boolean } | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    const path = requestId ? `${url}/${encodeURIComponent(requestId)}` : `${url}?offset=${offset}`;
    void request<CorrectionPage>(path, { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) {
        if (!requestId && offset > 0 && offset >= value.total) setOffset(Math.max(0, Math.floor((value.total - 1) / PAGE_SIZE) * PAGE_SIZE));
        else setData(value);
      }
    }).catch(cause => { if (!controller.signal.aborted) setNotice({ message: failure(cause), error: true }); });
    return () => controller.abort();
  }, [url, offset, revision, requestId]);
  useEffect(() => {
    if (!management && data) rememberViewedCorrections(id, data.requests.filter(item => item.status !== 'PENDING').map(item => item.requestId));
  }, [data, id, management]);
  async function submit(event: FormEvent<HTMLFormElement>, reviewId?: string) {
    event.preventDefault(); if (busy) return;
    const form = new FormData(event.currentTarget);
    const value = (key: string) => String(form.get(key) ?? '').trim();
    const submitter = (event.nativeEvent as SubmitEvent).submitter;
    const decision = submitter instanceof HTMLButtonElement ? submitter.value : '';
    if (reviewId && !['APPROVED', 'DECLINED'].includes(decision)) return;
    const body = reviewId ? { decision, reason: value('reason') } : { field: value('field'), requestedValue: value('requestedValue'), reason: value('reason') };
    setBusy(true); setNotice(null);
    try {
      await request<void>(reviewId ? `${url}/${encodeURIComponent(reviewId)}` : url, { method: 'POST', body });
      setEditing(null); setData(null); setOffset(0); setRevision(value => value + 1);
      setNotice({ message: reviewId ? decision === 'APPROVED' ? 'Correction approved and applied.' : 'Correction declined.' : 'Correction request submitted successfully.', error: false });
      correctionsChanged(); changed?.();
    } catch (cause) { setNotice({ message: failure(cause), error: true }); }
    finally { setBusy(false); }
  }
  function page(next: number) { setEditing(null); setData(null); setOffset(next); }
  return <>{notice && <Status error={notice.error} success={!notice.error}>{notice.message}</Status>}
    <p>{management ? 'Approve and apply the requested correction together, or decline with a reason. Changes are audited.' : 'Request a correction to management-controlled information. Submitting a request does not change your official record.'}</p>
    {!management && !requestId && editing !== 'new' && <Button intent="primary" onClick={() => setEditing('new')}>Request Information Correction</Button>}
    {!management && editing === 'new' && <form className="employee-spaced-form personnel-section" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
      <div className="field"><label htmlFor={`correction-field-${id}`}>Information to Correct</label><select id={`correction-field-${id}`} name="field">{correctionFields.map(([field, label]) => <option key={field} value={field}>{label}</option>)}</select></div>
      <Field id={`correction-value-${id}`} name="requestedValue" label="Requested Correction" required maxLength={500} />
      <Field id={`correction-reason-${id}`} name="reason" label="Correction Reason" required maxLength={500} />
      <div className="employee-form-actions"><Button intent="primary" pending={busy} type="submit">Submit Correction Request</Button><Button intent="secondary" onClick={() => setEditing(null)}>Cancel</Button></div>
    </fieldset></form>}
    {!data ? <p>Correction requests are loading or unavailable.</p> : <>
      {data.requests.length === 0 && <p>No correction requests.</p>}
      {data.requests.map(item => <section className="panel" key={item.requestId}><h4>{correctionFields.find(([field]) => field === item.field)?.[1] ?? 'Employee information'}</h4>
        <dl className="employee-definition"><dt>Status</dt><dd>{item.status === 'APPROVED' || item.status === 'DECLINED'
          ? <PersonnelStatus positive={item.status === 'APPROVED'}>{item.status === 'APPROVED' ? 'Approved' : 'Declined'}</PersonnelStatus>
          : <span className={item.status === 'PENDING' ? 'correction-pending-status' : undefined}>{item.status === 'PENDING' ? 'Pending' : 'Previously resolved (legacy review)'}</span>}</dd>
        <dt>Current Value</dt><dd>{item.currentValue || 'Not assigned'}</dd><dt>Value at Submission</dt><dd>{item.hasSnapshot ? item.originalValue || 'Not assigned' : 'Not recorded'}</dd>
        <dt>Requested Correction</dt><dd>{item.requestedValue}</dd><dt>Reason</dt><dd>{item.reason}</dd><dt>Submitted</dt><dd>{new Date(item.createdAt).toLocaleString()}</dd>{item.reviewReason && <><dt>Review Reason</dt><dd>{item.reviewReason}</dd></>}</dl>
        {management && item.status === 'PENDING' && editing !== item.requestId && <Button intent="primary" onClick={() => setEditing(item.requestId)}>Review Correction</Button>}
        {management && item.status === 'PENDING' && editing === item.requestId && <form className="employee-spaced-form personnel-section" onSubmit={event => void submit(event, item.requestId)}><fieldset disabled={busy}>
          {item.field === 'email' && <p>Work email changes require the verified identity-change workflow. Approval is unavailable until that workflow is completed.</p>}
          {['department', 'jobTitle'].includes(item.field) && <p>Department and job position changes require the separate authorized assignment workflow in Edit Employee Information. This request cannot directly change an assignment.</p>}
          {!item.hasSnapshot && <p>This older request lacks a recorded original value. Decline it and request a new submission before approval.</p>}
          <Field id={`review-${item.requestId}`} name="reason" label="Review Reason" required maxLength={500} />
          <div className="employee-form-actions"><Button intent="success" pending={busy} type="submit" value="APPROVED" disabled={!item.hasSnapshot || ['email', 'department', 'jobTitle'].includes(item.field)}>Approve and Apply Correction</Button>
            <Button intent="danger" pending={busy} type="submit" value="DECLINED">Decline</Button><Button intent="secondary" onClick={() => setEditing(null)}>Cancel</Button></div>
        </fieldset></form>}
      </section>)}
      {!requestId && data.total > 0 && <div className="team-pagination" role="group" aria-label="Correction request pagination"><Button intent="secondary" disabled={offset === 0} onClick={() => page(Math.max(0, offset - PAGE_SIZE))}>Previous</Button><span>{data.total === 0 ? '0 requests' : `${offset + 1}–${Math.min(offset + data.requests.length, data.total)} of ${data.total}`}</span><Button intent="secondary" disabled={offset + PAGE_SIZE >= data.total} onClick={() => page(offset + PAGE_SIZE)}>Next</Button></div>}
    </>}
  </>;
}
