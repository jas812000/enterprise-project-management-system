import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { App } from './App';
import { request } from '../api/client';
import { Field } from '../components/ui';
const identity = { userId: 'u', email: 'user@example.test', firstName: 'Test', lastName: 'User', mustChangePassword: false };
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status });
const csrf = () => json({ token: 'test', headerName: 'X-CSRF-TOKEN', parameterName: '_csrf' });
const denied = () => new Response(null, { status: 401 });
function show(path = '/', ...responses: Response[]) {
  const fetcher = vi.fn(); responses.forEach(response => fetcher.mockResolvedValueOnce(response));
  vi.stubGlobal('fetch', (url: string, init?: RequestInit) => {
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled: false }));
    if (url === '/api/organization' && path !== '/organization') return Promise.resolve(json({ name: 'Acme Enterprises' }));
    if (url === '/api/settings/appearance') return Promise.resolve(json({ theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 }));
    if (url === '/api/organization/branding') return Promise.resolve(json({ hasLogo: false, logoId: null, canManageLogo: false, status: 'NONE' }));
    return fetcher(url, init);
  });
  render(<MemoryRouter initialEntries={[path]}><App /></MemoryRouter>);
  return fetcher;
}
async function signIn(password = 'example password') {
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Email address'), identity.email);
  await user.type(screen.getByLabelText('Password', { exact: true }), password);
  await user.click(screen.getByRole('button', { name: 'Sign in' }));
}
it('restores identity and navigates', async () => {
  show('/', json(identity)); expect(await screen.findByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible();
  expect(await screen.findByRole('heading', { name: 'Acme Enterprises' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Collapse Sidebar' })).toHaveAttribute('aria-expanded', 'true');
  await userEvent.click(screen.getByRole('link', { name: 'About' })); expect(screen.getByRole('heading', { name: 'About EPMS' })).toBeVisible();
});
it('protects anonymous workspace and logs in with fresh CSRF', async () => {
  const f = show('/', denied(), csrf(), json({ authenticated: true }), json(identity));
  await signIn(); expect(await screen.findByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible();
  expect(f.mock.calls.map(call => call[0])).toEqual(['/api/auth/me', '/api/auth/csrf', '/api/auth/login', '/api/auth/me']);
});
it('clears and hides a rejected sign-in password while preserving the email', async () => {
  show('/', denied(), csrf(), denied());
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Email address'), identity.email);
  await user.type(screen.getByLabelText('Password', { exact: true }), 'incorrect password');
  await user.click(screen.getByRole('button', { name: 'Show password' }));
  await user.click(screen.getByRole('button', { name: 'Sign in' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Invalid email or password.');
  expect(screen.getByLabelText('Email address')).toHaveValue(identity.email);
  const password = screen.getByLabelText('Password', { exact: true });
  expect(password).toHaveValue('');
  expect(password).toHaveAttribute('type', 'password');
  await waitFor(() => expect(password).toHaveFocus());
});
it('distinguishes denied login from invalid credentials', async () => { show('/', denied(), csrf(), json({}, 403)); await signIn(); expect(await screen.findByRole('alert')).toHaveTextContent('Request denied.'); });
it('handles rate limiting', async () => { show('/', denied(), csrf(), json({}, 429)); await signIn(); expect(await screen.findByRole('alert')).toHaveTextContent('Too many attempts.'); });
it('requires password change and reauthentication', async () => {
  const f = show('/', json({ ...identity, mustChangePassword: true }), csrf(), new Response(null, { status: 204 }), csrf(), json({ authenticated: true }), json(identity));
  const user = userEvent.setup(); await user.type(await screen.findByLabelText('Current password'), 'previous password');
  expect(screen.queryByRole('link', { name: 'Home' })).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('New password', { exact: true }), 'new longer password');
  await user.type(screen.getByLabelText('Confirm new password'), 'new longer password');
  await user.click(screen.getByRole('button', { name: 'Change password' }));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.getByText('Password changed. Sign in with your new password.')).toBeVisible();
  expect(f.mock.calls[2][0]).toBe('/api/auth/change-password');
  expect(screen.queryByRole('link', { name: 'Home' })).not.toBeInTheDocument();
  await signIn('new longer password');
  expect(await screen.findByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible();
  expect(screen.queryByText('Password changed. Sign in with your new password.')).not.toBeInTheDocument();
  expect(f.mock.calls.map(call => call[0])).toEqual(['/api/auth/me', '/api/auth/csrf', '/api/auth/change-password', '/api/auth/csrf', '/api/auth/login', '/api/auth/me']);
});
it('rejects mismatched confirmation before HTTP', async () => {
  const f = show('/change-password', json(identity)); const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Current password'), 'previous password');
  await user.type(screen.getByLabelText('New password', { exact: true }), 'new longer password');
  await user.type(screen.getByLabelText('Confirm new password'), 'different password');
  await user.click(screen.getByRole('button', { name: 'Change password' }));
  expect(screen.getByRole('alert')).toHaveTextContent('New passwords do not match.'); expect(f).toHaveBeenCalledTimes(1);
  for (const label of ['Current password', 'New password', 'Confirm new password']) {
    const field = screen.getByLabelText(label, { exact: true });
    expect(field).toHaveValue('');
    expect(field).toHaveAttribute('type', 'password');
  }
  expect(screen.getByLabelText('Current password')).toHaveFocus();
});
it('signs out and removes protected content', async () => {
  show('/', json(identity), csrf(), new Response(null, { status: 204 }));
  await userEvent.click(await screen.findByRole('button', { name: 'Sign out' }));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
});
it('handles expired session signal', async () => {
  show('/', json(identity)); await screen.findByRole('heading', { name: 'Welcome to EPMS' });
  window.dispatchEvent(new Event('epms:session-expired'));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
});
it('keeps authenticated access-denied state separate', async () => { show('/access-denied', json(identity)); expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible(); expect(screen.getByRole('button', { name: 'Sign out' })).toBeVisible(); });
it('fails closed on unavailable session and retries', async () => {
  const f = show('/', json({}, 503), denied()); expect(await screen.findByRole('alert')).toHaveTextContent('Unable to verify your session.');
  await userEvent.click(screen.getByRole('button', { name: 'Try again' })); expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible(); expect(f).toHaveBeenCalledTimes(2);
});
it('provides a not found route', async () => { show('/unknown', denied()); expect(screen.getByRole('heading', { name: 'Page not found' })).toBeVisible(); await waitFor(() => expect(screen.getByRole('link', { name: 'Sign in' })).toBeVisible()); });
it('provides an accessible field label', () => { render(<Field id="example" label="Example" />); expect(screen.getByRole('textbox', { name: 'Example' })).toBeVisible(); });

it('clears protected content on an actual business API 401', async () => {
  show('/', json(identity), denied());
  await screen.findByRole('heading', { name: 'Welcome to EPMS' });
  await act(async () => { await expect(request('/api/projects')).rejects.toMatchObject({ status: 401 }); });
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'Welcome to EPMS' })).not.toBeInTheDocument();
});
it('preserves the authenticated workspace on an actual business API 403', async () => {
  show('/', json(identity), json({}, 403));
  await screen.findByRole('heading', { name: 'Welcome to EPMS' });
  await act(async () => { await expect(request('/api/projects')).rejects.toMatchObject({ status: 403 }); });
  expect(screen.getByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Sign out' })).toBeVisible();
});


it('protects the Organization route before requesting business data', async () => {
  const fetcher = show('/organization', denied());
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(fetcher).toHaveBeenCalledTimes(1);
});
it('shows the Organization navigation to an authenticated user', async () => {
  show('/', json(identity));
  expect(await screen.findByRole('link', { name: 'Organization' })).toHaveAttribute('href', '/organization');
});

it('toggles and clears the sign-in password without submitting', async () => {
  const fetcher = show('/', denied());
  const user = userEvent.setup();
  const password = await screen.findByLabelText('Password', { exact: true });
  const email = screen.getByLabelText('Email address');
  await user.type(email, 'example@example.com');
  await user.click(screen.getByRole('button', { name: 'Clear email address' }));
  expect(email).toHaveValue('');
  expect(email).toHaveFocus();
  await user.type(password, 'example value');
  expect(password).toHaveAttribute('type', 'password');
  await user.click(screen.getByRole('button', { name: 'Show password' }));
  expect(password).toHaveAttribute('type', 'text');
  await user.click(screen.getByRole('button', { name: 'Hide password' }));
  expect(password).toHaveAttribute('type', 'password');
  await user.click(screen.getByRole('button', { name: 'Show password' }));
  await user.click(screen.getByRole('button', { name: 'Clear password' }));
  expect(password).toHaveValue('');
  expect(password).toHaveAttribute('type', 'password');
  expect(password).toHaveFocus();
  expect(fetcher).toHaveBeenCalledTimes(1);
});
it('keeps the three password change controls independent', async () => {
  const fetcher = show('/change-password', json(identity));
  const user = userEvent.setup();
  const current = await screen.findByLabelText('Current password', { exact: true });
  const next = screen.getByLabelText('New password', { exact: true });
  const confirmation = screen.getByLabelText('Confirm new password', { exact: true });
  await user.type(current, 'previous password');
  await user.type(next, 'new longer password');
  await user.type(confirmation, 'new longer password');
  await user.click(screen.getByRole('button', { name: 'Show new password' }));
  expect(next).toHaveAttribute('type', 'text');
  expect(current).toHaveAttribute('type', 'password');
  expect(confirmation).toHaveAttribute('type', 'password');
  await user.click(screen.getByRole('button', { name: 'Clear new password' }));
  expect(next).toHaveValue('');
  expect(current).toHaveValue('previous password');
  expect(confirmation).toHaveValue('new longer password');
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it('makes About EPMS available after authentication', async () => {
  show('/about', json(identity));
  expect(await screen.findByRole('heading', { name: 'About EPMS' })).toBeVisible();
  expect(screen.getByRole('heading', { name: 'Core Capabilities' })).toBeVisible();
  expect(screen.getByText('Designed and developed by James Stevens.')).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'Technology' })).not.toBeInTheDocument();
  expect(screen.queryByRole('heading', { name: 'Application Status' })).not.toBeInTheDocument();
  expect(screen.queryByRole('link', { name: 'GitHub Repository' })).not.toBeInTheDocument();
  expect(screen.queryByRole('link', { name: 'Developer Portfolio' })).not.toBeInTheDocument();
});

it('shows the permanent workspace without development diagnostics', async () => {
  const fetcher = show('/', json(identity));
  expect(await screen.findByRole('heading', { name: 'Your Workspace' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Check connection' })).not.toBeInTheDocument();
  expect(screen.queryByText('Business modules are not yet available in this interface.')).not.toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it('redirects anonymous About access to Sign In', async () => {
  show('/about', denied());
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.queryByRole('link', { name: 'About' })).not.toBeInTheDocument();
});
it('blocks About during mandatory password change', async () => {
  show('/about', json({ ...identity, mustChangePassword: true }));
  expect(await screen.findByRole('heading', { name: 'Change password' })).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'About EPMS' })).not.toBeInTheDocument();
});
it('clears visible password fields on mandatory mismatch even if new password is short', async () => {
  const f = show('/change-password', json({ ...identity, mustChangePassword: true }));
  const user = userEvent.setup();
  for (const [label, value] of [['Current password', 'previous password'], ['New password', 'short'], ['Confirm new password', 'different']]) {
    await user.type(await screen.findByLabelText(label, { exact: true }), value);
    await user.click(screen.getByRole('button', { name: `Show ${label.toLowerCase()}` }));
  }
  await user.click(screen.getByRole('button', { name: 'Change password' }));
  expect(screen.getByRole('alert')).toHaveTextContent('New passwords do not match.');
  for (const label of ['Current password', 'New password', 'Confirm new password']) {
    const field = screen.getByLabelText(label, { exact: true });
    expect(field).toHaveValue('');
    expect(field).toHaveAttribute('type', 'password');
  }
  expect(screen.getByLabelText('Current password')).toHaveFocus();
  expect(f).toHaveBeenCalledTimes(1);
});


it.each([false, true])('clears every password field when the server rejects password change (mandatory=%s)', async (mandatory) => {
  show('/change-password', json({ ...identity, mustChangePassword: mandatory }), csrf(), json({}, 400));
  const user = userEvent.setup();
  for (const [label, value] of [['Current password', 'incorrect password'], ['New password', 'new longer password'], ['Confirm new password', 'new longer password']]) {
    await user.type(await screen.findByLabelText(label, { exact: true }), value);
    await user.click(screen.getByRole('button', { name: `Show ${label.toLowerCase()}` }));
  }
  await user.click(screen.getByRole('button', { name: 'Change password' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Password change rejected.');
  for (const label of ['Current password', 'New password', 'Confirm new password']) {
    const field = screen.getByLabelText(label, { exact: true });
    expect(field).toHaveValue('');
    expect(field).toHaveAttribute('type', 'password');
  }
  await waitFor(() => expect(screen.getByLabelText('Current password')).toHaveFocus());
});
