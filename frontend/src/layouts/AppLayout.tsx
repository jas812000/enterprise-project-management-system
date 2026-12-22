import { SessionClock } from "../components/SessionClock";
import { useEffect, useRef, useState } from 'react';
import { NotificationBell } from '../pages/EmployeeNotifications';
import { acknowledgeViewedCorrections, forgetViewedCorrections } from '../api/correctionNotifications';
import { request } from '../api/client';
import { employeeApi } from '../api/employees';
import { NavLink, Outlet, useLocation } from 'react-router';
import { useSession } from '../auth/session';
import { useAssistedRecoveryOfficer } from '../auth/recovery';
import { useAppearance } from '../appearance/Appearance';
import { BrandLogo } from '../appearance/Branding';
import { SignOut } from '../pages/Authentication';
const navigationPaths = {"home": "M3 10l9-7 9 7v11h-6v-7H9v7H3z", "organization": "M4 21V5h16v16M8 9h2m4 0h2m-8 4h2m4 0h2m-8 4h2m4 0h2M2 21h20", "projects": "M3 7h7l2 2h9v12H3zM3 7V4h7l2 3h7", "teams": "M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2m7-10a4 4 0 1 0 0-8 4 4 0 0 0 0 8m13 10v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75", "notifications": "M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4", "settings": "M4 7h16M4 12h16M4 17h16M8 4v6m8-1v6m-6 0v5", "about": "M12 11v6m0-10v1M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20", "password": "M5 10h14v11H5zM8 10V6a4 4 0 0 1 8 0v4", "collapse": "M3 4h18v16H3zM9 4v16m7-12-4 4 4 4", "expand": "M3 4h18v16H3zM9 4v16m4-12 4 4-4 4"};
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
  const restricted = user?.initialAccessRestricted === true;
  const identity = user?.mustChangePassword || restricted ? undefined : user?.userId;
  const [directoryOwner, setDirectoryOwner] = useState<string | null>(null);
  const [securityNav, setSecurityNav] = useState<{ owner: string; cybersecurity: boolean; audit: boolean } | null>(null);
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
      if (!controller.signal.aborted) setSecurityNav({ owner: identity, cybersecurity: value?.activeSecurityPosition === 'CYBERSECURITY_MANAGER' || value?.activeSecurityPosition === 'CYBERSECURITY_ANALYST', audit: value?.activeSecurityPosition === 'AUDITOR' || value?.activeSecurityPosition === 'AUDITING_MANAGER' });
    }).catch(() => { if (!controller.signal.aborted) setSecurityNav(null); });
    return () => controller.abort();
  }, [identity, location.pathname]);
  const standalone = ['/login', '/forgot-password', '/reset-password'].includes(location.pathname) || !user || user.mustChangePassword;
  const collapsed = preferences.sidebar === 'COLLAPSED';
  return <><a className="skip-link" href="#main">Skip to content</a>{standalone ? <div className="auth-shell"><header><BrandLogo /></header><main id="main" tabIndex={-1}><Outlet /></main><nav aria-label="Public navigation">{!user && location.pathname !== '/login' && <NavLink tabIndex={0} to="/login">Sign in</NavLink>}{user && <SignOut />}</nav></div> : <div className="authenticated-shell">{user && <SessionClock key={user.userId} owner={user.userId} />}<header className="header"><BrandLogo compact /><span>Enterprise Project Management System</span><div className="employee-header-controls">{user && !user.mustChangePassword && <NotificationBell key={user.userId} owner={user.userId} restricted={restricted} />}<div className="account-menu">
      <button type="button" className="account-menu-toggle" aria-label="Account menu" aria-expanded={accountOpen}
        aria-controls="account-menu-links" onClick={() => setAccountOpen(value => !value)}>
        <span>{user.firstName} {user.lastName}</span><span aria-hidden="true">{accountOpen ? '⌃' : '⌄'}</span>
      </button>
      {accountOpen && <div id="account-menu-links" className="account-menu-links" onKeyDown={event => {
        if (event.key === 'Escape') { setAccountOpen(false); document.querySelector<HTMLButtonElement>('.account-menu-toggle')?.focus(); }
      }}>
        <NavLink tabIndex={0} to="/profile" onClick={() => setAccountOpen(false)}>My Profile</NavLink>
        <NavLink tabIndex={0} to="/settings" onClick={() => setAccountOpen(false)}>Settings</NavLink>
        <NavLink tabIndex={0} to="/change-password" onClick={() => setAccountOpen(false)}>Change Password</NavLink>
        <SignOut />
      </div>}
    </div></div></header>
    <div className="shell"><nav aria-label="Main navigation">
      <button className="sidebar-toggle" title={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} aria-expanded={!collapsed} disabled={!ready || busy} aria-label={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} onClick={() => void save({ ...preferences, sidebar: collapsed ? 'EXPANDED' : 'COLLAPSED' })}><NavigationIcon name={collapsed ? 'expand' : 'collapse'} /><span className="nav-label">Collapse Sidebar</span></button>
      <NavLink tabIndex={0} to="/" end aria-label="Home"><NavigationIcon name="home" /><span className="nav-label">Home</span></NavLink>
      {!restricted && <NavLink tabIndex={0} to="/organization" aria-label="Organization"><NavigationIcon name="organization" /><span className="nav-label">Organization</span></NavLink>}
      {identity && directoryOwner === identity && <NavLink tabIndex={0} to="/employees" aria-label="Employees"><NavigationIcon name="teams" /><span className="nav-label">Employees</span></NavLink>}
      {identity && securityNav?.owner === identity && securityNav.cybersecurity && <NavLink tabIndex={0} to="/cybersecurity" aria-label="Cybersecurity"><NavigationIcon name="password" /><span className="nav-label">Cybersecurity</span></NavLink>}
      {identity && securityNav?.owner === identity && securityNav.audit && <NavLink tabIndex={0} to="/security-audit" aria-label="Security Audit"><NavigationIcon name="about" /><span className="nav-label">Security Audit</span></NavLink>}
      {!restricted && <NavLink tabIndex={0} to="/projects" aria-label="Projects"><NavigationIcon name="projects" /><span className="nav-label">Projects</span></NavLink>}
      {!restricted && <NavLink tabIndex={0} to="/teams" aria-label="Teams"><NavigationIcon name="teams" /><span className="nav-label">Teams</span></NavLink>}
      {error && location.pathname !== '/settings' && <span className="epms-feedback" data-tone="error" role="alert">Appearance unavailable. Open Settings to reload.</span>}
      {user && <NavLink tabIndex={0} to="/notifications" aria-label="Notifications"><NavigationIcon name="notifications" /><span className="nav-label">Notifications</span></NavLink>}
      <NavLink tabIndex={0} to="/settings" aria-label="Settings"><NavigationIcon name="settings" /><span className="nav-label">Settings</span></NavLink>
      {!restricted && canRecover && <NavLink tabIndex={0} to="/account-recovery" aria-label="Account Recovery"><NavigationIcon name="password" /><span className="nav-label">Account Recovery</span></NavLink>}
      <NavLink tabIndex={0} to="/about" aria-label="About"><NavigationIcon name="about" /><span className="nav-label">About</span></NavLink>
    </nav><div ref={content} className="authenticated-content"><main id="main" tabIndex={-1}><Outlet /></main><footer>Enterprise Project Management System</footer></div></div></div>}</>;
}
