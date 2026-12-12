import { OrganizationBranding } from '../appearance/Branding';
import { PageHeading } from '../components/ui';
export function Home() {
  return <><PageHeading>Welcome to EPMS</PageHeading><p>Enterprise Project Management System</p>
    <section className="panel"><h2>Your Workspace</h2><OrganizationBranding /><p>Access your organization's resources and manage project-related activities through the navigation menu.</p></section></>;
}
