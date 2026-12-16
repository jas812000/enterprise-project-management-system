import { useEffect, useRef, useState } from 'react';
import { request } from '../api/client';
import { Button, Status } from '../components/ui';
import light from '../assets/epms-a1-light.svg';
import dark from '../assets/epms-a1-dark.svg';
import symbol from '../assets/epms-symbol-dark.svg';

export function BrandLogo({ compact = false }: { compact?: boolean }) {
  return compact ? <span className="brand-compact"><img src={symbol} alt="" /><strong>EPMS</strong></span> : <span className="brand-logo" role="img" aria-label="EPMS — Enterprise Project Management System"><img className="brand-light" src={light} alt="" /><img className="brand-dark" src={dark} alt="" /></span>;
}
type Branding = { hasLogo: boolean; logoId: string | null; canManageLogo: boolean; status: string };
const path = '/api/organization/branding';
const descriptions: Record<string, string> = { NONE: 'No logo configured.', QUARANTINED: 'Awaiting security scanning.', ERROR: 'Scanning temporarily unavailable. The current logo is unchanged.', INFECTED: 'The uploaded logo was rejected by security scanning.', CLEAN: 'Logo approved and published.', CANCELLED: 'Pending logo cancelled.' };
export function OrganizationBranding({ manage = false }: { manage?: boolean }) {
  const [organizationName, setOrganizationName] = useState('');
  const [data, setData] = useState<Branding | null>(null);
  const [revision, setRevision] = useState(0);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [file, setFile] = useState<File | null>(null);
  const [confirm, setConfirm] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const active = useRef<AbortController | null>(null);
  const locked = useRef(false);
  const [blocked, setBlocked] = useState(false);
  const [preview, setPreview] = useState('');
  function selectFile(selected: File | null) {
    if (preview) URL.revokeObjectURL(preview);
    setPreview(selected && typeof URL.createObjectURL === 'function' ? URL.createObjectURL(selected) : '');
    setFile(selected);
  }
  useEffect(() => () => { if (preview) URL.revokeObjectURL(preview); }, [preview]);
  useEffect(() => {
    const controller = new AbortController();
    active.current = controller;
    if (!manage) {
      void request<{ name: string }>('/api/organization', { signal: controller.signal }).then(value => { if (!controller.signal.aborted) setOrganizationName(value.name); }).catch(() => { if (!controller.signal.aborted) setOrganizationName(''); });
    }
    void request<Branding>(path, { signal: controller.signal }).then(value => { if (!controller.signal.aborted) { setData(value); setError(''); setBlocked(false); } }).catch(() => { if (!controller.signal.aborted) { setError('Unable to retrieve organization branding.'); setBlocked(true); } });
    return () => controller.abort();
  }, [revision, manage]);
  async function change(remove: boolean) {
    const controller = active.current;
    if (locked.current || blocked || !controller || controller.signal.aborted || !data?.canManageLogo || (!remove && !file)) return;
    locked.current = true; setBusy(true); setError('');
    try {
      const body = new FormData(); if (file) body.append('file', file);
      const value = await request<Branding>(path + '/logo', remove ? { method: 'DELETE', signal: controller.signal } : { method: 'POST', body, signal: controller.signal });
      if (controller.signal.aborted) return;
      setData(value); selectFile(null); setConfirm(false); if (input.current) input.current.value = '';
    } catch { if (!controller.signal.aborted) { setError('Unable to complete logo change. Reload branding before trying again.'); setBlocked(true); } }
    finally { locked.current = false; if (!controller.signal.aborted) setBusy(false); }
  }
  if (!manage) return <div className="workspace-identity">{data?.hasLogo && <img className="organization-logo" src={path + '/logo?version=' + encodeURIComponent(data.logoId ?? '')} alt="Organization Logo" />}{organizationName && <h3>{organizationName}</h3>}</div>;
  return <section className="panel"><h2>Organizational Branding</h2><p>The organization logo identifies the organization within its EPMS workspace. The System Administrator and Organization Administrator can upload, replace or remove it. The EPMS application logo remains unchanged.</p>
    {data?.hasLogo && <img className="organization-logo" src={path + '/logo?version=' + encodeURIComponent(data.logoId ?? '')} alt="Published Organization Logo" />}
    {data && <Status>{descriptions[data.status] ?? 'Logo status unavailable.'}</Status>}{error && <Status error>{error}</Status>}
    {!data && !error && <Status>Loading branding…</Status>}
    {data?.canManageLogo && <fieldset className="organization-fields" disabled={busy || blocked}><legend>Organization Logo</legend>
      <label htmlFor="organization-logo-file">Choose PNG Logo</label><input ref={input} id="organization-logo-file" type="file" accept="image/png,.png" onChange={e => { const selected = e.target.files?.[0] ?? null; if (selected && (selected.type !== 'image/png' || selected.size > 1048576)) { setError('Choose a PNG image no larger than 1 MiB.'); selectFile(null); e.target.value = ''; } else { selectFile(selected); setError(''); } }} />
      {preview && <figure><img className="organization-logo" src={preview} alt="Selected Logo Preview" /><figcaption>Selected file, not published</figcaption></figure>}
      <p>PNG only, up to 1 MiB and 2048 × 2048 pixels. The current approved logo remains visible until a replacement passes scanning.</p>
      <Button intent="primary" pending={busy} disabled={!file} onClick={() => void change(false)}>{data.hasLogo ? 'Replace Logo' : 'Upload Logo'}</Button>
      {(data.hasLogo || ['QUARANTINED', 'ERROR'].includes(data.status)) && <><Button intent="danger" onClick={() => setConfirm(true)}>Remove Logo</Button>{confirm && <><p>Remove the current logo and cancel any pending replacement?</p><div className="organization-actions"><Button intent="danger" pending={busy} onClick={() => void change(true)}>Confirm Removal</Button><Button intent="secondary" onClick={() => setConfirm(false)}>Cancel</Button></div></>}</>}
    </fieldset>}
    <Button intent="secondary" disabled={busy} onClick={() => { setBlocked(true); setRevision(value => value + 1); }}>Refresh Branding Status</Button>
  </section>;
}
