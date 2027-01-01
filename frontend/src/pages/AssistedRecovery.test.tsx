import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { App } from '../app/App';

const json = (data: unknown) => new Response(JSON.stringify(data), { status: 200 });
function show(path: string, successfulLogin = false) {
  const calls = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/me') return Promise.resolve(new Response(null, { status: 401 }));
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled: true, assistedEnabled: true }));
    if (url === '/api/auth/recovery/request') return Promise.resolve(new Response(null, { status: init?.method === 'POST' ? 202 : 405 }));
    if (url === '/api/auth/logout') return Promise.resolve(new Response(null, { status: 204 }));
    if (url === '/api/auth/csrf') return Promise.resolve(json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }));
    if (url === '/api/auth/recovery/assisted/session') return Promise.resolve(json({ expiresAt: new Date(Date.now() + 300000).toISOString() }));
    if (url === '/api/auth/login') return Promise.resolve(successfulLogin
      ? json({ authenticated: false, recoveryRequired: true, expiresAt: new Date(Date.now() + 300000).toISOString() })
      : new Response(null, { status: 401 }));
    if (url === '/api/auth/recovery/assisted/change-password') return Promise.resolve(new Response(null, { status: 400 }));
    return Promise.resolve(new Response(null, { status: 404 }));
  });
  vi.stubGlobal('fetch', calls);
  render(<MemoryRouter initialEntries={[path]}><App /></MemoryRouter>);
  return calls;
}

it('clears a rejected password in the one sign-in form without a fallback', async () => {
  const calls = show('/login');
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Email address'), 'fixture@example.invalid');
  await user.type(screen.getByLabelText('Password'), 'A'.repeat(12));
  await user.click(screen.getByRole('button', { name: 'Sign in' }));
  expect(await screen.findByText('Invalid email or password.')).toBeVisible();
  expect(screen.getByLabelText('Password')).toHaveValue('');
  expect(screen.getByLabelText('Email address')).toHaveValue('fixture@example.invalid');
  await waitFor(() => expect(screen.getByLabelText('Password')).toHaveFocus());
  expect(calls.mock.calls.filter(([url]) => url === '/api/auth/login')).toHaveLength(1);
  expect(calls.mock.calls.some(([url]) => url.endsWith('/assisted/sign-in'))).toBe(false);
  expect(screen.queryByRole('radio')).not.toBeInTheDocument();
});

it('uses the server result to open only the restricted password change page', async () => {
  const calls = show('/login', true);
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Email address'), 'fixture@example.invalid');
  await user.type(screen.getByLabelText('Password'), 'A'.repeat(12));
  await user.click(screen.getByRole('button', { name: 'Sign in' }));
  expect(await screen.findByLabelText('New password', { exact: true })).toBeVisible();
  expect(calls.mock.calls.filter(([url]) => url === '/api/auth/login')).toHaveLength(1);
  expect(calls.mock.calls.some(([url]) => url.endsWith('/assisted/sign-in'))).toBe(false);
});

it('does not send mismatched permanent passwords and clears both fields', async () => {
  const calls = show('/recovery-password-change');
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('New password', { exact: true }), 'Disposable password one');
  await user.type(screen.getByLabelText('Confirm new password'), 'Disposable password two');
  await user.click(screen.getByRole('button', { name: 'Change Password' }));
  expect(await screen.findByText(/Enter matching passwords/)).toBeVisible();
  expect(screen.getByLabelText('New password', { exact: true })).toHaveValue('');
  expect(screen.getByLabelText('Confirm new password')).toHaveValue('');
  expect(calls.mock.calls.some(([url]) => url.endsWith('/assisted/change-password'))).toBe(false);
});

it('shows recovery methods on separate rows and switches to assisted instructions', async () => {
  show('/forgot-password');
  const user = userEvent.setup();
  const email = await screen.findByRole('radio', { name: 'Email Password Recovery' });
  const assisted = screen.getByRole('radio', { name: 'Assisted Account Recovery' });
  expect(email.closest('div')).not.toBe(assisted.closest('div'));
  expect(email.closest('div')?.parentElement).toBe(assisted.closest('div')?.parentElement);
  expect(email).toBeChecked();
  expect(screen.getByText(/Have your registered email inbox open/)).toBeVisible();
  await user.click(assisted);
  expect(assisted).toBeChecked();
  expect(screen.queryByText(/Have your registered email inbox open/)).not.toBeInTheDocument();
  expect(screen.getByText(/No password reset link is needed/)).toBeVisible();
  expect(screen.getByRole('button', { name: 'Request Assisted Recovery' })).toBeVisible();
  await user.click(email);
  expect(screen.getByRole('button', { name: 'Send Password Reset Link' })).toBeVisible();
});

it('sends an ordinary email recovery request without the assisted flag', async () => {
  const calls = show('/forgot-password');
  const user = userEvent.setup();
  await user.click(await screen.findByRole('radio', { name: 'Email Password Recovery' }));
  await user.type(screen.getByLabelText('Email address'), 'ordinary@example.invalid');
  await user.click(screen.getByRole('button', { name: 'Send Password Reset Link' }));
  expect(await screen.findByText(/If an eligible account exists, instructions will be sent/)).toBeVisible();
  const requests = calls.mock.calls.filter(([url]) => url === '/api/auth/recovery/request');
  expect(requests).toHaveLength(1);
  expect(requests[0]?.[1]?.method).toBe('POST');
  expect(JSON.parse(String(requests[0]?.[1]?.body))).toEqual({ email: 'ordinary@example.invalid' });
});

it('centers the restricted form actions and Cancel Recovery logs out without changing the password', async () => {
  const calls = show('/recovery-password-change');
  const user = userEvent.setup();
  const change = await screen.findByRole('button', { name: 'Change Password' });
  const cancel = screen.getByRole('button', { name: 'Cancel Recovery' });
  expect(change.parentElement).toHaveClass('restricted-password-actions');
  expect(cancel.parentElement).toBe(change.parentElement);
  expect(cancel).toHaveAttribute('type', 'button');
  expect(screen.getByRole('heading', { name: 'Establish Permanent Password' }).closest('section')).toHaveClass('restricted-password-panel');
  await user.click(cancel);
  expect(await screen.findByLabelText('Email address')).toBeVisible();
  expect(calls.mock.calls.filter(([url]) => url === '/api/auth/logout')).toHaveLength(1);
  expect(calls.mock.calls.some(([url]) => url.endsWith('/assisted/change-password'))).toBe(false);
});


it('expands only the selected request within its own approval stage and clears credentials when switching', async () => {
  const deadline = new Date(Date.now() + 600000).toISOString();
  const first = { requestId: '00000000-0000-4000-8000-000000000001', targetEmail: 'first@example.invalid', stage: 'FIRST',
    approvalDeadline: deadline, targetName: 'First Member', targetRoles: 'Member', department: null, firstOfficerName: null, firstOfficerRoles: null };
  const second = { ...first, requestId: '00000000-0000-4000-8000-000000000002', targetEmail: 'second@example.invalid',
    stage: 'SECOND', targetName: 'Second Member', firstOfficerName: 'First Officer', firstOfficerRoles: 'Cybersecurity' };
  const identity = { userId: 'officer', email: 'officer@example.invalid', firstName: 'Test', lastName: 'Officer', mustChangePassword: false };
  const calls = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/me') return Promise.resolve(json(identity));
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled: true, assistedEnabled: true }));
    if (url === '/api/auth/recovery/assisted/capability') return Promise.resolve(json({ canAssist: true }));
    if (url === '/api/auth/recovery/assisted/queue') return Promise.resolve(json([first, second]));
    if (url === '/api/auth/csrf') return Promise.resolve(json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }));
    if (url === `/api/auth/recovery/assisted/queue/${second.requestId}/approve`) {
      return Promise.resolve(new Response(null, { status: init?.method === 'POST' ? 409 : 405 }));
    }
    if (url === '/api/organization') return Promise.resolve(json({ name: 'Acme Enterprises' }));
    if (url === '/api/settings/appearance') return Promise.resolve(json({ theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 }));
    if (url === '/api/branding/display') return Promise.resolve(json({ hasLogo: false, logoId: null, organizationName: 'Acme Enterprises', applicationName: 'Enterprise Project Management System' }));
    if (url === '/api/organization/branding') return Promise.resolve(json({ hasLogo: false, logoId: null, canManageLogo: false, status: 'NONE' }));
    return Promise.resolve(new Response(null, { status: 404 }));
  });
  vi.stubGlobal('fetch', calls);
  render(<MemoryRouter initialEntries={['/account-recovery']}><App /></MemoryRouter>);
  const user = userEvent.setup();
  const firstGroup = within(await screen.findByRole('region', { name: 'Awaiting First Approval' }));
  const secondGroup = within(screen.getByRole('region', { name: 'Awaiting Independent Second Approval' }));
  const firstReview = await firstGroup.findByRole('button', { name: 'Review Recovery Request' });
  const secondReview = await secondGroup.findByRole('button', { name: 'Review Recovery Request' });
  expect(firstReview).toHaveAttribute('aria-expanded', 'false');
  await user.click(firstReview);
  expect(firstGroup.getByRole('heading', { name: 'Review First Approval' })).toBeVisible();
  expect(secondGroup.queryByRole('heading', { name: 'Review First Approval' })).not.toBeInTheDocument();
  expect(firstGroup.getByRole('button', { name: 'Close Review' })).toHaveAttribute('aria-expanded', 'true');
  await user.type(firstGroup.getByLabelText('Confirm your own EPMS password'), 'disposable officer password');
  await user.click(secondReview);
  expect(firstGroup.queryByLabelText('Confirm your own EPMS password')).not.toBeInTheDocument();
  expect(secondGroup.getByRole('heading', { name: 'Review Second Approval' })).toBeVisible();
  const password = secondGroup.getByLabelText('Confirm your own EPMS password');
  expect(password).toHaveValue('');
  await user.click(secondGroup.getByRole('checkbox'));
  await user.type(password, 'disposable officer password');
  await user.click(secondGroup.getByRole('button', { name: 'Approve and Issue Temporary Password' }));
  expect(await screen.findByText(/Approval was not confirmed/)).toBeVisible();
  expect(secondGroup.getByLabelText('Confirm your own EPMS password')).toHaveValue('');
  const approvals = calls.mock.calls.filter(([url]) => url.endsWith('/approve'));
  expect(approvals).toHaveLength(1);
  expect(approvals[0]?.[0]).toContain(second.requestId);
  expect(JSON.parse(String(approvals[0]?.[1]?.body))).toEqual({ stage: 'SECOND', officerPassword: 'disposable officer password', identityVerified: true });
  await user.click(secondGroup.getByRole('button', { name: 'Cancel Review' }));
  expect(secondGroup.queryByLabelText('Confirm your own EPMS password')).not.toBeInTheDocument();
});
