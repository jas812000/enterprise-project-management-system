import { NavLink, Outlet } from 'react-router';
import { useSession } from '../auth/session';
import { SignOut } from '../pages/Authentication';
export function AppLayout() {
  const { session } = useSession();
  const user = session.kind === 'authenticated' ? session.user : null;
  return <><a className="skip-link" href="#main">Skip to content</a><header className="header"><strong>EPMS</strong><span>Enterprise Project Management System</span></header>
    <div className="shell"><nav aria-label="Main navigation">
      {user && !user.mustChangePassword && <NavLink to="/" end>Home</NavLink>}
      {!user && <NavLink to="/login">Sign in</NavLink>}
      <NavLink to="/about">About</NavLink>
      {user && <><span>{user.firstName} {user.lastName}</span><NavLink to="/change-password">Change password</NavLink><SignOut /></>}
    </nav><main id="main" tabIndex={-1}><Outlet /></main></div><footer>Enterprise Project Management System</footer></>;
}
