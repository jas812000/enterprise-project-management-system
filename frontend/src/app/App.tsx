import { IdleSettings } from "../components/SessionClock";
import { Routes, Route, Link, Navigate, Outlet, useLocation } from 'react-router';
import { AppearanceProvider, AppearanceSettings } from '../appearance/Appearance';
import { BrandLogo } from '../appearance/Branding';
import { AppLayout } from '../layouts/AppLayout';
import { Projects, ProjectDetails, AssignedProjectsPage } from '../pages/Projects';
import { ProjectReports } from '../pages/ProjectReporting';
import { ProjectInbox } from '../pages/ProjectInbox';
import { Home } from '../pages/Home';
import { Organization } from '../pages/Organization';
import { Employees } from '../pages/Employees';
import { SecurityRestrictions, SecurityAudit, CybersecurityWorkspace } from '../pages/SecurityRestrictions';
import { MyProfile } from '../pages/MyProfile';
import { EmployeeNotifications } from '../pages/EmployeeNotifications';
import { Teams, TeamDetails } from '../pages/Teams';
import { PageHeading } from '../components/ui';
import { SessionProvider, useSession } from '../auth/session';
import { Login, ChangePassword, SessionCheck } from '../pages/Authentication';
import { ForgotPassword, ResetPassword } from '../pages/Recovery';
import { RecoveryAdministration } from '../pages/RecoveryAdministration';
import { OwnWorkEmailVerification } from '../pages/EmployeeAdministration';
import { AssistedRecoveryWorkspace, RestrictedPasswordChange } from '../pages/AssistedRecovery';
function Protected() {
  const { session } = useSession();
  const location = useLocation();
  if (session.kind === 'anonymous') return <Navigate replace to="/login" />;
  if (session.kind !== 'authenticated') return <SessionCheck />;
  if (session.user.mustChangePassword) return <Navigate replace to="/change-password" />;
  if (session.user.initialAccessRestricted && !['/', '/settings', '/about', '/access-denied', '/notifications', '/profile'].includes(location.pathname)) return <Navigate replace to="/access-denied" />;
  return <Outlet />;
}
function SettingsWorkspace() {
  const { session } = useSession();
  const restricted = session.kind === 'authenticated' && session.user.initialAccessRestricted;
  return <><AppearanceSettings /><IdleSettings /><section className="panel"><h2>Account Security</h2>
    <Link className="team-navigation-button" to="/change-password">Change Password</Link>
    {restricted && <OwnWorkEmailVerification owner={session.user.userId} />}</section>
    {!restricted && <RecoveryAdministration />}</>;
}
function EmployeeWorkspace() {
  const { session } = useSession();
  return session.kind === 'authenticated' ? <Employees viewerId={session.user.userId} /> : null;
}
function About() {
  return <><PageHeading>About EPMS</PageHeading>
    <section className="panel"><BrandLogo /><h2>Enterprise Project Management System</h2>
      <p>The Enterprise Project Management System (EPMS) is a centralized application designed to help an organization plan, coordinate, execute, review and deliver projects.</p>
      <p>EPMS connects organizational users, teams, projects and tasks within a structured environment, promoting accountability, collaboration and operational visibility.</p>
      <h3>Purpose</h3><p>EPMS is designed to support the complete project lifecycle, from initial planning and resource allocation through execution, independent review, delivery and completion.</p>
      <h3>Core Capabilities</h3><ul>
        <li>Organizational Configuration and Administration</li>
        <li>User Management</li>
        <li>Team Management and Resource Coordination</li>
        <li>Project Planning and Lifecycle Management</li>
        <li>Task Assignment and Progress Tracking</li>
        <li>Independent Project Assurance and Delivery</li>
        <li>Project-Specific Labels and Categorization</li>
        <li>Collaboration and Document Sharing</li>
        <li>Calendar Events and Notifications</li>
        <li>Time Tracking, Reporting and Exports</li>
      </ul>
      <h3>Security and Accountability</h3><p>EPMS protects organizational information through controlled access, defined user responsibilities, secure document handling and administrative audit history.</p>
      <h3>Development</h3><p>Designed and developed by James Stevens.</p>
    </section></>;
}
export function App() {
  return <SessionProvider><AppearanceProvider><Routes><Route element={<AppLayout />}>
    <Route path="login" element={<Login />} />
    <Route path="forgot-password" element={<ForgotPassword />} />
    <Route path="reset-password" element={<ResetPassword />} />
    <Route path="temporary-sign-in" element={<Navigate replace to="/login" />} />
    <Route path="recovery-password-change" element={<RestrictedPasswordChange />} />
    <Route path="change-password" element={<ChangePassword />} />
    <Route element={<Protected />}>
      <Route path="about" element={<About />} />
      <Route index element={<Home />} />
      <Route path="profile" element={<MyProfile />} />
      <Route path="notifications" element={<EmployeeNotifications />} />
      <Route path="settings" element={<SettingsWorkspace />} />
      <Route path="organization" element={<Organization />} />
      <Route path="employees" element={<EmployeeWorkspace />} />
      <Route path="cybersecurity" element={<CybersecurityWorkspace />} />
      <Route path="security-restrictions" element={<SecurityRestrictions />} />
      <Route path="security-audit" element={<SecurityAudit />} />
      <Route path="projects" element={<Projects />} />
      <Route path="projects/assigned" element={<AssignedProjectsPage />} />
      <Route path="projects/reports" element={<ProjectReports />} />
      <Route path="projects/inbox" element={<ProjectInbox />} />
      <Route path="projects/:projectId" element={<ProjectDetails />} />
      <Route path="teams" element={<Teams />} />
      <Route path="teams/:teamId" element={<TeamDetails />} />
      <Route path="account-recovery" element={<AssistedRecoveryWorkspace />} />
      <Route path="access-denied" element={<><PageHeading>Access denied</PageHeading><p>You do not have permission to access this resource.</p><Link to="/">Return home</Link></>} />
    </Route>
    <Route path="*" element={<><PageHeading>Page not found</PageHeading><Link to="/">Return home</Link></>} />
  </Route></Routes></AppearanceProvider></SessionProvider>;
}
