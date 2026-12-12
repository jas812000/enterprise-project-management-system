import { NavLink, Outlet, useLocation } from 'react-router';
import { useSession } from '../auth/session';
import { useAssistedRecoveryOfficer } from '../auth/recovery';
import { useAppearance } from '../appearance/Appearance';
import { BrandLogo } from '../appearance/Branding';
import { SignOut } from '../pages/Authentication';
const navigationPaths = {"home": "M3 10l9-7 9 7v11h-6v-7H9v7H3z", "organization": "M4 21V5h16v16M8 9h2m4 0h2m-8 4h2m4 0h2m-8 4h2m4 0h2M2 21h20", "settings": "M4 7h16M4 12h16M4 17h16M8 4v6m8-1v6m-6 0v5", "about": "M12 11v6m0-10v1M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20", "password": "M5 10h14v11H5zM8 10V6a4 4 0 0 1 8 0v4", "collapse": "M3 4h18v16H3zM9 4v16m7-12-4 4 4 4", "expand": "M3 4h18v16H3zM9 4v16m4-12 4 4-4 4"};
function NavigationIcon({ name }: { name: keyof typeof navigationPaths }) {
  return <svg aria-hidden="true" className="nav-symbol" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"><path d={navigationPaths[name]} /></svg>;
}
export function AppLayout() {
  const { session } = useSession();
  const canRecover = useAssistedRecoveryOfficer();
  const { preferences, ready, busy, error, save } = useAppearance();
  const location = useLocation();
  const user = session.kind === 'authenticated' ? session.user : null;
  const standalone = ['/login', '/forgot-password', '/reset-password'].includes(location.pathname) || !user || user.mustChangePassword;
  const collapsed = preferences.sidebar === 'COLLAPSED';
  return <><a className="skip-link" href="#main">Skip to content</a>{standalone ? <div className="auth-shell"><header><BrandLogo /></header><main id="main" tabIndex={-1}><Outlet /></main><nav aria-label="Public navigation">{!user && location.pathname !== '/login' && <NavLink to="/login">Sign in</NavLink>}{user && <SignOut />}</nav></div> : <><header className="header"><BrandLogo compact /><span>Enterprise Project Management System</span></header>
    <div className="shell"><nav aria-label="Main navigation">
      <button className="sidebar-toggle" title={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} aria-expanded={!collapsed} disabled={!ready || busy} aria-label={collapsed ? 'Expand Sidebar' : 'Collapse Sidebar'} onClick={() => void save({ ...preferences, sidebar: collapsed ? 'EXPANDED' : 'COLLAPSED' })}><NavigationIcon name={collapsed ? 'expand' : 'collapse'} /><span className="nav-label">Collapse Sidebar</span></button>
      <NavLink to="/" end aria-label="Home"><NavigationIcon name="home" /><span className="nav-label">Home</span></NavLink>
      <NavLink to="/organization" aria-label="Organization"><NavigationIcon name="organization" /><span className="nav-label">Organization</span></NavLink>
      {error && location.pathname !== '/settings' && <span role="alert">Appearance unavailable. Open User Settings to reload.</span>}
      <NavLink to="/settings" aria-label="User Settings"><NavigationIcon name="settings" /><span className="nav-label">User Settings</span></NavLink>
      {canRecover && <NavLink to="/account-recovery" aria-label="Account Recovery"><NavigationIcon name="password" /><span className="nav-label">Account Recovery</span></NavLink>}
      <NavLink to="/about" aria-label="About"><NavigationIcon name="about" /><span className="nav-label">About</span></NavLink>
      <span className="nav-label">{user.firstName} {user.lastName}</span><NavLink to="/change-password" aria-label="Change password"><NavigationIcon name="password" /><span className="nav-label">Change password</span></NavLink><SignOut />
    </nav><main id="main" tabIndex={-1}><Outlet /></main></div><footer>Enterprise Project Management System</footer></>}</>;
}
