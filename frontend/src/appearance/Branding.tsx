import { useEffect, useRef, useState } from 'react';
import { ApiError, request } from '../api/client';
import { prepareLogo, type PreparedLogo } from './LogoImage';
import { Button, Status } from '../components/ui';
import { useFeedback } from '../components/useFeedback';
import { useLocation } from 'react-router';
import light from '../assets/epms-a1-light.svg';
import dark from '../assets/epms-a1-dark.svg';
import symbol from '../assets/epms-symbol-dark.svg';

export function BrandLogo({ compact = false }: { compact?: boolean }) {
  return compact ? <span className="brand-compact"><img src={symbol} alt="" /><strong>EPMS</strong></span> : <span className="brand-logo" role="img" aria-label="EPMS — Enterprise Project Management System"><img className="brand-light" src={light} alt="" /><img className="brand-dark" src={dark} alt="" /></span>;
}
type Branding = { hasLogo: boolean; logoId: string | null; canManageLogo: boolean; status: string; applicationName?: string; applicationNameVersion?: number; organizationName?: string };
export const DEFAULT_APPLICATION_NAME = 'Enterprise Project Management System';
const path = '/api/organization/branding';
type DisplayBranding = { hasLogo: boolean; logoId: string | null; applicationName: string; organizationName: string };
const displayPath = '/api/branding/display';
function useDisplayBranding(owner?: string, refreshKey?: string) {
  const [saved, setSaved] = useState<{ owner: string; value: DisplayBranding } | null>(null);
  useEffect(() => {
    if (!owner) return;
    let controller: AbortController | undefined;
    function load() {
      if (!owner) return;
      controller?.abort();
      const current = new AbortController();
      controller = current;
      void request<DisplayBranding>(displayPath, { signal: current.signal }).then(value => {
        if (!current.signal.aborted) setSaved({ owner, value });
      }).catch(() => { if (!current.signal.aborted) setSaved(null); });
    }
    load();
    window.addEventListener('epms:branding-changed', load);
    window.addEventListener('focus', load);
    return () => { controller?.abort(); window.removeEventListener('epms:branding-changed', load); window.removeEventListener('focus', load); };
  }, [owner, refreshKey]);
  return saved && saved.owner === owner ? saved.value : null;
}
export function useApplicationName(owner?: string) {
  const location = useLocation();
  return useDisplayBranding(owner, location.key)?.applicationName || DEFAULT_APPLICATION_NAME;
}
export function OrganizationIdentity({ owner }: { owner: string }) {
  const data = useDisplayBranding(owner);
  if (!data) return null;
  return <div className="workspace-identity">{data.hasLogo && <img className="organization-logo" src={displayPath + '/logo?version=' + encodeURIComponent(data.logoId ?? '')} alt="Organization Logo" />}<h3>{data.organizationName}</h3></div>;
}
const descriptions: Record<string, string> = { NONE: 'No logo configured.', QUARANTINED: 'Awaiting security scanning.', ERROR: 'Scanning temporarily unavailable. The current logo is unchanged.', INFECTED: 'The uploaded logo was rejected by security scanning.', CLEAN: 'Logo approved and published.', CANCELLED: 'Pending logo cancelled.' };
export function OrganizationBranding({ manage = false }: { manage?: boolean }) {
  const [data, setData] = useState<Branding | null>(null);
  const [applicationName, setApplicationName] = useState('');
  const [editingName, setEditingName] = useState(false);
  const [editingLogo, setEditingLogo] = useState(false);
  const [success, reportSuccess] = useFeedback();
  const previousLogo = useRef<string | null>(null);
  const [revision, setRevision] = useState(0);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [prepared, setPrepared] = useState<PreparedLogo | null>(null);
  const [preparing, setPreparing] = useState(false);
  const selection = useRef(0);
  const [confirm, setConfirm] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const active = useRef<AbortController | null>(null);
  const locked = useRef(false);
  const [blocked, setBlocked] = useState(false);
  const [preview, setPreview] = useState('');
  function clearSelection() {
    selection.current += 1;
    setPrepared(null); setPreview(''); setPreparing(false);
    if (input.current) input.current.value = '';
  }
  async function chooseFile(selected: File | null) {
    const current = ++selection.current;
    setPrepared(null); setPreview(''); setError(''); setPreparing(Boolean(selected));
    if (!selected) return;
    try {
      const value = await prepareLogo(selected);
      if (selection.current !== current) return;
      setPrepared(value);
      setPreview(typeof URL.createObjectURL === 'function' ? URL.createObjectURL(value.file) : '');
    } catch (cause) {
      if (selection.current !== current) return;
      setError(cause instanceof Error ? cause.message : 'Unable to prepare this logo. Choose another image.');
      if (input.current) input.current.value = '';
    } finally { if (selection.current === current) setPreparing(false); }
  }
  useEffect(() => () => { if (preview) URL.revokeObjectURL(preview); }, [preview]);
  useEffect(() => () => { selection.current += 1; }, []);
  useEffect(() => {
    const controller = new AbortController();
    active.current = controller;
    if (manage) void request<Branding>(path, { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) {
        if (value.status === 'CLEAN' && previousLogo.current !== null && value.logoId !== previousLogo.current) {
          reportSuccess('Logo approved and published.');
          window.dispatchEvent(new Event('epms:branding-changed'));
        }
        // Empty string distinguishes a previously loaded no-logo state from the first read.
        previousLogo.current = value.logoId ?? '';
        setData(value); setApplicationName(value.applicationName || DEFAULT_APPLICATION_NAME);
        setError(''); setBlocked(false);
      }
    }).catch(() => { if (!controller.signal.aborted) { setError('Unable to retrieve organization branding.'); setBlocked(true); } });
    return () => controller.abort();
  }, [revision, manage, reportSuccess]);
  async function saveName() {
    const controller = active.current;
    const name = applicationName.trim();
    if (locked.current || blocked || !controller || controller.signal.aborted || !data?.canManageLogo
        || data.applicationNameVersion === undefined || !name || name.length > 100) return;
    locked.current = true; setBusy(true); setError('');
    try {
      const value = await request<Branding>(path, { method: 'PUT', signal: controller.signal,
        body: { version: data.applicationNameVersion, applicationName: name } });
      if (controller.signal.aborted) return;
      setData(value); setApplicationName(value.applicationName || DEFAULT_APPLICATION_NAME); setEditingName(false); reportSuccess('Application name saved.');
      window.dispatchEvent(new Event('epms:branding-changed'));
    } catch { if (!controller.signal.aborted) { setError('Unable to save application name. Reload branding before trying again.'); setBlocked(true); } }
    finally { locked.current = false; if (!controller.signal.aborted) setBusy(false); }
  }
  async function change(remove: boolean) {
    const controller = active.current;
    if (locked.current || blocked || !controller || controller.signal.aborted || !data?.canManageLogo || (!remove && (!prepared || preparing))) return;
    locked.current = true; setBusy(true); setError('');
    try {
      const body = new FormData(); if (!remove && prepared) body.append('file', prepared.file);
      const value = await request<Branding>(path + '/logo', remove ? { method: 'DELETE', signal: controller.signal } : { method: 'POST', body, signal: controller.signal });
      if (controller.signal.aborted) return;
      setData(value); clearSelection(); setConfirm(false); setEditingLogo(false);
      if (remove) { previousLogo.current = ''; reportSuccess('Organization logo removed.'); }
      window.dispatchEvent(new Event('epms:branding-changed'));
    } catch (cause) {
      if (!controller.signal.aborted) {
        if (!remove && cause instanceof ApiError && [400, 413, 415].includes(cause.status)) {
          clearSelection(); setError('The prepared logo was rejected. Choose another image and try again. The published logo is unchanged.');
        } else {
          setError(cause instanceof ApiError && cause.status === 403 ? 'Logo change is not authorized. Refresh branding to check access.'
            : 'Unable to complete logo change. Reload branding before trying again.');
          setBlocked(true);
        }
      }
    }
    finally { locked.current = false; if (!controller.signal.aborted) setBusy(false); }
  }
  if (!manage) return null;
  return <section className="panel"><h2>Organizational Branding</h2><p>The System Administrator and Organization Administrator can personalize the application name and manage the organization logo. The EPMS product logo remains unchanged.</p>
    {success && <Status success>{success}</Status>}
    {data && <div className="organization-fields"><h3>Application Branding</h3>
      {!editingName && <><p><strong>Application Name:</strong> {data.applicationName || DEFAULT_APPLICATION_NAME}</p>
        {data.canManageLogo && data.applicationNameVersion !== undefined && <div className="organization-actions"><Button intent="secondary" disabled={busy || blocked} onClick={() => setEditingName(true)}>Edit Application Name</Button></div>}</>}
      {editingName && data.canManageLogo && data.applicationNameVersion !== undefined && <fieldset className="organization-fields" disabled={busy || blocked}>
        <label htmlFor="application-name">Application Name</label>
        <input id="application-name" value={applicationName} maxLength={100} onChange={event => setApplicationName(event.target.value)} />
        <div className="organization-actions"><Button intent="primary" pending={busy} disabled={!applicationName.trim() || applicationName.trim() === data.applicationName} onClick={() => void saveName()}>Save Application Name</Button>
          <Button intent="secondary" onClick={() => setApplicationName(DEFAULT_APPLICATION_NAME)}>Restore Default Name</Button>
          <Button intent="secondary" onClick={() => { setApplicationName(data.applicationName || DEFAULT_APPLICATION_NAME); setEditingName(false); }}>Cancel Changes</Button></div>
      </fieldset>}
    </div>}
    <h3>Organization Logo</h3>
    {data?.hasLogo && <img className="organization-logo" src={path + '/logo?version=' + encodeURIComponent(data.logoId ?? '')} alt="Published Organization Logo" />}
    {data && data.status !== 'CLEAN' && <Status error={data.status === 'ERROR' || data.status === 'INFECTED'}>{descriptions[data.status] ?? 'Logo status unavailable.'}</Status>}
    {error && <Status error>{error}</Status>}
    {!data && !error && <Status>Loading branding…</Status>}
    {data?.canManageLogo && editingLogo && <fieldset className="organization-fields" disabled={busy || blocked}><legend>Edit Organization Logo</legend>
      <label htmlFor="organization-logo-file">Choose Logo Image</label><input ref={input} id="organization-logo-file" type="file" accept="image/png,image/jpeg,image/webp,.png,.jpg,.jpeg,.webp" onChange={event => void chooseFile(event.target.files?.[0] ?? null)} />
      {preparing && <Status>Preparing logo…</Status>}
      {preview && <figure><img className="organization-logo" src={preview} alt="Selected Logo Preview" /><figcaption>Selected file, not published</figcaption></figure>}
      {prepared && <><p>Prepared PNG: {prepared.width} × {prepared.height} pixels ({Math.ceil(prepared.file.size / 1024)} KiB).{prepared.reduced && ' Resized to fit the logo storage limit.'}{prepared.cropped && ' Transparent outer margins automatically trimmed.'}</p>
        {prepared.lowResolution && <Status warning>This logo may appear less sharp in printed documents. A higher-resolution image is recommended.</Status>}</>}
      <p>Accepted: PNG (.png), JPEG (.jpg, .jpeg) and WebP (.webp). A transparent PNG is recommended for Light and Dark modes. Transparent outer margins, including near-invisible edge artifacts, are trimmed automatically; crop unwanted opaque backgrounds before selecting your image.</p>
      <p>Source limits: 20 MiB, minimum 64 × 64 pixels, maximum 8192 × 8192 pixels and 32 megapixels. For sharp reports, aim for at least 600 pixels on the longest side and 200 on the shortest. Images are prepared as PNG up to 2048 × 2048 pixels and 1 MiB before security scanning.</p>
      <div className="organization-actions"><Button intent="primary" pending={busy} disabled={!prepared || preparing} onClick={() => void change(false)}>{data.hasLogo ? 'Replace Logo' : 'Upload Logo'}</Button>
      {(data.hasLogo || ['QUARANTINED', 'ERROR'].includes(data.status)) && <Button intent="danger" onClick={() => setConfirm(true)}>Remove Logo</Button>}
      <Button intent="secondary" onClick={() => { clearSelection(); setConfirm(false); setError(''); setEditingLogo(false); }}>Cancel Changes</Button></div>
      {confirm && <><p>Remove the current logo and cancel any pending replacement?</p><div className="organization-actions"><Button intent="danger" pending={busy} onClick={() => void change(true)}>Confirm Removal</Button><Button intent="secondary" onClick={() => setConfirm(false)}>Cancel</Button></div></>}
    </fieldset>}
    {data?.canManageLogo && <div className="organization-actions">{!editingLogo && <Button intent="secondary" disabled={busy || blocked} onClick={() => setEditingLogo(true)}>Edit Organization Logo</Button>}<Button intent="secondary" disabled={busy} onClick={() => { setBlocked(true); setEditingName(false); setEditingLogo(false); clearSelection(); setConfirm(false); setRevision(value => value + 1); }}>Refresh Branding Status</Button></div>}
  </section>;
}
