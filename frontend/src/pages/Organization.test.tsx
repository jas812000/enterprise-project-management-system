import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { Organization, timezoneLabel } from './Organization';
vi.mock('../appearance/Branding', () => ({ OrganizationBranding: () => null }));
const profile = { organizationId: 'org', name: 'Example', description: null, active: true, createdAt: '2026-01-01T00:00:00Z', updatedAt: '2026-01-01T00:00:00Z', version: 0, canEditProfile: false, canEditName: false, canEditDescription: false, canManageTerminology: false, canReadCalendar: false, canEditCalendar: false };
const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status });
it('renders a read-only profile and does not request unauthorized settings', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json(profile)); vi.stubGlobal('fetch', fetcher);
  render(<Organization />);
  expect(await screen.findByText('Example')).toBeVisible();
  expect(screen.getByRole('heading', { name: 'Organizational Profile' })).toBeVisible();
  expect(screen.getByText('System Administrators, Organization Administrators and Human Resources Managers can update the organization name.')).toBeVisible();
  expect(screen.getByText('Organization Administrators, Human Resources Managers and Human Resources Generalists can update the organization description.')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Save Organization Name' })).not.toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledTimes(1);
});
it('submits expected version and requires reload after conflict', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ ...profile, canEditProfile: true, canEditName: true }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({}, 409));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  const user = userEvent.setup();
  const edit = await screen.findByRole('button', { name: 'Edit Organization Name' });
  expect(edit.parentElement).toHaveClass('organization-actions');
  await user.click(edit);
  const name = screen.getByLabelText('Organization Name');
  await user.clear(name);
  expect(screen.getByRole('button', { name: 'Save Organization Name' })).toBeDisabled();
  await user.type(name, '   ');
  expect(screen.getByRole('button', { name: 'Save Organization Name' })).toBeDisabled();
  expect(screen.queryByLabelText('Organization Description')).not.toBeInTheDocument();
  await user.clear(name); await user.type(name, 'Revised'); await user.type(screen.getByLabelText('Change Reason'), 'Fixture update'); await user.click(screen.getByLabelText('Confirm Organization Name Change')); await user.click(screen.getByRole('button', { name: 'Save Organization Name' }));
  expect(await screen.findByText('The information changed. Reload before trying again.')).toHaveAttribute('role', 'alert');
  expect(screen.getByRole('button', { name: 'Save Organization Name' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Save Organization Name' })).toHaveAttribute('data-state', 'idle');
  expect(screen.queryByRole('button', { name: 'Saved' })).not.toBeInTheDocument();
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toEqual({ name: 'Revised', description: null, version: 0, reason: 'Fixture update', confirmed: true });
});
it('uses server capabilities for terminology and calendar', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ ...profile, canManageTerminology: true, canReadCalendar: true, canEditCalendar: true }))
    .mockResolvedValueOnce(json([{ sectionId: 'section', operationalFunctionCode: 'PROJECT_MANAGEMENT', displayName: 'Projects', managerDisplayTitle: 'Manager', description: null, version: 0 }]))
    .mockResolvedValueOnce(json({ timezone: 'UTC', revision: 1 }));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  const terminologyEdit = await screen.findByRole('button', { name: 'Edit Terminology' });
  expect(terminologyEdit.parentElement).toHaveClass('organization-actions');
  await userEvent.click(terminologyEdit);
  expect(screen.getByLabelText('Section Name')).toHaveValue('Projects');
  const timezoneEdit = screen.getByRole('button', { name: 'Edit Timezone' });
  expect(timezoneEdit.parentElement).toHaveClass('organization-actions');
  await userEvent.click(timezoneEdit);
  expect(screen.getByLabelText('Timezone')).toHaveValue('UTC');
  expect(screen.queryByRole('button', { name: 'Save Organization Name' })).not.toBeInTheDocument();
});
it('provides a retry after a read failure', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({}, 503)).mockResolvedValueOnce(json(profile));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  expect(await screen.findByRole('alert')).toBeVisible();
  await userEvent.click(screen.getByRole('button', { name: 'Reload organization' }));
  expect(await screen.findByText('Example')).toBeVisible();
});

it('explains both operational functions and terminology controls after a custom rename', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ ...profile, canManageTerminology: true }))
    .mockResolvedValueOnce(json([
      { sectionId: 'management', operationalFunctionCode: 'PROJECT_MANAGEMENT', displayName: 'Operations', managerDisplayTitle: 'Operations Manager', description: null, version: 1 },
      { sectionId: 'assurance', operationalFunctionCode: 'PROJECT_ASSURANCE_DELIVERY', displayName: 'Quality', managerDisplayTitle: 'Quality Manager', description: null, version: 2 },
    ]));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  expect(await screen.findByRole('group', { name: 'Project Management' })).toBeVisible();
  expect(screen.getByRole('group', { name: 'Project Assurance & Delivery (PAD)' })).toBeVisible();
  expect(screen.getByText(/Coordinates assigned projects and Development Teams/)).toBeVisible();
  expect(screen.getByText(/Coordinates independent Review, Returned and Delivery Teams/)).toBeVisible();
  expect(screen.getAllByText('Current Name:')[0].parentElement).toHaveTextContent('Current Name: Operations');
  expect(screen.getAllByText('Current Manager Title:')[0].parentElement).toHaveTextContent('Current Manager Title: Operations Manager');
  expect(screen.getByText(/Renaming does not change their responsibilities/)).toBeVisible();
  for (const button of screen.getAllByRole('button', { name: 'Edit Terminology' })) await userEvent.click(button);
  expect(screen.getAllByText(/retaining the saved description/)).toHaveLength(2);
  expect(screen.getAllByText(/Exact duplicates cannot be overridden/)).toHaveLength(2);
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it('formats UTC offsets including seasonal and fractional offsets', () => {
  expect(timezoneLabel('America/Chicago', new Date('2026-01-15T12:00:00Z'))).toBe('America/Chicago (UTC-06:00)');
  expect(timezoneLabel('America/Chicago', new Date('2026-07-15T12:00:00Z'))).toBe('America/Chicago (UTC-05:00)');
  expect(timezoneLabel('Asia/Kolkata', new Date('2026-01-15T12:00:00Z'))).toBe('Asia/Kolkata (UTC+05:30)');
  expect(timezoneLabel('UTC', new Date('2026-01-15T12:00:00Z'))).toBe('UTC (UTC+00:00)');
});
it('offers timezone identifiers and submits the identifier without its display offset', async () => {
  const settings = { ...profile, canReadCalendar: true, canEditCalendar: true };
  const fetcher = vi.fn().mockResolvedValueOnce(json(settings))
    .mockResolvedValueOnce(json({ timezone: 'US/Central', revision: 1 }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({ timezone: 'America/Chicago', revision: 2 }))
    .mockResolvedValueOnce(json(settings)).mockResolvedValueOnce(json({ timezone: 'America/Chicago', revision: 2 }));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Timezone' }));
  const select = screen.getByRole('combobox', { name: 'Timezone' });
  expect(select).toHaveValue('US/Central');
  expect(screen.getByRole('option', { name: /^America\/Chicago \(UTC-0[56]:00\)$/ })).toBeInTheDocument();
  await userEvent.selectOptions(select, 'America/Chicago');
  await userEvent.click(screen.getByRole('button', { name: 'Save Timezone' }));
  expect(await screen.findByText('Organization information updated.')).toBeVisible();
  expect(screen.queryByRole('combobox', { name: 'Timezone' })).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button', { name: 'Edit Timezone' }));
  await userEvent.selectOptions(screen.getByRole('combobox', { name: 'Timezone' }), 'UTC');
  expect(screen.getByRole('button', { name: 'Save Timezone' })).toHaveAttribute('data-state', 'idle');
  expect(JSON.parse(fetcher.mock.calls[3][1].body)).toEqual({ timezone: 'America/Chicago' });
}, 15_000);

it('explains read-only calendar settings without offering an unauthorized dropdown', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ ...profile, canReadCalendar: true })).mockResolvedValueOnce(json({ timezone: null, revision: 0 })));
  render(<Organization />);
  expect(await screen.findByText('Only the Organization Administrator can update the organization timezone.')).toBeVisible();
  expect(screen.getByText('Not configured')).toBeVisible();
  expect(screen.queryByRole('combobox', { name: 'Timezone' })).not.toBeInTheDocument();
});

it('allows a description-only capability and preserves the name', async () => {
  const editable = { ...profile, canEditProfile: true, canEditDescription: true, description: 'Original' };
  const fetcher = vi.fn().mockResolvedValueOnce(json(editable))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({ ...editable, description: 'Revised', version: 1 }))
    .mockResolvedValueOnce(json({ ...editable, description: 'Revised', version: 1 }));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Edit Organization Description' }));
  const description = screen.getByLabelText('Organization Description');
  expect(screen.queryByLabelText('Organization Name')).not.toBeInTheDocument();
  await user.clear(description); await user.type(description, 'Revised');
  await user.type(screen.getByLabelText('Change Reason'), 'Fixture update');
  await user.click(screen.getByRole('button', { name: 'Save Organization Description' }));
  expect(await screen.findByText('Organization information updated.')).toBeVisible();
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toEqual({ name: 'Example', description: 'Revised', version: 0, reason: 'Fixture update', confirmed: false });
});

it('starts editable settings read-only and cancels name and terminology drafts without writing', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ ...profile, canEditName: true, canEditDescription: true,
    canManageTerminology: true, canReadCalendar: true, canEditCalendar: true }))
    .mockResolvedValueOnce(json([{ sectionId: 'section', operationalFunctionCode: 'PROJECT_MANAGEMENT',
      displayName: 'Projects', managerDisplayTitle: 'Manager', description: null, version: 0 }]))
    .mockResolvedValueOnce(json({ timezone: 'UTC', revision: 1 }));
  vi.stubGlobal('fetch', fetcher); render(<Organization />);
  await screen.findByRole('button', { name: 'Edit Organization Name' });
  for (const label of ['Organization Name', 'Organization Description', 'Section Name', 'Timezone']) {
    expect(screen.queryByLabelText(label)).not.toBeInTheDocument();
  }
  await userEvent.click(screen.getByRole('button', { name: 'Edit Organization Name' }));
  await userEvent.clear(screen.getByLabelText('Organization Name'));
  await userEvent.click(screen.getByRole('button', { name: 'Cancel Changes' }));
  expect(screen.queryByLabelText('Organization Name')).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button', { name: 'Edit Organization Name' }));
  expect(screen.getByLabelText('Organization Name')).toHaveValue('Example');
  await userEvent.click(screen.getByRole('button', { name: 'Cancel Changes' }));
  await userEvent.click(screen.getByRole('button', { name: 'Edit Terminology' }));
  await userEvent.clear(screen.getByLabelText('Section Name'));
  expect(screen.getByRole('button', { name: 'Save Terminology' })).toBeDisabled();
  await userEvent.click(screen.getByRole('button', { name: 'Cancel Changes' }));
  await userEvent.click(screen.getByRole('button', { name: 'Edit Timezone' }));
  expect(screen.getByRole('button', { name: 'Save Timezone' })).toBeDisabled();
  await userEvent.click(screen.getByRole('button', { name: 'Cancel Changes' }));
  expect(fetcher).toHaveBeenCalledTimes(3);
});
