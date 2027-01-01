import { SessionClock } from "../components/SessionClock";
import { useEffect, useRef, useState } from 'react';
import { NotificationBell } from '../pages/EmployeeNotifications';
import { MessageIndicator, useMessageAccess } from '../pages/Messages';
import { acknowledgeViewedCorrections, forgetViewedCorrections } from '../api/correctionNotifications';
import { request } from '../api/client';
import { employeeApi } from '../api/employees';
import { NavLink, Outlet, useLocation } from 'react-router';
import { useSession } from '../auth/session';
import { useAssistedRecoveryOfficer } from '../auth/recovery';
import { useAppearance } from '../appearance/Appearance';
import { BrandLogo, useApplicationName } from '../appearance/Branding';
import { SignOut } from '../pages/Authentication';
const navigationPaths = {"home": "M3 10l9-7 9 7v11h-6v-7H9v7H3z", "organization": "M4 21V5h16v16M8 9h2m4 0h2m-8 4h2m4 0h2m-8 4h2m4 0h2M2 21h20", "projects": "M3 7h7l2 2h9v12H3zM3 7V4h7l2 3h7", "teams": "M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2m7-10a4 4 0 1 0 0-8 4 4 0 0 0 0 8m13 10v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75", "messages": "M3 5h18v14H3zM3 6l9 7 9-7", "notifications": "M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4", "settings": "M22.50 12.00 22.30 14.05 19.39 15.06 18.65 16.44 19.42 19.42 17.83 20.73 15.06 19.39 13.56 19.85 12.00 22.50 9.95 22.30 8.94 19.39 7.56 18.65 4.58 19.42 3.27 17.83 4.61 15.06 4.15 13.56 1.50 12.00 1.70 9.95 4.61 8.94 5.35 7.56 4.58 4.58 6.17 3.27 8.94 4.61 10.44 4.15 12.00 1.50 14.05 1.70 15.06 4.61 16.44 5.35 19.42 4.58 20.73 6.17 19.39 8.94 19.85 10.44zM15.5 12a3.5 3.5 0 1 0-7 0 3.5 3.5 0 0 0 7 0", "about": "M12 11v6m0-10v1M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20", "password": "M5 10h14v11H5zM8 10V6a4 4 0 0 1 8 0v4", "collapse": "M3 4h18v16H3zM9 4v16m7-12-4 4 4 4", "expand": "M3 4h18v16H3zM9 4v16m4-12 4 4-4 4"};
function NavigationIcon({ name }: { name: keyof typeof navigationPaths }) {
  return <svg aria-hidden="true" className="nav-symbol" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"><path d={navigationPaths[name]} /></svg>;
}
export function AppLayout() {
  const { session } = useSession();
  const [accountOpen, setAccountOpen] = useState(false);
  const canRecover = useAssistedRecoveryOfficer();
  const { preferences, ready, busy, error, save } = useAppearance();
  const location = useLocation();
  const content = useRef<HTMLDivElement>(null);
  useEffect(() => { if (content.current) content.current.scrollTop = 0; }, [location.pathname]);
  const user = session.kind === 'authenticated' ? session.user : null;
  const external = user?.externalStakeholder === true;
  const restricted = user?.initialAccessRestricted === true;
  const standalone = ['/login', '/forgot-password', '/reset-password'].includes(location.pathname) || !user || user.mustChangePassword;
  const messageAccess = useMessageAccess(standalone ? undefined : user?.userId);
  const canNavigateMessages = !restricted || messageAccess?.kind === 'allowed';
  const identity = user?.mustChangePassword || restricted || external ? undefined : user?.userId;
  const applicationName = useApplicationName(user?.mustChangePassword ? undefined : user?.userId);
  const [directoryOwner, setDirectoryOwner] = useState<string | null>(null);
  const [securityNav, setSecurityNav] = useState<{ owner: string; cybersecurity: boolean; audit: boolean; stakeholderAdmin: boolean } | null>(null);
  const previousPage = useRef({ owner: identity, key: location.key });
  useEffect(() => {
    if (identity && previousPage.current.owner === identity && previousPage.current.key !== location.key) {
      void acknowledgeViewedCorrections(identity);
    }
    if (previousPage.current.owner && previousPage.current.owner !== identity) {
      forgetViewedCorrections(previousPage.current.owner);
    }
    previousPage.current = { owner: identity, key: location.key };
  }, [identity, location.key]);
  useEffect(() => {
    if (!identity) return;
    const controller = new AbortController();
    void request<{ matchingTotal: number }>('/api/employees?search=&offset=0&limit=1', { signal: controller.signal })
      .then(result => { if (!controller.signal.aborted) setDirectoryOwner(typeof result?.matchingTotal === 'number' ? identity : null); })
      .catch(() => { if (!controller.signal.aborted) setDirectoryOwner(null); });
    return () => controller.abort();
  }, [identity, location.pathname]);
  useEffect(() => {
    if (!identity) return;
    const controller = new AbortController();
    void employeeApi.self(controller.signal).then(value => {
      if (!controller.signal.aborted) setSecurityNav({ owner: identity, cybersecurity: value?.activeSecurityPosition === 'CYBERSECURITY_MANAGER' || value?.activeSecurityPosition === 'CYBERSECURITY_ANALYST', audit: value?.activeSecurityPosition === 'AUDITOR' || value?.activeSecurityPosition === 'AUDITING_MANAGER', stakeholderAdmin: value?.jobCode === 'ORG_ADMIN' && value?.employmentStatus === 'ACTIVE' && value?.roles?.some(role => role.code === 'ORG_ADMIN') === true });
    }).catch(() => { if (!controller.signal.aborted) setSecurityNav(null); });
    return () => controller.abort();
  }, [identity, location.pathname]);
  const collapsed = preferences.sidebar === 'COLLAPSED';
  return <><a className="skip-link" href="#main">Skip to content</a>{standalone ? <div className="auth-shell"><header><BrandLogo /></header><main id="main" tabIndex={-1}><Outlet /></main><nav aria-label="Public navigation">{!user && location.pathname !== '/login' && <NavLink tabIndex={0} to="/login">Sign in</NavLink>}{user && <SignOut />}</nav></div> : <div className="authenticated-shell">{user && <SessionClock key={user.userId} owner={user.userId} />}<header className="header"><BrandLogo compact /><span className="application-brand-name">{applicationName}</span><div className="employee-header-controls">{user && !external && !user.mustChangePassword && <NotificationBell key={user.userId} owner={user.userId} restricted={restricted} />}{user && canNavigateMessages && !user.mustChangePassword && <MessageIndicator count={messageAccess?.kind === 'allowed' ? messageAccess.count : undefined} />}<div className="account-menu">
      <button type="button" className="account-menu-toggle" aria-label="Account menu" aria-expanded={accountOpen}
        aria-controls="account-menu-links" onClick={() => setAccountOpen(value => !value)}>
        <span>{user.firstName} {user.lastName}</span><span aria-hidden="true">{accountOpen ? '⌃' : '⌄'}</span>
      </button>
      {accountOpen && <div id="account-menu-links" className="account-menu-links" onKeyDown={event => {
        if (event.key === 'Escape') { setAccountOpen(false); document.querySelector<HTMLButtonElement>('.account-menu-toggle')?.focus(); }
      }}>
        {!external && <NavLink tabIndex={0} to="/profile" onClick={() => setAccountOpen(false)}>My Profile</NavLink>}
        <NavLink tabIndex={0} to="/settings" onClick={() => setAccountOpen(false)}>Settings</NavLink>
        <NavLink tabIndex={0} to="/change-password" onClick={() => setAccountOpen(false)}>Change Password</NavLink>
        <SignOut />
      </div>}
    </div></div></header>
    <div className="shell"><nav aria-label="Main navigation">
      <button className="sidebar-toggle" title={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} aria-expanded={!collapsed} disabled={!ready || busy} aria-label={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} onClick={() => void save({ ...preferences, sidebar: collapsed ? 'EXPANDED' : 'COLLAPSED' })}><NavigationIcon name={collapsed ? 'expand' : 'collapse'} /><span className="nav-label">Collapse Sidebar</span></button>
      <NavLink tabIndex={0} to="/" end aria-label={restricted ? "Home" : "Dashboard"}><NavigationIcon name="home" /><span className="nav-label">{restricted ? "Home" : "Dashboard"}</span></NavLink>
      {!external && !restricted && <NavLink tabIndex={0} to="/organization" aria-label="Organization"><NavigationIcon name="organization" /><span className="nav-label">Organization</span></NavLink>}
      {identity && directoryOwner === identity && <NavLink tabIndex={0} to="/employees" aria-label="Employees"><NavigationIcon name="teams" /><span className="nav-label">Employees</span></NavLink>}
      {identity && securityNav?.owner === identity && securityNav.stakeholderAdmin && <NavLink tabIndex={0} to="/stakeholders" aria-label="External Stakeholders"><NavigationIcon name="teams" /><span className="nav-label">External Stakeholders</span></NavLink>}
      {identity && securityNav?.owner === identity && securityNav.cybersecurity && <NavLink tabIndex={0} to="/cybersecurity" aria-label="Cybersecurity"><NavigationIcon name="password" /><span className="nav-label">Cybersecurity</span></NavLink>}
      {identity && securityNav?.owner === identity && securityNav.audit && <NavLink tabIndex={0} to="/security-audit" aria-label="Security Audit"><NavigationIcon name="about" /><span className="nav-label">Security Audit</span></NavLink>}
      {!external && !restricted && <NavLink tabIndex={0} to="/projects" aria-label="Projects"><NavigationIcon name="projects" /><span className="nav-label">Projects</span></NavLink>}
      {!external && !restricted && <NavLink tabIndex={0} to="/teams" aria-label="Teams"><NavigationIcon name="teams" /><span className="nav-label">Teams</span></NavLink>}
      {error && location.pathname !== '/settings' && <span className="epms-feedback" data-tone="error" role="alert">Appearance unavailable. Open Settings to reload.</span>}
      {user && !external && <NavLink tabIndex={0} to="/notifications" aria-label="Notifications"><NavigationIcon name="notifications" /><span className="nav-label">Notifications</span></NavLink>}
      {user && canNavigateMessages && <NavLink tabIndex={0} to="/messages" aria-label="Messages"><NavigationIcon name="messages" /><span className="nav-label">Messages</span></NavLink>}
      <NavLink tabIndex={0} to="/settings" aria-label="Settings"><NavigationIcon name="settings" /><span className="nav-label">Settings</span></NavLink>
      {!external && !restricted && canRecover && <NavLink tabIndex={0} to="/account-recovery" aria-label="Account Recovery"><NavigationIcon name="password" /><span className="nav-label">Account Recovery</span></NavLink>}
      <NavLink tabIndex={0} to="/about" aria-label="About"><NavigationIcon name="about" /><span className="nav-label">About</span></NavLink>
    </nav><div ref={content} className="authenticated-content"><main id="main" tabIndex={-1}><Outlet context={{ messageAccess }} /></main><footer className="application-brand-name">{applicationName}</footer></div></div></div>}</>;
}
