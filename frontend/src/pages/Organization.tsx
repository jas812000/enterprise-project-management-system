import { Departments } from './PersonnelPanels';
import { OrganizationBranding } from '../appearance/Branding';
import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { ApiError, request } from '../api/client';
import { Button, Field, PageHeading, Status } from '../components/ui';

type Profile = {
  organizationId: string; name: string; description: string | null; active: boolean;
  createdAt: string; updatedAt: string; version: number;
  canManageDepartments?: boolean; canEditProfile: boolean; canEditName: boolean; canEditDescription: boolean; canManageTerminology: boolean; canReadCalendar: boolean; canEditCalendar: boolean;
};
type Section = { sectionId: string; operationalFunctionCode: string; displayName: string; managerDisplayTitle: string; description: string | null; version: number };
type Calendar = { timezone: string | null; revision: number };
const PROFILE = '/api/organization';
const SECTIONS = '/api/project-governance/sections';
const CALENDAR = '/api/project-calendar-settings';

function failure(error: unknown) {
  if (error instanceof ApiError) {
    if (error.status === 403) return 'Access denied. Reload to check current permissions.';
    if (error.status === 409) return 'The information changed. Reload before trying again.';
    if (error.status === 400) return 'Invalid information. Check the fields and try again.';
  }
  return 'Unable to complete the request. Reload to verify the current information before retrying.';
}
function TextArea({ id, value, onChange }: { id: string; value: string; onChange: (value: string) => void }) {
  return <div className="field"><label htmlFor={id}>Description</label><textarea id={id} value={value} onChange={e => onChange(e.target.value)} rows={4} /></div>;
}
function ProfileForm({ profile, reload, field, saved, clearSaved }: { profile: Profile; reload: (action: string) => void; field: 'name' | 'description'; saved: boolean; clearSaved: () => void }) {
  const isName = field === 'name';
  const initial = isName ? profile.name : profile.description ?? '';
  const [editing, setEditing] = useState(false);
  const [value, setValue] = useState(initial);
  const [reason, setReason] = useState('');
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [blocked, setBlocked] = useState(false);
  const valid = !!reason.trim() && (isName ? !!value.trim() && value.trim() !== initial && confirmed : value !== initial);
  async function save(event: FormEvent) {
    event.preventDefault();
    if (busy || blocked || !valid) return;
    setBusy(true); setNotice('');
    try {
      await request<Profile>(PROFILE, { method: 'PUT', body: { name: isName ? value.trim() : profile.name, description: isName ? profile.description : value || null, version: profile.version, reason: reason.trim(), confirmed: isName ? confirmed : false } });
      reload(field);
    } catch (error) { setNotice(failure(error)); setBlocked(!(error instanceof ApiError && error.status === 400)); }
    finally { setBusy(false); }
  }
  if (!editing) return <div className="organization-fields">
    <h3>{isName ? 'Organization Name' : 'Organization Description'}</h3>
    <p>{initial || 'No description'}</p>
    <div className="organization-actions"><Button intent="secondary" onClick={() => { clearSaved(); setEditing(true); }}>{isName ? 'Edit Organization Name' : 'Edit Organization Description'}</Button></div>
  </div>;
  return <form className="auth-form" onSubmit={save} onChange={clearSaved}>
    <fieldset disabled={busy || blocked} className="organization-fields">
      {isName ? <Field id="organization-name" label="Organization Name" required maxLength={200} value={value} onChange={e => setValue(e.target.value)} /> : <div className="field"><label htmlFor="organization-description">Organization Description</label><textarea id="organization-description" value={value} onChange={e => setValue(e.target.value)} rows={4} /></div>}
      <Field id={`organization-${field}-reason`} label="Change Reason" required maxLength={500} value={reason} onChange={event => setReason(event.target.value)} />
      {isName && <><Status warning>Changing the organization name sends a mandatory critical notification to all active System Administrators, Organization Administrators and Cybersecurity personnel.</Status><label><input type="checkbox" checked={confirmed} required onChange={event => setConfirmed(event.target.checked)} /> Confirm Organization Name Change</label></>}
      <div className="organization-actions"><Button intent="primary" pending={busy} saved={saved} disabled={!valid} pendingLabel="Saving…" type="submit">{isName ? 'Save Organization Name' : 'Save Organization Description'}</Button><Button intent="secondary" onClick={() => { setValue(initial); setNotice(''); setReason(''); setConfirmed(false); setEditing(false); }}>Cancel Changes</Button></div>
    </fieldset>
    {busy && <Status>Saving profile…</Status>}{notice && <Status error>{notice}</Status>}
  </form>;
}
const sectionGuidance: Record<string, { heading: string; purpose: string }> = {
  PROJECT_MANAGEMENT: {
    heading: 'Project Management',
    purpose: 'Coordinates assigned projects and Development Teams, including planning, scheduling, execution and progress monitoring. The Project Manager requests independent assurance and delivery support.',
  },
  PROJECT_ASSURANCE_DELIVERY: {
    heading: 'Project Assurance & Delivery (PAD)',
    purpose: 'Coordinates independent Review, Returned and Delivery Teams. The PAD Manager allocates these teams for review, assessment of returned work and delivery activities, independently of Project Management.',
  },
};
function SectionForm({ section, reload, saved, clearSaved }: { section: Section; reload: (action: string) => void; saved: boolean; clearSaved: () => void }) {
  const [editing, setEditing] = useState(false);
  const [name, setName] = useState(section.displayName);
  const [title, setTitle] = useState(section.managerDisplayTitle);
  const [description, setDescription] = useState(section.description ?? '');
  const [restore, setRestore] = useState(false);
  const [override, setOverride] = useState(false);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [blocked, setBlocked] = useState(false);
  const [notice, setNotice] = useState('');
  async function save(event: FormEvent) {
    event.preventDefault(); if (busy || blocked) return;
    if ((!restore && (!name.trim() || !title.trim())) || (override && !reason.trim())) { setNotice('Complete the required fields.'); return; }
    setBusy(true); setNotice('');
    try {
      await request(`${SECTIONS}/${section.sectionId}/terminology`, { method: 'PUT', body: {
        version: section.version, name: restore ? null : name.trim(), title: restore ? null : title.trim(),
        description: restore ? null : description || null, restore, similarityOverride: override, overrideReason: override ? reason.trim() : null,
      } });
      reload(section.sectionId);
    } catch (error) { setNotice(failure(error)); setBlocked(!(error instanceof ApiError && error.status === 400)); }
    finally { setBusy(false); }
  }
  const id = section.sectionId;
  const guidance = sectionGuidance[section.operationalFunctionCode];
  if (!editing) return <fieldset className="organization-fields">
    <legend>{guidance?.heading ?? section.displayName}</legend>
    <p>{guidance?.purpose ?? 'This section represents a configured operational function.'}</p>
    <div className="terminology-current"><div><strong>Current Name:</strong> {section.displayName}</div><div><strong>Current Manager Title:</strong> {section.managerDisplayTitle}</div></div>
    <p>{section.description || 'No description'}</p>
    <div className="organization-actions"><Button intent="secondary" onClick={() => { clearSaved(); setEditing(true); }}>Edit Terminology</Button></div>
  </fieldset>;
  return <form onSubmit={save} onChange={clearSaved} className="auth-form"><fieldset disabled={busy || blocked} className="organization-fields">
    <legend>{guidance?.heading ?? section.displayName}</legend>
    <p>{guidance?.purpose ?? 'This section represents a configured operational function.'}</p>
    <div className="terminology-current"><div><strong>Current Name:</strong> {section.displayName}</div><div><strong>Current Manager Title:</strong> {section.managerDisplayTitle}</div></div>
    <label><input type="checkbox" checked={restore} onChange={e => setRestore(e.target.checked)} /> Restore Default Terminology</label>
    <p>Restore the original section name and manager title while retaining the saved description.</p>
    {!restore && <><Field id={`${id}-name`} label="Section Name" required maxLength={150} value={name} onChange={e => setName(e.target.value)} />
      <Field id={`${id}-title`} label="Manager Title" required maxLength={150} value={title} onChange={e => setTitle(e.target.value)} />
      <TextArea id={`${id}-description`} value={description} onChange={setDescription} /></>}
    <label><input type="checkbox" checked={override} onChange={e => setOverride(e.target.checked)} /> Explicit Similarity Override</label>
    <p>Use only when a proposed name or title has a similarity conflict. A reason is required and recorded in history. Exact duplicates cannot be overridden.</p>
    {override && <Field id={`${id}-reason`} label="Override Reason" required maxLength={500} value={reason} onChange={e => setReason(e.target.value)} />}
    <div className="organization-actions"><Button intent="primary" pending={busy} saved={saved}
      disabled={(!restore && (!name.trim() || !title.trim())) || (override && !reason.trim())}
      pendingLabel="Saving…" type="submit">Save Terminology</Button>
      <Button intent="secondary" onClick={() => { setName(section.displayName); setTitle(section.managerDisplayTitle); setDescription(section.description ?? ''); setRestore(false); setOverride(false); setReason(''); setNotice(''); setEditing(false); }}>Cancel Changes</Button></div>
  </fieldset>{busy && <Status>Saving terminology…</Status>}{notice && <Status error>{notice}</Status>}</form>;
}
// Use the runtime timezone catalog and preserve a stored legacy identifier.
export function timezoneLabel(zone: string, date: Date) {
  try {
    const offset = new Intl.DateTimeFormat('en-US', { timeZone: zone, timeZoneName: 'longOffset' })
      .formatToParts(date).find(part => part.type === 'timeZoneName')?.value;
    if (offset) return `${zone} (${offset === 'GMT' ? 'UTC+00:00' : offset.replace('GMT', 'UTC')})`;
  } catch {
    // The server may recognize a stored identifier that this browser does not.
  }
  return `${zone} (UTC offset unavailable)`;
}
function timezoneOptions(saved: string | null) {
  return Array.from(new Set(['UTC', ...Intl.supportedValuesOf('timeZone'), ...(saved ? [saved] : [])])).sort();
}
function CalendarForm({ calendar, editable, reload, saved, clearSaved }: { calendar: Calendar; editable: boolean; reload: (action: string) => void; saved: boolean; clearSaved: () => void }) {
  const [editing, setEditing] = useState(false);
  const [zone, setZone] = useState(calendar.timezone ?? '');
  const [date] = useState(() => new Date());
  const [options] = useState(() => timezoneOptions(calendar.timezone));
  const [busy, setBusy] = useState(false);
  const [blocked, setBlocked] = useState(false);
  const [notice, setNotice] = useState('');
  async function save(event: FormEvent) {
    event.preventDefault(); if (busy || blocked) return;
    if (!zone.trim()) { setNotice('Timezone is required.'); return; }
    setBusy(true); setNotice('');
    try { await request(CALENDAR, { method: 'POST', body: { timezone: zone.trim() } }); reload("calendar"); }
    catch (error) { setNotice(failure(error)); setBlocked(!(error instanceof ApiError && error.status === 400)); }
    finally { setBusy(false); }
  }
  return editable && editing ? <form onSubmit={save} onChange={clearSaved} className="auth-form"><fieldset disabled={busy || blocked} className="organization-fields">
    <div className="field"><label htmlFor="organization-timezone">Timezone</label>
      <select id="organization-timezone" value={zone} required onChange={e => setZone(e.target.value)}>
        <option value="">Select a timezone</option>
        {options.map(option => <option key={option} value={option}>{timezoneLabel(option, date)}</option>)}
      </select>
    </div>
    <p>UTC offsets reflect the current date and may change with daylight saving time. Reload before editing because the calendar API does not check an expected revision.</p>
    <div className="organization-actions"><Button intent="primary" pending={busy} saved={saved} disabled={!zone || zone === calendar.timezone} pendingLabel="Saving…" type="submit">Save Timezone</Button>
    <Button intent="secondary" onClick={() => { setZone(calendar.timezone ?? ''); setNotice(''); setEditing(false); }}>Cancel Changes</Button></div></fieldset>{busy && <Status>Saving timezone…</Status>}{notice && <Status error>{notice}</Status>}</form>
    : <div className="organization-fields"><p><strong>Organization Timezone</strong></p><p>{calendar.timezone ? timezoneLabel(calendar.timezone, date) : 'Not configured'}</p>{editable && <div className="organization-actions"><Button intent="secondary" onClick={() => { clearSaved(); setEditing(true); }}>Edit Timezone</Button></div>}</div>;
}
type Loaded = { profile: Profile; sections?: Section[]; calendar?: Calendar; settingsError?: string };
function OrganizationContent({ updated, reload, savedAction, clearSaved }: { updated: boolean; reload: (action: string) => void; savedAction: string; clearSaved: () => void }) {
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    const options = { signal: controller.signal };
    async function load() {
      try {
        const profile = await request<Profile>(PROFILE, options);
        const next: Loaded = { profile };
        const [sections, calendar] = await Promise.allSettled([
          profile.canManageTerminology ? request<Section[]>(SECTIONS, options) : Promise.resolve(undefined),
          profile.canReadCalendar ? request<Calendar>(CALENDAR, options) : Promise.resolve(undefined),
        ]);
        if (sections.status === 'fulfilled') next.sections = sections.value; else next.settingsError = failure(sections.reason);
        if (calendar.status === 'fulfilled') next.calendar = calendar.value; else next.settingsError = failure(calendar.reason);
        if (!controller.signal.aborted) setLoaded(next);
      } catch (cause) { if (!controller.signal.aborted) setError(failure(cause)); }
    }
    void load(); return () => controller.abort();
  }, []);
  if (error) return <Status error>{error}</Status>;
  if (!loaded) return <Status>Loading organization…</Status>;
  const { profile, sections, calendar, settingsError } = loaded;
  return <>{updated && <Status success>Organization information updated.</Status>}
    <section className="panel"><h2>Organizational Profile</h2>
      <p>The Organizational Profile contains the organization's official name and description. This information identifies the organization throughout EPMS.</p>
      <p>All authenticated users can view the Organizational Profile.</p>
      <p>System Administrators, Organization Administrators and Human Resources Managers can update the organization name.</p>
      {profile.canEditName ? <ProfileForm profile={profile} reload={reload} field="name" saved={savedAction === 'name'} clearSaved={clearSaved} /> : <><h3>Organization Name</h3><p>{profile.name}</p></>}
      <p>Organization Administrators, Human Resources Managers and Human Resources Generalists can update the organization description.</p>
      {profile.canEditDescription ? <ProfileForm profile={profile} reload={reload} field="description" saved={savedAction === 'description'} clearSaved={clearSaved} /> : <><h3>Organization Description</h3><p>{profile.description ?? 'No description'}</p></>}
      <dl><dt>Organization ID</dt><dd>{profile.organizationId}</dd><dt>Status</dt><dd>{profile.active ? 'Active' : 'Inactive'}</dd><dt>Created</dt><dd>{new Date(profile.createdAt).toLocaleString()}</dd><dt>Last updated</dt><dd>{new Date(profile.updatedAt).toLocaleString()}</dd></dl>
    </section>
    {settingsError && <Status error>{settingsError}</Status>}
    {sections && <section className="panel"><h2>Project Terminology</h2><p>Customize the section names, manager titles and descriptions of Project Management and Project Assurance &amp; Delivery to match your organization. Both sections operate independently and have distinct responsibilities. Renaming does not change their responsibilities, team relationships, permissions or project lifecycle rules.</p>{sections.map(section => <SectionForm key={section.sectionId} section={section} reload={reload} saved={savedAction === section.sectionId} clearSaved={clearSaved} />)}</section>}
    {(profile.canManageDepartments ?? profile.canEditProfile) && <Departments />}
    {calendar && <section className="panel"><h2>Calendar Settings</h2><p>The organization timezone establishes the time reference used for calendar events and reminders.</p><p>Only the Organization Administrator can update the organization timezone.</p><CalendarForm calendar={calendar} editable={profile.canEditCalendar} reload={reload} saved={savedAction === 'calendar'} clearSaved={clearSaved} /></section>}
  </>;
}
export function Organization() {
  const [revision, setRevision] = useState(0);
  const [updated, setUpdated] = useState(false);
  const [savedAction, setSavedAction] = useState('');
  useEffect(() => {
    if (!savedAction) return;
    const timer = window.setTimeout(() => { setSavedAction(''); setUpdated(false); }, 5000);
    return () => window.clearTimeout(timer);
  }, [savedAction, revision]);
  const reload = (action: string) => { setSavedAction(action); setUpdated(true); setRevision(value => value + 1); };
  const clearSaved = () => { setSavedAction(''); setUpdated(false); };
  const refresh = () => { clearSaved(); setUpdated(false); setRevision(value => value + 1); };
  return <><PageHeading>Organization</PageHeading><Button intent="secondary" onClick={refresh}>Reload organization</Button><OrganizationContent key={revision} updated={updated} reload={reload} savedAction={savedAction} clearSaved={clearSaved} /><OrganizationBranding manage /></>;
}
