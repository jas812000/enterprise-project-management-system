import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { afterEach, expect, it, vi } from 'vitest';
import { App } from '../app/App';

const json = (data: unknown) => new Response(JSON.stringify(data), { status: 200 });
const fixtureToken = 'A'.repeat(43);
function show(path: string, enabled = true, completeStatus = 204, assistedEnabled = false) {
  const calls = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/me') return Promise.resolve(new Response(null, { status: 401 }));
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled, assistedEnabled }));
    if (url === '/api/auth/csrf') return Promise.resolve(json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }));
    if (url === '/api/auth/recovery/request' && init?.method === 'POST') return Promise.resolve(new Response(null, { status: 202 }));
    if (url === '/api/auth/recovery/complete' && init?.method === 'POST') return Promise.resolve(new Response(null, { status: completeStatus }));
    return Promise.resolve(new Response(null, { status: 404 }));
  });
  vi.stubGlobal('fetch', calls);
  render(<MemoryRouter initialEntries={[path]}><App /></MemoryRouter>);
  return calls;
}
afterEach(() => { window.history.replaceState(null, '', '/'); });

it('shows Forgot Password only when the server enables recovery and uses a generic confirmation', async () => {
  const calls = show('/login');
  const user = userEvent.setup();
  await user.click(await screen.findByRole('link', { name: 'Forgot Password?' }));
  await user.type(await screen.findByLabelText('Email address'), 'fixture@example.invalid');
  await user.click(screen.getByRole('button', { name: 'Send Password Reset Link' }));
  expect(await screen.findByText(/If an eligible account exists/)).toBeVisible();
  expect(calls.mock.calls.some(([url]) => url === '/api/auth/csrf')).toBe(true);
  expect(calls.mock.calls.some(([url]) => url === '/api/auth/recovery/request')).toBe(true);
});
it('keeps recovery unavailable when the server disables it', async () => {
  const calls = show('/forgot-password', false);
  expect(await screen.findByText(/Password recovery is currently unavailable/)).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Send Password Reset Link' })).not.toBeInTheDocument();
  expect(calls.mock.calls.some(([url]) => url === '/api/auth/recovery/request')).toBe(false);
});
it('removes reset token from the fragment, clears mismatched passwords and submits only matching passwords', async () => {
  window.history.replaceState(null, '', `/reset-password#token=${fixtureToken}`);
  const calls = show('/reset-password');
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('New password', { exact: true }), 'fixture password one');
  await user.type(screen.getByLabelText('Confirm new password'), 'fixture password two');
  await user.click(screen.getByRole('button', { name: 'Show new password' }));
  await user.click(screen.getByRole('button', { name: 'Reset Password' }));
  expect(screen.getByRole('alert')).toHaveTextContent('New passwords do not match.');
  expect(screen.getByLabelText('New password', { exact: true })).toHaveValue('');
  expect(screen.getByLabelText('New password', { exact: true })).toHaveAttribute('type', 'password');
  expect(screen.getByLabelText('Confirm new password')).toHaveValue('');
  expect(window.location.hash).toBe('');
  expect(calls.mock.calls.some(([url]) => url === '/api/auth/recovery/complete')).toBe(false);
  await user.type(screen.getByLabelText('New password', { exact: true }), 'fixture password one');
  await user.type(screen.getByLabelText('Confirm new password'), 'fixture password one');
  await user.click(screen.getByRole('button', { name: 'Reset Password' }));
  expect(await screen.findByText(/Password successfully reset/)).toBeVisible();
  await waitFor(() => expect(calls.mock.calls.some(([url]) => url === '/api/auth/recovery/complete')).toBe(true));
});


it('clears and hides both reset passwords after server rejection', async () => {
  window.history.replaceState(null, '', `/reset-password#token=${fixtureToken}`);
  show('/reset-password', true, 400);
  const user = userEvent.setup();
  for (const label of ['New password', 'Confirm new password']) {
    await user.type(await screen.findByLabelText(label, { exact: true }), 'fixture long password');
    await user.click(screen.getByRole('button', { name: `Show ${label.toLowerCase()}` }));
  }
  await user.click(screen.getByRole('button', { name: 'Reset Password' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Password reset rejected.');
  for (const label of ['New password', 'Confirm new password']) {
    expect(screen.getByLabelText(label, { exact: true })).toHaveValue('');
    expect(screen.getByLabelText(label, { exact: true })).toHaveAttribute('type', 'password');
  }
  await waitFor(() => expect(screen.getByLabelText('New password', { exact: true })).toHaveFocus());
});

const assistancePath = '/api/auth/recovery/administration';
const caseReference = '019b1234-5678-7890-abcd-123456789abc';
const targetEmail = 'employee@example.invalid';
function showOfficer(canApprove: boolean, startStatus = 201, path = '/settings', reviewStatus = 200) {
  const calls = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/me') return Promise.resolve(json({ userId: 'officer', email: 'officer@example.invalid', firstName: 'Recovery', lastName: 'Officer', mustChangePassword: false }));
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled: true }));
    if (url === '/api/auth/csrf') return Promise.resolve(json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }));
    if (url === '/api/settings/session' || url === '/api/settings/session/activity') return Promise.resolve(json({ administrator:false,minutes:30,started:1,last:1,now:1 }));
    if (url === '/api/settings/appearance') return Promise.resolve(json({ theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 }));
    if (url === assistancePath) return Promise.resolve(json({ canAssist: true }));
    if (url === `${assistancePath}/cases` && init?.method !== 'POST') return Promise.resolve(json([{ caseId: caseReference, targetEmail, mode: 'ADMIN_ASSISTED', expiresAt: '2099-01-01T00:00:00Z', approved: false, canApprove }]));
    if (url === `${assistancePath}/cases` && init?.method === 'POST') return Promise.resolve(new Response(JSON.stringify({ caseId: caseReference }), { status: startStatus }));
    if (url === `${assistancePath}/cases/${caseReference}`) return Promise.resolve(reviewStatus === 200 ? json({ caseId: caseReference, targetEmail, mode: 'ADMIN_ASSISTED', expiresAt: '2099-01-01T00:00:00Z', approved: false, canApprove }) : new Response(null, { status: reviewStatus }));
    if (url === `${assistancePath}/cases/${caseReference}/approve` && init?.method === 'POST') return Promise.resolve(new Response(null, { status: 204 }));
    return Promise.resolve(new Response(null, { status: 404 }));
  });
  vi.stubGlobal('fetch', calls);
  render(<MemoryRouter initialEntries={[path]}><App /></MemoryRouter>);
  return calls;
}

it('distinguishes the generated case reference from the verification ticket and prevents initiator approval', async () => {
  const calls = showOfficer(false);
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Account Email Address'), targetEmail);
  await user.type(screen.getByLabelText('Verification Reference', { exact: true }), 'SEC-2026-001');
  await user.click(screen.getByRole('checkbox', { name: "I independently verified the account owner's identity." }));
  await user.click(screen.getByRole('button', { name: 'Create Recovery Case' }));
  expect(await screen.findByLabelText('Generated Recovery Case Reference')).toHaveValue(caseReference);
  const link = `${window.location.origin}/settings#recovery-case=${caseReference}`;
  expect(screen.getByLabelText('Review Link', { exact: true })).toHaveValue(link);
  await user.click(screen.getByRole('button', { name: 'Copy Review Link' }));
  expect(await screen.findByText(/Review link copied/)).toBeVisible();
  expect(await navigator.clipboard.readText()).toBe(link);
  expect(screen.getByLabelText('Recovery Case Reference', { exact: true })).toHaveValue(caseReference);
  expect(calls.mock.calls.some(([url]) => url === `${assistancePath}/cases`)).toBe(true);
  await user.click(screen.getByRole('button', { name: 'Review Recovery Case' }));
  expect(await screen.findByText(/Approval is unavailable for this account or case/)).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Approve Recovery' })).not.toBeInTheDocument();
});

it('provides actionable case-creation guidance without disclosing account eligibility', async () => {
  showOfficer(false, 409);
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Account Email Address'), targetEmail);
  await user.type(screen.getByLabelText('Verification Reference', { exact: true }), 'SEC-2026-002');
  await user.click(screen.getByRole('checkbox', { name: "I independently verified the account owner's identity." }));
  await user.click(screen.getByRole('button', { name: 'Create Recovery Case' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Recovery case could not be created.');
  expect(screen.getByLabelText('Account Email Address')).toHaveValue(targetEmail);
});

it('lets a second authorized officer review and submit independent verification', async () => {
  const calls = showOfficer(true);
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Recovery Case Reference', { exact: true }), caseReference);
  await user.click(screen.getByRole('button', { name: 'Review Recovery Case' }));
  await user.type(await screen.findByLabelText('Independent Verification Reference'), 'SEC-2026-001-REVIEW');
  await user.click(screen.getByRole('checkbox', { name: /I independently verified the account owner's identity and authorize this recovery/ }));
  await user.click(screen.getByRole('button', { name: 'Approve Recovery' }));
  expect(await screen.findByText(/Approved. A five-minute reset link/)).toBeVisible();
  expect(calls.mock.calls.some(([url, init]) => url === `${assistancePath}/cases/${caseReference}/approve` && JSON.parse(String(init?.body)).verificationReference === 'SEC-2026-001-REVIEW')).toBe(true);
});


it('prefills a recovery handoff link without sending a review or approval until the officer acts', async () => {
  const calls = showOfficer(true, 201, `/settings#recovery-case=${caseReference}`);
  const user = userEvent.setup();
  expect(await screen.findByLabelText('Recovery Case Reference', { exact: true })).toHaveValue(caseReference);
  expect(calls.mock.calls.some(([url]) => url === `${assistancePath}/cases/${caseReference}`)).toBe(false);
  expect(screen.queryByRole('button', { name: 'Approve Recovery' })).not.toBeInTheDocument();
  await user.click(screen.getByRole('button', { name: 'Review Recovery Case' }));
  expect(await screen.findByLabelText('Independent Verification Reference')).toBeVisible();
  expect(calls.mock.calls.some(([url]) => url === `${assistancePath}/cases/${caseReference}/approve`)).toBe(false);
});

it('rejects verification tickets locally and explains unavailable case references', async () => {
  const calls = showOfficer(true, 201, '/settings', 404);
  const user = userEvent.setup();
  const field = await screen.findByLabelText('Recovery Case Reference', { exact: true });
  await user.type(field, 'SEC-2026-001');
  await user.click(screen.getByRole('button', { name: 'Review Recovery Case' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Enter a complete EPMS recovery case reference');
  expect(calls.mock.calls.some(([url]) => url.startsWith(`${assistancePath}/cases/`))).toBe(false);
  await user.clear(field);
  await user.type(field, caseReference);
  await user.click(screen.getByRole('button', { name: 'Review Recovery Case' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Do not use the Reference in a security notification email');
  expect(screen.queryByRole('button', { name: 'Approve Recovery' })).not.toBeInTheDocument();
});

it('reviews a pending case without manually entering a reference', async () => {
  const calls = showOfficer(true);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Refresh Pending Cases' }));
  await user.click(await screen.findByRole('button', { name: 'Review Pending Case' }));
  expect(await screen.findByLabelText('Independent Verification Reference')).toBeVisible();
  expect(calls.mock.calls.some(([url]) => url === `${assistancePath}/cases/${caseReference}/approve`)).toBe(false);
});


it('submits an assisted request without exposing account eligibility', async () => {
  const calls = show('/forgot-password', true, 204, true);
  const user = userEvent.setup();
  await user.click(await screen.findByRole('radio', { name: 'Assisted Account Recovery' }));
  await user.type(screen.getByLabelText('Email address'), 'fixture@example.invalid');
  await user.click(screen.getByRole('button', { name: 'Request Assisted Recovery' }));
  expect(await screen.findByText(/If an eligible account exists/)).toBeVisible();
  const call = calls.mock.calls.find(([url]) => url === '/api/auth/recovery/request');
  expect(JSON.parse(String(call?.[1]?.body))).toEqual({ email: 'fixture@example.invalid', assisted: true });
});

it('shows a two-line success message for five seconds before replacing the reset page with sign-in', async () => {
  window.history.replaceState(null, '', `/reset-password#token=${fixtureToken}`);
  show('/reset-password');
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('New password', { exact: true }), 'fixture long password');
  await user.type(screen.getByLabelText('Confirm new password'), 'fixture long password');
  vi.useFakeTimers();
  try {
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Reset Password' })); });
    const message = screen.getByText(/Password successfully reset/);
    expect(message).toHaveClass('auth-notice-lines');
    expect(message.textContent).toBe('Password successfully reset.\nSign in using your new password.');
    expect(message.closest('[role="status"]')).toHaveAttribute('data-tone', 'success');
    await act(async () => { await vi.advanceTimersByTimeAsync(4999); });
    expect(screen.getByRole('heading', { name: 'Reset Password' })).toBeVisible();
    await act(async () => { await vi.advanceTimersByTimeAsync(1); });
    expect(screen.getByRole('heading', { name: 'Sign in' })).toBeVisible();
    expect(screen.queryByText(/Password successfully reset/)).not.toBeInTheDocument();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    expect(window.location.hash).toBe('');
  } finally {
    vi.useRealTimers();
  }
});
