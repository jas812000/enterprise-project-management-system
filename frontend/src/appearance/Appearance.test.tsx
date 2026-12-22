import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { SessionProvider } from '../auth/session';
import { AppearanceProvider, AppearanceSettings } from './Appearance';
import { OrganizationBranding } from './Branding';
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
  await userEvent.upload(await screen.findByLabelText('Choose PNG Logo'), new File(['example'], 'logo.png', { type: 'image/png' }));
  await userEvent.click(screen.getByRole('button', { name: 'Replace Logo' }));
  expect(await screen.findByText('Awaiting security scanning.')).toBeVisible();
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(fetcher.mock.calls[2][1].body).toBeInstanceOf(FormData);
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
it('retains published logo and requires refresh after upload failure', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(json({ hasLogo: true, logoId: 'clean', canManageLogo: true, status: 'CLEAN' }))
    .mockResolvedValueOnce(json({ headerName: 'X-CSRF-TOKEN', token: 'test' })).mockResolvedValueOnce(json({}, 400)));
  render(<OrganizationBranding manage />);
  await userEvent.upload(await screen.findByLabelText('Choose PNG Logo'), new File(['bad'], 'bad.png', { type: 'image/png' }));
  await userEvent.click(screen.getByRole('button', { name: 'Replace Logo' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Reload branding');
  expect(screen.getByAltText('Published Organization Logo')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Replace Logo' })).toBeDisabled();
});
