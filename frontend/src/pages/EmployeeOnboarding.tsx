import { useState } from 'react';
import type { FormEvent } from 'react';
import { ApiError } from '../api/client';
import { employeeApi } from '../api/employees';
import { validWorkEmail } from '../api/workEmail';
import type { OnboardingOptions } from '../api/employees';
import { Button, Field, Status } from '../components/ui';
import { preparePhoto } from './EmployeeIdentity';
import { personalFields, states, stateLabels } from './PersonnelPanels';

const errors: Record<string, string> = {
  DENIED: 'You are not authorized to create employees.',
  INVALID: 'Enter a valid name, work email and provisioning reason.',
  EMAIL_INVALID: 'Enter a work email with a complete domain, for example name@example.com.',
  DUPLICATE_EMAIL: 'An employee already has this work email. Enter a different email.',
  DUPLICATE_EMPLOYEE_NUMBER: 'An employee already has this employee number. Enter a different number.',
  DEPARTMENT_UNAVAILABLE: 'The selected department is no longer available. Reload the employee choices.',
  SUPERVISOR_UNAVAILABLE: 'The selected supervisor is no longer available. Reload the employee choices.',
  TEAM_UNAVAILABLE: 'The selected Team is unavailable or the membership was rejected. No employee was created.',
  TEAM_DENIED: 'Team assignment requires separate Team administrative authority.',
  OFFICIAL_INVALID: 'Check the official employment information, including dates and field lengths.',
  IDENTITY_INVALID: 'Check the middle name and date of birth. The birth date cannot be in the future.',
  PERSONAL_INVALID: 'Check personal contact, address and emergency contact information.',
  PHOTO_INVALID: 'The photograph is invalid or exceeds the supported image limits.',
  PHOTO_REJECTED: 'The photograph was rejected by malware screening. No employee was created.',
  SCAN_UNAVAILABLE: 'Photograph screening is temporarily unavailable. No employee was created.',
  PASSWORD_LENGTH: 'Initial Password must contain 15 to 128 characters.',
  PASSWORD_COMPROMISED: 'This password was found in compromised-password screening. Choose a different password.',
  SCREENING_UNAVAILABLE: 'Password screening is temporarily unavailable. No employee was created.',
  PROVISIONING_UNAVAILABLE: 'Employee provisioning is temporarily unavailable. No employee was created.',
};
function onboardingFailure(cause: unknown) {
  if (cause instanceof ApiError) {
    const code = (cause.problem as { code?: string } | undefined)?.code;
    if (code && errors[code]) return errors[code];
    if (cause.status === 413) return 'The photograph exceeds the server upload limit.';
    if (cause.status === 403) return errors.DENIED;
    if (cause.status === 503) return 'Provisioning is unavailable. Search by work email before retrying.';
    return 'No confirmation was received. Search by work email before retrying.';
  }
  return cause instanceof Error ? cause.message : 'No confirmation was received. Search by work email before retrying.';
}
export function AddEmployee({ options, cancel, saved }: { options: OnboardingOptions; cancel: () => void; saved: () => void }) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const form = event.currentTarget;
    const fields = new FormData(form);
    const value = (key: string) => String(fields.get(key) ?? '').trim();
    const optional = (key: string) => value(key) || null;
    if (!validWorkEmail(value('email'))) { setError(errors.EMAIL_INVALID); return; }
    const password = String(fields.get('password') ?? '');
    const count = Array.from(password.normalize('NFC')).length;
    if (count < 15 || count > 128) { setError(errors.PASSWORD_LENGTH); return; }
    const personal = Object.fromEntries(personalFields.map(([key]) => [key, value(key)]));
    if (['streetAddress', 'apartmentSuite', 'city', 'state', 'zipCode'].some(key => personal[key]) &&
        (!personal.streetAddress || !personal.city || !states.includes(personal.state) || !/^\d{5}(-\d{4})?$/.test(personal.zipCode))) {
      setError('Enter a street address, city, state and valid ZIP Code (five digits or ZIP+4).'); return;
    }
    const details = { email: value('email'), reason: value('reason'),
      official: { firstName: value('firstName'), lastName: value('lastName'), employeeNumber: optional('employeeNumber'),
        jobTitle: null, departmentId: null, supervisorUserId: optional('supervisorUserId'),
        workPhone: optional('workPhone'), workPhoneExtension: optional('workPhoneExtension'),
        employmentStartDate: optional('employmentStartDate'), employmentType: optional('employmentType') },
      identity: { middleName: optional('middleName'), dateOfBirth: optional('dateOfBirth') }, personal,
      teamId: null };
    const passwordInput = form.elements.namedItem('password');
    if (passwordInput instanceof HTMLInputElement) passwordInput.value = '';
    setBusy(true); setError('');
    try {
      const body = new FormData();
      body.set('details', JSON.stringify(details)); body.set('password', password);
      const photo = fields.get('photo');
      if (photo instanceof File && photo.size) body.set('photo', await preparePhoto(photo));
      const result = await employeeApi.onboard(body);
      if (result?.code !== 'CREATED' || !result.userId) throw new Error('No confirmation was received. Search by work email before retrying.');
      saved();
    } catch (cause) { setError(onboardingFailure(cause)); }
    finally { setBusy(false); }
  }
  return <section className="panel"><h2>Add Employee</h2>
    <p>Create an employee without a department or job. The employee will appear under Unassigned Employees. Department, job and Team assignments are separate authorized operations after onboarding. The initial password must be changed at first sign-in.</p>
    {error && <Status error>{error}</Status>}
    <form className="employee-spaced-form" onSubmit={event => void submit(event)}><fieldset disabled={busy}>
      <section className="panel personnel-section"><h3>Identity Information</h3>
        <Field id="employee-first" name="firstName" label="First Name" required maxLength={100} />
        <Field id="employee-middle" name="middleName" label="Middle Name" maxLength={100} />
        <Field id="employee-last" name="lastName" label="Last Name" required maxLength={100} />
        <Field id="employee-birth" name="dateOfBirth" label="Date of Birth" type="date" />
        <Field id="employee-number" name="employeeNumber" label="Employee Number" maxLength={50} />
        <Field id="employee-photo" name="photo" label="Profile Photograph (Optional)" type="file" accept="image/*,.heic,.heif" />
        <p>Up to 25 MB; supported photographs are scanned and resized. HEIC/HEIF requires native browser support.</p>
      </section>
      <section className="panel personnel-section"><h3>Personal Information</h3>
        {personalFields.map(([name, label, max]) => name === 'state' ?
          <div className="field" key={name}><label htmlFor="onboarding-state">State</label><select id="onboarding-state" name="state">
            <option value="">Select State</option>{states.map((state, index) => <option key={state} value={state}>{stateLabels[index]}</option>)}</select></div> :
          <Field key={name} id={`onboarding-${name}`} name={name} label={label} maxLength={max} type={name === 'personalEmail' ? 'email' : 'text'} />)}
      </section>
      <section className="panel personnel-section"><h3>Work and Employment Information</h3>
        <Field id="employee-email" name="email" label="Work Email" type="email" required maxLength={254} />
        <Field id="employee-phone" name="workPhone" label="Work Phone" type="tel" maxLength={50} />
        <Field id="employee-extension" name="workPhoneExtension" label="Work Phone Extension" maxLength={20} />
        <Field id="employee-start" name="employmentStartDate" label="Employment Start Date" type="date" />
        <div className="field"><label htmlFor="employee-type">Employment Type</label><select id="employee-type" name="employmentType"><option value="">Not assigned</option>
          {['Full-time', 'Part-time', 'Contract', 'Temporary', 'Intern'].map(type => <option key={type} value={type}>{type}</option>)}</select></div>
        <div className="field"><label htmlFor="employee-supervisor">Organizational Supervisor</label><select id="employee-supervisor" name="supervisorUserId"><option value="">Not assigned</option>
          {options.supervisors.map(item => <option key={item.id} value={item.id}>{item.name} — {item.email}</option>)}</select></div>
      </section>
      <section className="panel personnel-section"><h3>Account Provisioning</h3>
        <Field id="employee-password" name="password" label="Initial Password" type="password" autoComplete="new-password" required />
        <Field id="employee-reason" name="reason" label="Provisioning Reason" required maxLength={500} />
        <div className="employee-form-actions"><Button intent="primary" pending={busy} type="submit">{busy ? 'Creating Employee…' : 'Create Employee'}</Button><Button intent="secondary" onClick={cancel}>Cancel</Button></div>
      </section>
    </fieldset></form>{error && <p className="epms-feedback" data-tone="warning" role="status">Employee creation has not been confirmed.</p>}
  </section>;
}
