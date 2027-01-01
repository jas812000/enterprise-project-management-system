import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { SessionProvider } from '../auth/session';
import { AppearanceProvider, AppearanceSettings } from './Appearance';
import { OrganizationBranding } from './Branding';
import { prepareLogo } from './LogoImage';
vi.mock('./LogoImage', () => ({ prepareLogo: vi.fn() }));
const prepared = () => ({ file: new File(['prepared PNG'], 'organization-logo.png', { type: 'image/png' }), width: 2048, height: 684, reduced: true, cropped: false, lowResolution: false });
const identity = { userId: 'u', email: 'example@example.test', firstName: 'Example', lastName: 'User', mustChangePassword: false };
const defaults = { theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 };
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status });
it('loads and persists account appearance with its expected version', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json(identity)).mockResolvedValueOnce(json(defaults)).mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({ ...defaults, theme: 'DARK', version: 1 }));
  vi.stubGlobal('fetch', fetcher);
  render(<SessionProvider><AppearanceProvider><AppearanceSettings /></AppearanceProvider></SessionProvider>);
  await waitFor(() => expect(screen.getByLabelText('Application Theme')).toBeEnabled());
  const theme = screen.getByLabelText('Application Theme');
  expect(screen.queryByText('Appearance preferences are saved.')).toBeNull();
  await userEvent.selectOptions(theme, 'DARK');
  expect(document.querySelector('.appearance-root')).toHaveAttribute('data-theme', 'system');
  await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));
  await screen.findByText('Appearance preferences are saved.');
  await waitFor(() => expect(theme).toHaveValue('DARK'));
  expect(JSON.parse(fetcher.mock.calls[3][1].body)).toEqual({ ...defaults, theme: 'DARK' });
  expect(document.querySelector('.appearance-root')).toHaveAttribute('data-theme', 'dark');
});
it('blocks edits after stale version until reload', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json(identity)).mockResolvedValueOnce(json(defaults)).mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({}, 409)));
  render(<SessionProvider><AppearanceProvider><AppearanceSettings /></AppearanceProvider></SessionProvider>);
  await waitFor(() => expect(screen.getByLabelText('Application Theme')).toBeEnabled());
  const theme = screen.getByLabelText('Application Theme');
  await userEvent.selectOptions(theme, 'LIGHT');
  await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('another device'); expect(theme).toBeDisabled();
});
it('shows only published logo to a read-only user', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: false, status: 'CLEAN' })));
  render(<OrganizationBranding manage />);
  expect(await screen.findByAltText('Published Organization Logo')).toHaveAttribute('src', '/api/organization/branding/logo?version=clean');
  expect(screen.queryByRole('button', { name: 'Replace Logo' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Upload Logo' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Remove Logo' })).not.toBeInTheDocument();
});
it('keeps published logo visible while replacement is quarantined', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'CLEAN' })).mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'QUARANTINED' }));
  vi.stubGlobal('fetch', fetcher); render(<OrganizationBranding manage />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Organization Logo' }));
  vi.mocked(prepareLogo).mockResolvedValueOnce(prepared());
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'logo.jpg', { type: 'image/jpeg' }));
  await waitFor(() => expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeEnabled());
  expect(screen.getByText(/Prepared PNG: 2048 × 684 pixels/)).toBeVisible();
  await userEvent.click(screen.getByRole('button', { name: 'Replace Logo' }));
  expect(await screen.findByText('Awaiting security scanning.')).toBeVisible();
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(fetcher.mock.calls[2][1].body).toBeInstanceOf(FormData);
  expect((fetcher.mock.calls[2][1].body as FormData).get('file')).toMatchObject({ name: 'organization-logo.png', type: 'image/png' });
});

it('persists density and sidebar and restores defaults with the current version', async () => {
  const token = () => json({ headerName: 'X-CSRF-TOKEN', token: 'test' });
  const compact = { ...defaults, density: 'COMPACT', version: 1 };
  const collapsed = { ...compact, sidebar: 'COLLAPSED', version: 2 };
  const fetcher = vi.fn().mockResolvedValueOnce(json(identity)).mockResolvedValueOnce(json(defaults))
    .mockResolvedValueOnce(token()).mockResolvedValueOnce(json(compact))
    .mockResolvedValueOnce(token()).mockResolvedValueOnce(json(collapsed))
    .mockResolvedValueOnce(token()).mockResolvedValueOnce(json({ ...defaults, version: 3 }));
  vi.stubGlobal('fetch', fetcher);
  render(<SessionProvider><AppearanceProvider><AppearanceSettings /></AppearanceProvider></SessionProvider>);
  await waitFor(() => expect(screen.getByLabelText('Display Density')).toBeEnabled());
  await userEvent.selectOptions(screen.getByLabelText('Display Density'), 'COMPACT');
  await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));
  await waitFor(() => expect(document.querySelector('.appearance-root')).toHaveAttribute('data-density', 'compact'));
  await waitFor(() => expect(screen.getByLabelText('Display Density')).toHaveValue('COMPACT'));
  await userEvent.selectOptions(screen.getByLabelText('Sidebar'), 'COLLAPSED');
  await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));
  await waitFor(() => expect(document.querySelector('.appearance-root')).toHaveAttribute('data-sidebar', 'collapsed'));
  await waitFor(() => expect(screen.getByLabelText('Sidebar')).toHaveValue('COLLAPSED'));
  expect(document.querySelector('.appearance-root')).toHaveAttribute('data-sidebar', 'collapsed');
  await userEvent.click(screen.getByRole('button', { name: 'Restore Default Appearance' }));
  await waitFor(() => expect(screen.getByLabelText('Sidebar')).toHaveValue('EXPANDED'));
  expect(await screen.findByText('Appearance preferences are saved.')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Save Changes' })).toBeDisabled();
  expect(JSON.parse(fetcher.mock.calls[7][1].body)).toEqual({ ...defaults, version: 2 });
});
it('retains published logo and requires refresh after an unavailable server response', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'CLEAN' }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({}, 503)));
  render(<OrganizationBranding manage />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Organization Logo' }));
  vi.mocked(prepareLogo).mockResolvedValueOnce(prepared());
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'logo.png', { type: 'image/png' }));
  await waitFor(() => expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeEnabled());
  await userEvent.click(screen.getByRole('button', { name: 'Replace Logo' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Reload branding');
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeDisabled();
});

it('saves the application name using the current version without changing the logo', async () => {
  const branding = { hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'CLEAN',
    applicationName: 'Enterprise Project Management System', applicationNameVersion: 0 };
  const fetcher = vi.fn().mockResolvedValueOnce(json(branding))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' }))
    .mockResolvedValueOnce(json({ ...branding, applicationName: 'Acme Projects', applicationNameVersion: 1 }));
  vi.stubGlobal('fetch', fetcher);
  render(<OrganizationBranding manage />);
  expect(await screen.findByText('Enterprise Project Management System')).toBeVisible();
  expect(screen.queryByLabelText('Application Name')).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button', { name: 'Edit Application Name' }));
  const name = screen.getByLabelText('Application Name');
  await userEvent.clear(name);
  expect(screen.getByRole('button', { name: 'Save Application Name' })).toBeDisabled();
  await userEvent.type(name, 'Acme Projects');
  await userEvent.click(screen.getByRole('button', { name: 'Save Application Name' }));
  expect(await screen.findByText('Application name saved.')).toHaveAttribute('data-tone', 'success');
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toEqual({ version: 0, applicationName: 'Acme Projects' });
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(screen.queryByLabelText('Application Name')).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button', { name: 'Edit Application Name' }));
  expect(screen.getByLabelText('Application Name')).toHaveValue('Acme Projects');
  await userEvent.click(screen.getByRole('button', { name: 'Restore Default Name' }));
  expect(screen.getByLabelText('Application Name')).toHaveValue('Enterprise Project Management System');
  await waitFor(() => expect(screen.queryByText('Application name saved.')).not.toBeInTheDocument(), { timeout: 6500 });
}, 15000);
it('does not expose application name editing to read-only branding viewers', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: false, logoId: null,
    canManageLogo: false, status: 'NONE', applicationName: 'Acme Projects', applicationNameVersion: 1 })));
  render(<OrganizationBranding manage />);
  expect(await screen.findByText('Acme Projects')).toBeVisible();
  expect(screen.queryByLabelText('Application Name')).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Save Application Name' })).not.toBeInTheDocument();
});

it('announces new clean logo once in green and dismisses feedback without removing published content', async () => {
  const initial = { hasLogo: false, logoId: null, canManageLogo: true, status: 'QUARANTINED',
    applicationName: 'Acme Projects', applicationNameVersion: 1 };
  const clean = { ...initial, hasLogo: true, logoId: 'published', status: 'CLEAN' };
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json(initial)).mockResolvedValueOnce(json(clean)));
  render(<OrganizationBranding manage />);
  expect(await screen.findByText('Awaiting security scanning.')).toBeVisible();
  await userEvent.click(screen.getByRole('button', { name: 'Refresh Branding Status' }));
  expect(await screen.findByText('Logo approved and published.')).toHaveAttribute('data-tone', 'success');
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  await waitFor(() => expect(screen.queryByText('Logo approved and published.')).not.toBeInTheDocument(), { timeout: 6500 });
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
}, 15000);

it('keeps the published logo and permits reselection after a rejected prepared image', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'CLEAN' }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({}, 400));
  vi.stubGlobal('fetch', fetcher);
  vi.mocked(prepareLogo).mockResolvedValueOnce(prepared());
  render(<OrganizationBranding manage />);
  const edit = await screen.findByRole('button', { name: 'Edit Organization Logo' });
  expect(edit.parentElement).toContainElement(screen.getByRole('button', { name: 'Refresh Branding Status' }));
  await userEvent.click(edit);
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'logo.webp', { type: 'image/webp' }));
  await waitFor(() => expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeEnabled());
  await userEvent.click(screen.getByRole('button', { name: 'Replace Logo' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('The prepared logo was rejected. Choose another image');
  expect(screen.getByLabelText('Choose Logo Image')).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeDisabled();
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(fetcher).toHaveBeenCalledTimes(3);
});

it('shows the format and resolution guidance and rejects a bad selection without an HTTP mutation', async () => {
  const fetcher = vi.fn().mockResolvedValueOnce(json({ hasLogo: false, logoId: null, canManageLogo: true, status: 'NONE' }));
  vi.stubGlobal('fetch', fetcher);
  vi.mocked(prepareLogo).mockRejectedValueOnce(new Error('Logo width and height must each be at least 64 pixels.'));
  render(<OrganizationBranding manage />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Organization Logo' }));
  expect(screen.getByText(/Accepted: PNG/)).toHaveTextContent('JPEG (.jpg, .jpeg) and WebP (.webp)');
  expect(screen.getByText(/Source limits:/)).toHaveTextContent('20 MiB');
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'tiny.png', { type: 'image/png' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('at least 64 pixels');
  expect(screen.getByRole('button', { name: 'Upload Logo' })).toBeDisabled();
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it('does not apply a prepared result after cancelling a pending selection', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: false, logoId: null, canManageLogo: true, status: 'NONE' })));
  let finish!: (value: ReturnType<typeof prepared>) => void;
  vi.mocked(prepareLogo).mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
  render(<OrganizationBranding manage />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Organization Logo' }));
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'logo.png', { type: 'image/png' }));
  expect(screen.getByRole('button', { name: 'Upload Logo' })).toBeDisabled();
  await userEvent.click(screen.getByRole('button', { name: 'Cancel Changes' }));
  await userEvent.click(screen.getByRole('button', { name: 'Edit Organization Logo' }));
  await act(async () => { finish(prepared()); });
  expect(screen.getByRole('button', { name: 'Upload Logo' })).toBeDisabled();
  expect(screen.queryByText(/Prepared PNG:/)).not.toBeInTheDocument();
});

it('shows the transparent-margin trim notice in the prepared logo preview', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: false, logoId: null, canManageLogo: true, status: 'NONE' })));
  vi.mocked(prepareLogo).mockResolvedValueOnce({ ...prepared(), cropped: true });
  render(<OrganizationBranding manage />);
  await userEvent.click(await screen.findByRole('button', { name: 'Edit Organization Logo' }));
  await userEvent.upload(screen.getByLabelText('Choose Logo Image'), new File(['example'], 'padded.png', { type: 'image/png' }));
  expect(await screen.findByText(/Transparent outer margins automatically trimmed/)).toBeVisible();
  expect(screen.getByRole('button', { name: 'Upload Logo' })).toBeEnabled();
});
