import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { ApiError, request } from '../api/client';
import { Button, Field, Status } from '../components/ui';
import { EmployeeIdentity } from './EmployeeIdentity';

export const personalFields = [
  ['preferredName', 'Preferred Name', 100], ['personalPhone', 'Personal Phone', 50],
  ['personalEmail', 'Personal Email', 320], ['streetAddress', 'Street Address', 200],
  ['apartmentSuite', 'Apartment / Suite (Optional)', 100], ['city', 'City', 100],
  ['state', 'State', 2], ['zipCode', 'ZIP Code', 10],
  ['emergencyName', 'Emergency Contact Name', 150], ['emergencyRelationship', 'Relationship', 100],
  ['emergencyPhone', 'Emergency Phone', 50], ['emergencyAlternatePhone', 'Alternate Phone', 50],
] as const;
export const states = 'AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY'.split(' ');
export const stateLabels = 'Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|District of Columbia|Florida|Georgia|Hawaii|Idaho|Illinois|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington|West Virginia|Wisconsin|Wyoming'.split('|');
type Personal = { version: number; details: Record<string, string> };
type Department = { id: string; name: string; description: string | null; active: boolean; version: number };
function failure(cause: unknown) {
  if (cause instanceof ApiError) {
    if (cause.status === 403) return 'Access denied.';
    if (cause.status === 409) {
      const code = (cause.problem as { code?: string } | undefined)?.code;
      if (code === 'DEPARTMENT_ASSIGNED') return 'This department cannot be deactivated while employees are assigned to it. Reassign those employees first.';
      if (code === 'DEPARTMENT_DUPLICATE') return 'A department with this name already exists. Enter a different name.';
      if (code === 'DEPARTMENT_STALE') return 'This department was modified by another user. Reload before retrying.';
      return 'The record changed. Reload before retrying.';
    }
    if (cause.status === 400) return 'Check the entered information.';
  }
  return 'Request could not be completed. Reload before retrying.';
}
export function PersonalInformation({ id, management = false }: { id: string; management?: boolean }) {
  const [open, setOpen] = useState(false);
  const [notice, setNotice] = useState('');
  return <section className="panel personnel-section"><h3>Personal Information</h3>
    <Button intent="secondary" onClick={() => { setOpen(!open); setNotice(''); }}>{open ? 'Close Personal Information' : 'View Personal Information'}</Button>
    {notice && <Status success>{notice}</Status>}
    {open && <><PersonalForm key={id} id={id} saved={() => { setOpen(false); setNotice('Personal information saved successfully.'); }} /><EmployeeIdentity id={id} management={management} display={management ? 'both' : 'identity'} /></>}
  </section>;
}
function PersonalForm({ id, saved }: { id: string; saved: () => void }) {
  const url = `/api/employees/${encodeURIComponent(id)}/personal`;
  const [data, setData] = useState<Personal | null>(null);
  const [editing, setEditing] = useState(false);
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    void request<Personal>(url, { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) setData(value);
    }).catch(cause => { if (!controller.signal.aborted) setNotice(failure(cause)); });
    return () => controller.abort();
  }, [url]);
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (!data || busy) return;
    const form = new FormData(event.currentTarget);
    const details = Object.fromEntries(personalFields.map(([name]) => [name, String(form.get(name) ?? '').trim()]));
    if (data.details.address) details.address = data.details.address;
    const addressFields = ['streetAddress', 'apartmentSuite', 'city', 'state', 'zipCode'];
    if (addressFields.some(name => details[name]) && (!details.streetAddress || !details.city || !states.includes(details.state) || !/^\d{5}(-\d{4})?$/.test(details.zipCode))) {
      setNotice('Enter a street address, city, state and valid ZIP Code (five digits or ZIP+4).'); return;
    }
    if (details.streetAddress) delete details.address;
    setBusy(true); setNotice('');
    try {
      await request<void>(url, { method: 'POST', body: { version: data.version, details } });
      saved();
    } catch (cause) { setNotice(failure(cause)); } finally { setBusy(false); }
  }
  return <>{notice && <Status error>{notice}</Status>}{data && <>
    {!editing ? <><dl className="employee-definition">{personalFields.map(([name, label]) => <div className="personnel-definition-row" key={name}><dt>{label}</dt><dd>{name === 'state' ? stateLabels[states.indexOf(data.details[name])] ?? 'Not assigned' : data.details[name] || 'Not assigned'}</dd></div>)}
      {data.details.address && <div className="personnel-definition-row"><dt>Previous Home Address</dt><dd>{data.details.address}</dd></div>}</dl>
      <div className="employee-form-actions"><Button intent="primary" onClick={() => { setNotice(''); setEditing(true); }}>Edit</Button></div></> :
    <form className="employee-spaced-form" onSubmit={event => void save(event)}>
      {data.details.address && <p>Previous Home Address: {data.details.address}. Enter the structured address to replace it.</p>}
      <fieldset disabled={busy}>{personalFields.map(([name, label, max]) => name === 'state' ?
        <div className="field" key={name}><label htmlFor={`personal-${id}-state`}>State</label><select id={`personal-${id}-state`} name="state" defaultValue={data.details.state ?? ''}><option value="">Select State</option>{states.map((state, index) => <option key={state} value={state}>{stateLabels[index]}</option>)}</select></div> :
        <Field key={name} id={`personal-${id}-${name}`} name={name} label={label} maxLength={max} type={name === 'personalEmail' ? 'email' : 'text'} defaultValue={data.details[name] ?? ''} />)}
        <div className="employee-form-actions"><Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit">Save Personal Information</Button><Button intent="secondary" onClick={() => { setEditing(false); setNotice(''); }}>Cancel</Button></div>
      </fieldset></form>}</>}</>;
}
export function Departments() {
  const [open, setOpen] = useState(false);
  return <section className="panel"><h2>Departments</h2><Button intent="secondary" onClick={() => setOpen(!open)}>{open ? 'Close Departments' : 'Manage Departments'}</Button>
    {open && <DepartmentManager />}</section>;
}
function DepartmentManager() {
  const [items, setItems] = useState<Department[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [revision, setRevision] = useState(0);
  const [notice, setNotice] = useState('');
  const [selected, setSelected] = useState<string | null>(null);
  useEffect(() => {
    const controller = new AbortController();
    void request<Department[]>('/api/employees/departments', { signal: controller.signal }).then(value => {
      if (!controller.signal.aborted) setItems(value);
    }).catch(cause => { if (!controller.signal.aborted) setLoadError(failure(cause)); });
    return () => controller.abort();
  }, [revision]);
  return <>{loadError && !items && <Status error>{loadError}</Status>}{notice && <Status success>{notice}</Status>}{items && <>
    <p>The six departments are permanent. Their names and descriptions may be updated; they cannot be added or deactivated.</p>
    {items.map(item => <section className="panel" key={item.id}><h3>{item.name}</h3><p>{item.active ? 'Active' : 'Inactive'}</p>
      {item.description && <p>{item.description}</p>}<Button intent="primary" onClick={() => setSelected(item.id)}>Edit Department</Button>
      {selected === item.id && <DepartmentForm department={item} saved={() => { setSelected(null); setNotice('Department information saved successfully.'); setRevision(v => v + 1); }} cancel={() => setSelected(null)} />}</section>)}
  </>}</>;
}
function DepartmentForm({ department, saved, cancel }: { department: Department; saved: () => void; cancel: () => void }) {
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy) return;
    const form = new FormData(event.currentTarget); setBusy(true); setNotice('');
    try { await request<void>(`/api/employees/departments/${encodeURIComponent(department.id)}`, { method: 'POST', body: {
      name: String(form.get('name') ?? '').trim(), description: String(form.get('description') ?? '').trim() || null,
      active: true, version: department.version,
      reason: String(form.get('reason') ?? '').trim(),
    } }); saved(); } catch (cause) { setNotice(failure(cause)); } finally { setBusy(false); }
  }
  return <form className="employee-spaced-form personnel-section" onSubmit={event => void save(event)}><fieldset disabled={busy}>
    <Field id="department-name" name="name" label="Department Name" required maxLength={200} defaultValue={department?.name ?? ''} />
    <Field id="department-description" name="description" label="Description" maxLength={2000} defaultValue={department?.description ?? ''} />
    <Field id="department-reason" name="reason" label="Change Reason" required maxLength={500} />
    <div className="employee-form-actions"><Button intent="primary" pending={busy} pendingLabel="Saving…" type="submit">Save</Button><Button intent="secondary" onClick={cancel}>Cancel</Button></div>
  </fieldset>{notice && <Status error>{notice}</Status>}</form>;
}
