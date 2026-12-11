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
  vi.stubGlobal('fetch', fetcher);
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
  await userEvent.click(screen.getByRole('link', { name: 'About' })); expect(screen.getByRole('heading', { name: 'About EPMS' })).toBeVisible();
});
it('protects anonymous workspace and logs in with fresh CSRF', async () => {
  const f = show('/', denied(), csrf(), json({ authenticated: true }), json(identity));
  await signIn(); expect(await screen.findByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible();
  expect(f.mock.calls.map(call => call[0])).toEqual(['/api/auth/me', '/api/auth/csrf', '/api/auth/login', '/api/auth/me']);
});
it('rejects invalid credentials', async () => { show('/', denied(), csrf(), denied()); await signIn(); expect(await screen.findByRole('alert')).toHaveTextContent('Invalid email or password.'); });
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
it('reports reachable authenticated backend', async () => { show('/', json(identity), csrf(), json(identity)); await userEvent.click(await screen.findByRole('button', { name: 'Check connection' })); expect(await screen.findByText('Backend reachable; authenticated session active.')).toBeVisible(); });
it('reports connection failure', async () => { const f = show('/', json(identity)); f.mockRejectedValue(new Error('offline')); await userEvent.click(await screen.findByRole('button', { name: 'Check connection' })); expect(await screen.findByRole('alert')).toHaveTextContent('Unable to verify backend connectivity.'); });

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
