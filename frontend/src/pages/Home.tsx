import { OrganizationBranding } from '../appearance/Branding';
import { PageHeading } from '../components/ui';
import { AssignedProjects } from './Projects';
import { useSession } from '../auth/session';
export function Home() {
  const { session } = useSession();
  const restricted = session.kind === 'authenticated' && session.user.initialAccessRestricted;
  return <><PageHeading>Welcome to EPMS</PageHeading><p>Enterprise Project Management System</p>
    <section className="panel"><h2>Your Workspace</h2>{restricted ? <p>Your account is active. Operational access is available after an authorized assignment. You can use Home, My Profile, Settings, About and personal notifications. Any projects assigned to you as a Project Management Assistant appear below. Reload after an administrator assigns access.</p> : <><OrganizationBranding /><p>Access your organization's resources and manage project-related activities through the navigation menu.</p></>}</section>{restricted && <AssignedProjects key={session.user.userId} />}</>;
}
