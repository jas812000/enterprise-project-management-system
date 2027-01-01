import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, useNavigate } from 'react-router';
import { expect, it, vi } from 'vitest';
import { App } from './App';
import { request } from '../api/client';
import type { SecurityPosition } from '../api/employees';
import { Field } from '../components/ui';
const identity = { userId: 'u', email: 'user@example.test', firstName: 'Test', lastName: 'User', mustChangePassword: false };
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status });
const csrf = () => json({ token: 'test', headerName: 'X-CSRF-TOKEN', parameterName: '_csrf' });
const denied = () => new Response(null, { status: 401 });
function show(path = '/', ...responses: Response[]) {
  return showWithDirectory(false, path, ...responses);
}
type SecurityProfile = { activeSecurityPosition: SecurityPosition | null; restrictionClearance: boolean; jobCode?: string; assistantProject?: boolean; messageStatus?: number; applicationName?: string };
function showWithDirectory(allowed: boolean, path: string, ...responses: Response[]) {
  return showWithWorkspace(allowed, null, path, ...responses);
}
function showWithWorkspace(allowed: boolean, security: SecurityProfile | null, path: string, ...responses: Response[]) {
  const fetcher = vi.fn(); responses.forEach(response => fetcher.mockResolvedValueOnce(response));
  // Background workspace reads must not consume authentication or business API responses.
  vi.stubGlobal('fetch', vi.fn((url: string, init?: RequestInit) => {
    if (url.startsWith('/api/project-portfolio/dashboard?')) return Promise.resolve(json({
      asOf:'2027-01-01',projects:[],totalProjects:0,taskProjects:0,myTasks:[],reviewTasks:[],calendar:[],unread:0
    }));
    if (url.startsWith('/api/teams/directory?')) return Promise.resolve(json({total:1,active:1,inactive:0,matchingTotal:1,teams:[{teamId:'delivery',name:'PAD Delivery',lifecycleStatus:'ACTIVE',memberCount:2}]}));
    if (url.startsWith('/api/projects/assistant-projects?')) return Promise.resolve(json(security?.assistantProject?{total:1,projects:[{projectId:'11111111-1111-1111-1111-111111111111',name:'Assigned Alpha',status:'IN_PROGRESS',startDate:null,endDate:null}],statusCounts:{IN_PROGRESS:1}}:{ total: 0, projects: [] }));
    if (security?.assistantProject && url.endsWith('/assistant-project')) return Promise.resolve(json({projectId:'11111111-1111-1111-1111-111111111111',name:'Assigned Alpha',setupStatus:'FINALIZED',lifecycleStatus:'IN_PROGRESS',description:'Assigned scope only',startDate:null,endDate:null,taskCompletion:20}));
    if (url === '/api/employees/cybersecurity-dashboard') {
      const manager = security?.activeSecurityPosition === 'CYBERSECURITY_MANAGER';
      const canRestrict = manager || security?.restrictionClearance;
      return Promise.resolve(json({cyberEmployees:2, activeCyberAccounts:2, inactiveCyberAccounts:0,
        cyberManagers:1, cyberSpecialists:1, awaitingAppointment:0, restrictedAccounts:canRestrict?0:null, restrictedCyberAccounts:canRestrict?0:null,
        clearedSpecialists:manager?0:null, unclearedSpecialists:manager?1:null,
        people:{cyberEmployees:['Blair Securitymanager','Sage Securityspecialist'],
          activeCyberAccounts:['Blair Securitymanager','Sage Securityspecialist'], inactiveCyberAccounts:[],
          cyberManagers:['Blair Securitymanager'], cyberSpecialists:['Sage Securityspecialist'], awaitingAppointment:[],
          restrictedAccounts:canRestrict?[]:null, restrictedCyberAccounts:canRestrict?[]:null, clearedSpecialists:manager?[]:null,
          unclearedSpecialists:manager?['Sage Securityspecialist']:null}}));
    }
    if (url === '/api/employees/me') {
      return Promise.resolve(security === null ? json({}, 403) : json({
        ...identity, employeeNumber: null, departmentId: null, departmentName: null,
        supervisorUserId: null, supervisorName: null, active: true, archived: false, version: 0,
        ...security,
      }));
    }
    if (url === '/api/employees?search=&offset=0&limit=1') {
      return Promise.resolve(allowed ? json({ matchingTotal: 0, employees: [] }) : json({}, 403));
    }
    if (url.startsWith('/api/employees/') && url.endsWith('/identity')) return Promise.resolve(json({ version: 0, middleName: null, dateOfBirth: null, photo: null }));
    if (url.startsWith('/api/employees/action-inbox?')) return Promise.resolve(json({ total: 0, items: [] }));
    if (url.startsWith('/api/employees/correction-inbox?')) return Promise.resolve(json({ total: 0, items: [] }));
    if (url.startsWith('/api/organization/critical-notifications?')) return Promise.resolve(json({ total: 0, items: [] }));
    if (url === '/api/auth/recovery/status') return Promise.resolve(json({ enabled: false }));
    if (url === '/api/organization' && path !== '/organization') return Promise.resolve(json({ name: 'Acme Enterprises' }));
    if (url === '/api/settings/session') return Promise.resolve(json({ administrator:false,minutes:30,started:1,last:1,now:1 }));
    if (url === '/api/messages/unread') return Promise.resolve(json({ unreadCount: 0 }, security?.messageStatus ?? 200));
    if (url === '/api/messages/page?box=INBOX&limit=20&offset=0') return Promise.resolve(json([]));
    if (url === '/api/project-notifications/unread') return Promise.resolve(json({ unread: 0 }));
    if (url === '/api/settings/appearance') return Promise.resolve(json({ theme: 'SYSTEM', density: 'COMFORTABLE', sidebar: 'EXPANDED', version: 0 }));
    if (url === '/api/branding/display') return Promise.resolve(json({ hasLogo: true, logoId: 'published', organizationName: 'Acme Enterprises', applicationName: security?.applicationName || 'Enterprise Project Management System' }));
    if (url === '/api/organization/branding') return Promise.resolve(json({ hasLogo: false, logoId: null, canManageLogo: false, status: 'NONE', applicationName: security?.applicationName }));
    return fetcher(url, init);
  }));
  render(<MemoryRouter initialEntries={[path]}>{security?.assistantProject && <AssistantHistoryControls/>}<App /></MemoryRouter>);
  return fetcher;
}
async function signIn(password = 'example password') {
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText('Email address'), identity.email);
  await user.type(screen.getByLabelText('Password', { exact: true }), password);
  await user.click(screen.getByRole('button', { name: 'Sign in' }));
}
it('restores identity and navigates', async () => {
  show('/', json(identity)); expect(await screen.findByRole('heading', { name: 'Dashboard' })).toBeVisible();
  expect(await screen.findByRole('heading', { name: 'Acme Enterprises' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Collapse Sidebar' })).toHaveAttribute('aria-expanded', 'true');
  await userEvent.click(screen.getByRole('link', { name: 'About' })); expect(screen.getByRole('heading', { name: 'About EPMS' })).toBeVisible();
});
it('protects anonymous workspace and logs in with fresh CSRF', async () => {
  const f = show('/', denied(), csrf(), json({ authenticated: true }), json(identity));
  await signIn(); expect(await screen.findByRole('heading', { name: 'Dashboard' })).toBeVisible();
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
  expect(screen.queryByRole('link', { name: 'Dashboard' })).not.toBeInTheDocument();
  await user.type(screen.getByLabelText('New password', { exact: true }), 'new longer password');
  await user.type(screen.getByLabelText('Confirm new password'), 'new longer password');
  await user.click(screen.getByRole('button', { name: 'Change password' }));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.getByText('Password changed. Sign in with your new password.')).toBeVisible();
  expect(f.mock.calls[2][0]).toBe('/api/auth/change-password');
  expect(screen.queryByRole('link', { name: 'Dashboard' })).not.toBeInTheDocument();
  await signIn('new longer password');
  expect(await screen.findByRole('heading', { name: 'Dashboard' })).toBeVisible();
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
  await userEvent.click(await screen.findByRole('button', { name: 'Account menu' }));
  await userEvent.click(screen.getByRole('button', { name: 'Sign out' }));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
});
it('handles expired session signal', async () => {
  show('/', json(identity)); await screen.findByRole('heading', { name: 'Dashboard' });
  window.dispatchEvent(new Event('epms:session-expired'));
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
});
it('keeps authenticated access-denied state separate', async () => { show('/access-denied', json(identity)); expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible(); expect(screen.getByRole('button', { name: 'Account menu' })).toBeVisible(); });
it('fails closed on unavailable session and retries', async () => {
  const f = show('/', json({}, 503), denied()); expect(await screen.findByRole('alert')).toHaveTextContent('Unable to verify your session.');
  await userEvent.click(screen.getByRole('button', { name: 'Try again' })); expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible(); expect(f).toHaveBeenCalledTimes(2);
});
it('provides a not found route', async () => { show('/unknown', denied()); expect(screen.getByRole('heading', { name: 'Page not found' })).toBeVisible(); await waitFor(() => expect(screen.getByRole('link', { name: 'Sign in' })).toBeVisible()); });
it('provides an accessible field label', () => { render(<Field id="example" label="Example" />); expect(screen.getByRole('textbox', { name: 'Example' })).toBeVisible(); });

it('clears protected content on an actual business API 401', async () => {
  show('/', json(identity), denied());
  await screen.findByRole('heading', { name: 'Dashboard' });
  await act(async () => { await expect(request('/api/projects')).rejects.toMatchObject({ status: 401 }); });
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'Dashboard' })).not.toBeInTheDocument();
});
it('preserves the authenticated workspace on an actual business API 403', async () => {
  show('/', json(identity), json({}, 403));
  await screen.findByRole('heading', { name: 'Dashboard' });
  await act(async () => { await expect(request('/api/projects')).rejects.toMatchObject({ status: 403 }); });
  expect(screen.getByRole('heading', { name: 'Dashboard' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Account menu' })).toBeVisible();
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
  expect(await screen.findByRole('heading', { name: 'Dashboard' })).toBeVisible();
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

it('keeps the sidebar collapse control and opens the authenticated profile from the header', async () => {
  show('/', json(identity));
  const user = userEvent.setup();
  const menu = await screen.findByRole('button', { name: 'Account menu' });
  expect(menu).toHaveTextContent('Test User');
  expect(screen.getByRole('button', { name: 'Collapse Sidebar' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Sign out' })).not.toBeInTheDocument();
  await user.click(menu);
  expect(menu).toHaveAttribute('aria-expanded', 'true');
  await user.click(screen.getByRole('link', { name: 'My Profile' }));
  expect(await screen.findByRole('heading', { name: 'My Profile' })).toBeVisible();
  expect(screen.getByText(identity.email)).toBeVisible();
  expect(menu).toHaveAttribute('aria-expanded', 'false');
  expect(screen.getByRole('link', { name: 'Change Password' })).toBeVisible();
});
it('keeps the profile behind session authentication', async () => {
  show('/profile', denied());
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'My Profile' })).not.toBeInTheDocument();
});

it('shows Employees navigation when the protected directory authorizes access', async () => {
  showWithDirectory(true, '/', json(identity));
  expect(await screen.findByRole('link', { name: 'Employees' })).toHaveAttribute('href', '/employees');
});
it('keeps Employees navigation hidden when the protected directory denies access', async () => {
  show('/', json(identity));
  expect(await screen.findByRole('heading', { name: 'Dashboard' })).toBeVisible();
  await waitFor(() => expect(screen.queryByRole('link', { name: 'Employees' })).not.toBeInTheDocument());
});

it('offers the protected notification destination in the signed-in header', async () => {
  show('/', json(identity));
  expect(await within(await screen.findByRole('navigation', { name: 'Main navigation' })).findByRole('link', { name: 'Notifications' })).toHaveAttribute('href', '/notifications');
});


type SecurityNavigationCase = {
  label: string; profile: SecurityProfile | null; restrictions: boolean; audit: boolean;
};
const securityNavigationCases: SecurityNavigationCase[] = [
  { label: 'Cybersecurity Manager', profile: { activeSecurityPosition: 'CYBERSECURITY_MANAGER', restrictionClearance: false }, restrictions: true, audit: false },
  { label: 'cleared Cybersecurity Analyst', profile: { activeSecurityPosition: 'CYBERSECURITY_ANALYST', restrictionClearance: true }, restrictions: true, audit: false },
  { label: 'uncleared Cybersecurity Analyst', profile: { activeSecurityPosition: 'CYBERSECURITY_ANALYST', restrictionClearance: false }, restrictions: false, audit: false },
  { label: 'Auditor', profile: { activeSecurityPosition: 'AUDITOR', restrictionClearance: false }, restrictions: false, audit: true },
  { label: 'unassigned employee', profile: { activeSecurityPosition: null, restrictionClearance: false }, restrictions: false, audit: false },
  { label: 'denied self-profile read', profile: null, restrictions: false, audit: false },
];
it.each(securityNavigationCases)('enforces security navigation for $label', async ({ profile, restrictions, audit }) => {
  await act(async () => { showWithWorkspace(false, profile, '/', json(identity)); });
  const nav = within(await screen.findByRole('navigation', { name: 'Main navigation' }));
  expect(vi.mocked(fetch)).toHaveBeenCalledWith('/api/employees/me', expect.objectContaining({ method: 'GET' }));
  const cyber = profile?.activeSecurityPosition === 'CYBERSECURITY_MANAGER' || profile?.activeSecurityPosition === 'CYBERSECURITY_ANALYST';
  if (cyber) {
    expect(await screen.findByRole('heading', {name:'Cybersecurity Dashboard'})).toBeVisible();
    expect(await screen.findByText('Active Cybersecurity Accounts')).toBeVisible();
    const overview = screen.getByRole('heading', {name:'Overview'});
    const workspace = screen.getByRole('heading', {name:'Security Workspace'});
    expect(overview.compareDocumentPosition(workspace) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(overview.closest('section')).toHaveClass('security-overview');
    expect(workspace.closest('section')).toHaveClass('security-dashboard-workspace');
    expect(overview.parentElement).toHaveClass('dashboard-section-actions');
    const managerTile = screen.getByRole('button',{name:/Cybersecurity Managers/});
    expect(screen.queryByText('Blair Securitymanager')).not.toBeInTheDocument();
    await userEvent.click(managerTile);
    expect(within(screen.getByRole('region',{name:'Cybersecurity Managers — Employees'})).getByText('Blair Securitymanager')).toBeVisible();
    const detail = screen.getByRole('region',{name:'Cybersecurity Managers — Employees'});
    expect(within(detail).getByRole('heading').parentElement).toHaveClass('dashboard-section-actions');
    await userEvent.click(within(detail).getByRole('button',{name:'Close'}));
    expect(screen.queryByRole('region',{name:'Cybersecurity Managers — Employees'})).not.toBeInTheDocument();
    expect(screen.getByLabelText('Cybersecurity Account Status')).toBeVisible();
    if (profile?.activeSecurityPosition === 'CYBERSECURITY_MANAGER') {
      expect(screen.getByLabelText('Active Specialist Clearance')).toBeVisible();
      expect(screen.getByRole('button',{name:/Restricted Cybersecurity Accounts/})).toBeVisible();
    } else expect(screen.queryByLabelText('Active Specialist Clearance')).not.toBeInTheDocument();
    if (!restrictions) expect(screen.queryByText('Restricted Accounts')).not.toBeInTheDocument();
    if (profile?.activeSecurityPosition !== 'CYBERSECURITY_MANAGER') {
      expect(screen.queryByText('Active Specialists Without Clearance')).not.toBeInTheDocument();
    }
    await userEvent.setup().click(await nav.findByRole('link', { name: 'Cybersecurity' }));
    expect(await screen.findByRole('heading', { name: 'Cybersecurity Dashboard' })).toBeVisible();
    if (restrictions) expect(await screen.findByRole('link', { name: 'Security Restrictions' })).toHaveAttribute('href', '/security-restrictions');
    else {
      expect(await screen.findByText(/Restriction authority has not been granted/)).toBeVisible();
      expect(screen.queryByRole('link', { name: 'Security Restrictions' })).not.toBeInTheDocument();
    }
  } else expect(nav.queryByRole('link', { name: 'Cybersecurity' })).not.toBeInTheDocument();
  if (audit) expect(await nav.findByRole('link', { name: 'Security Audit' })).toHaveAttribute('href', '/security-audit');
  else expect(nav.queryByRole('link', { name: 'Security Audit' })).not.toBeInTheDocument();
});
it('does not load security navigation before session authentication', async () => {
  show('/', denied());
  expect(await screen.findByRole('heading', { name: 'Sign in' })).toBeVisible();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/employees/me', expect.anything());
});
it('does not load security navigation during mandatory password change', async () => {
  show('/', json({ ...identity, mustChangePassword: true }));
  expect(await screen.findByRole('heading', { name: 'Change password' })).toBeVisible();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/employees/me', expect.anything());
});

it('restricts a newly provisioned employee to personal account access', async () => {
  showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false, messageStatus: 403 }, '/', json({ ...identity, initialAccessRestricted: true }));
  const nav = within(await screen.findByRole('navigation', { name: 'Main navigation' }));
  expect(nav.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual(['/', '/notifications', '/settings', '/about']);
  expect(await screen.findByText(/Operational access is available after an authorized assignment/)).toBeVisible();
  expect(await screen.findByRole('heading', { name: 'Assigned Projects' })).toBeVisible();
  expect(await screen.findByText('No authorized projects on this page.')).toBeVisible();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('/api/project-portfolio'), expect.anything());
  expect(vi.mocked(fetch)).toHaveBeenCalledWith('/api/employees/me', expect.anything());
  await userEvent.setup().click(screen.getByRole('button', { name: 'Account menu' }));
  expect(screen.getByRole('link', { name: 'My Profile' })).toHaveAttribute('href', '/profile');
});
it.each(['/organization', '/employees', '/employment-requests', '/teams', '/teams/fixture', '/projects', '/projects/assigned', '/projects/11111111-1111-1111-1111-111111111111', '/cybersecurity', '/security-audit', '/security-restrictions', '/account-recovery'])('blocks restricted direct route %s', async path => {
  show(path, json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible();
});

it('allows restricted employees to open account notifications without operational requests', async () => {
  show('/notifications', json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByRole('heading', { name: 'Employee and Account Notifications' })).toBeVisible();
  expect(screen.queryByRole('heading', { name: 'Team Notifications' })).not.toBeInTheDocument();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('correction-inbox'), expect.anything());
});

it('allows restricted employees to open only their own profile without directory access', async () => {
  showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false }, '/profile', json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByRole('heading', { name: 'My Profile' })).toBeVisible();
  expect(await screen.findByRole('heading', { name: 'Organizational Information' })).toBeVisible();
  expect(await screen.findByText('Test User', { selector: 'h2' })).toBeVisible();
  expect(vi.mocked(fetch)).toHaveBeenCalledWith('/api/employees/me', expect.objectContaining({ method: 'GET' }));
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/employees?search=&offset=0&limit=1', expect.anything());
});

it('exposes Projects navigation and protects the project workspace during initial access', async () => {
  show('/', json(identity));
  expect(await screen.findByRole('link', { name: 'Projects' })).toHaveAttribute('href', '/projects');
  const home = screen.getByRole('link', { name: 'Dashboard' });
  home.focus();
  await userEvent.tab();
  expect(screen.getByRole('link', { name: 'Organization' })).toHaveFocus();
  await userEvent.tab({ shift: true });
  expect(home).toHaveFocus();
});

it('selects a PAD team workspace from the protected self profile',async()=>{
  showWithWorkspace(false,{activeSecurityPosition:null,restrictionClearance:false,jobCode:'PAD_TEAM_LEAD'},'/',json(identity));
  expect(await screen.findByRole('heading',{name:'Project Assurance & Delivery — Teams'})).toBeVisible();
  expect(await screen.findByText('PAD Delivery')).toHaveAttribute('href','/teams/delivery');
});

function AssistantHistoryControls() {
  const navigate=useNavigate();
  return <><button onClick={()=>void navigate(-1)}>Browser Back</button><button onClick={()=>void navigate(1)}>Browser Forward</button></>;
}
it('keeps restricted assistant history on the authorized home route',async()=>{
  showWithWorkspace(false,{activeSecurityPosition:null,restrictionClearance:false,jobCode:'PROJECT_MANAGEMENT_ASSISTANT',assistantProject:true},'/',json({...identity,initialAccessRestricted:true}));
  const user=userEvent.setup();
  await user.click(await screen.findByRole('link',{name:'In Progress 1'}));
  await user.click(await screen.findByRole('button',{name:'Assigned Alpha'}));
  expect(await screen.findByText('Assigned scope only')).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Browser Back'}));
  expect(await screen.findByRole('button',{name:'Assigned Alpha'})).toBeVisible();
  expect(screen.queryByRole('heading',{name:'Access denied'})).toBeNull();
  await user.click(screen.getByRole('button',{name:'Browser Forward'}));
  expect(await screen.findByText('Assigned scope only')).toBeVisible();
});
it('restores a restricted assistant detail from its authorized deep link',async()=>{
  showWithWorkspace(false,{activeSecurityPosition:null,restrictionClearance:false,jobCode:'PROJECT_MANAGEMENT_ASSISTANT',assistantProject:true},'/?assignedProject=11111111-1111-1111-1111-111111111111',json({...identity,initialAccessRestricted:true}));
  expect(await screen.findByText('Assigned scope only')).toBeVisible();
  expect(screen.queryByRole('heading',{name:'Access denied'})).toBeNull();
});

it.each([
  '/organization', '/employees', '/employment-requests', '/teams', '/teams/fixture',
  '/projects', '/projects/assigned', '/projects/reports', '/projects/inbox',
  '/projects/11111111-1111-1111-1111-111111111111', '/cybersecurity', '/security-audit',
  '/security-restrictions', '/account-recovery', '/profile', '/notifications', '/stakeholders',
])('blocks an External Stakeholder direct route %s without requesting internal data', async path => {
  show(path, json({ ...identity, externalStakeholder: true }));
  expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible();
  const nav = within(screen.getByRole('navigation', { name: 'Main navigation' }));
  expect(nav.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual(['/', '/messages', '/settings', '/about']);
  const paths = vi.mocked(fetch).mock.calls.map(([url]) => String(url));
  expect(paths.filter(url => /^\/api\/(employees|teams|projects|project-portfolio|project-notifications|organization\/critical-notifications|stakeholders)(?:[/?]|$)/.test(url))).toEqual([]);
});

it('allows an External Stakeholder to use Messages without accessing internal notifications', async () => {
  show('/messages', json({ ...identity, externalStakeholder: true }));
  expect(await screen.findByRole('heading', { name: 'Messages' })).toBeVisible();
  expect(await screen.findByText('No messages.')).toBeVisible();
  const navigation = within(screen.getByRole('navigation', { name: 'Main navigation' }));
  expect(navigation.getByRole('link', { name: 'Messages' })).toHaveAttribute('href', '/messages');
  expect(navigation.queryByRole('link', { name: 'Notifications' })).not.toBeInTheDocument();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/project-notifications/unread', expect.anything());
});

it('denies a restricted employee Messages when the protected capability denies access', async () => {
  showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false, messageStatus: 403 }, '/messages', json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible();
  expect(vi.mocked(fetch)).toHaveBeenCalledWith('/api/messages/unread', expect.anything());
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('/api/messages/page'), expect.anything());
  expect(screen.queryByRole('link', { name: 'Messages' })).not.toBeInTheDocument();
});

it('allows an eligible restricted assistant to open Messages without opening internal workspaces', async () => {
  showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false, jobCode: 'PROJECT_MANAGEMENT_ASSISTANT' }, '/messages', json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByRole('heading', { name: 'Messages' })).toBeVisible();
  expect(await screen.findByText('No messages.')).toBeVisible();
  const nav = within(screen.getByRole('navigation', { name: 'Main navigation' }));
  expect(nav.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual(['/', '/notifications', '/messages', '/settings', '/about']);
  expect(screen.getByRole('link', { name: 'Messages, 0 unread messages' })).toHaveAttribute('href', '/messages');
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/project-notifications/unread', expect.anything());
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/employees?search=&offset=0&limit=1', expect.anything());
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('/api/project-portfolio'), expect.anything());
});

it('fails closed when restricted message access cannot be verified', async () => {
  const profile = { activeSecurityPosition: null, restrictionClearance: false, messageStatus: 503 };
  showWithWorkspace(false, profile, '/messages', json({ ...identity, initialAccessRestricted: true }));
  expect(await screen.findByText('Unable to verify message access. Refresh to try again.')).toBeVisible();
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('/api/messages/page'), expect.anything());
  expect(screen.queryByRole('link', { name: 'Messages' })).not.toBeInTheDocument();
  profile.messageStatus = 200;
  window.dispatchEvent(new Event('focus'));
  expect(await screen.findByText('No messages.')).toBeVisible();
  profile.messageStatus = 403;
  window.dispatchEvent(new Event('focus'));
  expect(await screen.findByRole('heading', { name: 'Access denied' })).toBeVisible();
  expect(screen.queryByRole('link', { name: 'Messages' })).not.toBeInTheDocument();
});

it('keeps the External Stakeholder dashboard and personal account menu separate from internal workspaces', async () => {
  show('/', json({ ...identity, externalStakeholder: true }), json({ total: 0, statusCounts: {}, projects: [] }));
  expect(await screen.findByRole('heading', { name: 'Stakeholder Dashboard' })).toBeVisible();
  expect(await screen.findByText('No projects assigned.')).toBeVisible();
  expect(vi.mocked(fetch)).toHaveBeenCalledWith('/api/stakeholders/projects?limit=20&offset=0', expect.objectContaining({ method: 'GET' }));
  expect(vi.mocked(fetch)).not.toHaveBeenCalledWith(expect.stringContaining('/api/project-portfolio'), expect.anything());
  const navigation = within(screen.getByRole('navigation', { name: 'Main navigation' }));
  expect(navigation.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual(['/', '/messages', '/settings', '/about']);
  const account = screen.getByRole('button', { name: 'Account menu' });
  const user = userEvent.setup();
  await user.click(account);
  expect(account).toHaveAttribute('aria-expanded', 'true');
  expect(screen.queryByRole('link', { name: 'My Profile' })).not.toBeInTheDocument();
  const change = screen.getByRole('link', { name: 'Change Password' });
  change.focus();
  await user.keyboard('{Escape}');
  expect(account).toHaveAttribute('aria-expanded', 'false');
  expect(account).toHaveFocus();
  expect(screen.queryByRole('link', { name: 'Change Password' })).not.toBeInTheDocument();
});

it('shows the configured application name in the authenticated header and footer', async () => {
  showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false,
    applicationName: 'Acme Projects' }, '/about', json(identity));
  await waitFor(() => {
    expect(document.querySelector('.header')).toHaveTextContent('Acme Projects');
    expect(document.querySelector('footer')).toHaveTextContent('Acme Projects');
  });
});

it.each([{ initialAccessRestricted: true }, { externalStakeholder: true }])(
  'shows shared published branding to restricted accounts without loading management settings', async flags => {
    showWithWorkspace(false, { activeSecurityPosition: null, restrictionClearance: false,
      applicationName: 'Acme Projects' }, '/about', json({ ...identity, ...flags }));
    await waitFor(() => {
      expect(document.querySelector('.header')).toHaveTextContent('Acme Projects');
      expect(document.querySelector('footer')).toHaveTextContent('Acme Projects');
    });
    expect(vi.mocked(fetch)).not.toHaveBeenCalledWith('/api/organization/branding', expect.anything());
    expect(screen.queryByRole('link', { name: 'Organization' })).not.toBeInTheDocument();
  });
