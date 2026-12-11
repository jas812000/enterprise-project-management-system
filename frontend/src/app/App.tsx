import { Routes, Route, Link, Navigate, Outlet } from 'react-router';
import { AppLayout } from '../layouts/AppLayout';
import { Home } from '../pages/Home';
import { PageHeading } from '../components/ui';
import { SessionProvider, useSession } from '../auth/session';
import { Login, ChangePassword, SessionCheck } from '../pages/Authentication';
function Protected() {
  const { session } = useSession();
  if (session.kind === 'anonymous') return <Navigate replace to="/login" />;
  if (session.kind !== 'authenticated') return <SessionCheck />;
  return session.user.mustChangePassword ? <Navigate replace to="/change-password" /> : <Outlet />;
}
export function App() {
  return <SessionProvider><Routes><Route element={<AppLayout />}>
    <Route path="login" element={<Login />} />
    <Route path="change-password" element={<ChangePassword />} />
    <Route path="about" element={<><PageHeading>About EPMS</PageHeading><p>Single-organization project management workspace.</p></>} />
    <Route element={<Protected />}>
      <Route index element={<Home />} />
      <Route path="access-denied" element={<><PageHeading>Access denied</PageHeading><p>You do not have permission to access this resource.</p><Link to="/">Return home</Link></>} />
    </Route>
    <Route path="*" element={<><PageHeading>Page not found</PageHeading><Link to="/">Return home</Link></>} />
  </Route></Routes></SessionProvider>;
}
