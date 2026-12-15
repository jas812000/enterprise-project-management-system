import { useEffect, useState } from 'react';
import { PersonalInformation } from './PersonnelPanels';
import { EmployeeCorrections, EmployeeIdentity } from './EmployeeIdentity';
import { employeeApi } from '../api/employees';
import type { Employee } from '../api/employees';
import { EmployeeFields } from './Employees';
import { Link } from 'react-router';
import { useSession } from '../auth/session';
import { OwnWorkEmailVerification } from './EmployeeAdministration';
import { PageHeading } from '../components/ui';
import { CORRECTIONS_CHANGED } from '../api/correctionNotifications';

/** Official employee fields are loaded only through the authenticated self contract. */
export function MyProfile() {
  const { session } = useSession();
  const userId = session.kind === 'authenticated' ? session.user.userId : null;
  const [profile, setProfile] = useState<{ employee: Employee; owner: string } | null>(null);
  useEffect(() => {
    if (!userId) return;
    const controller = new AbortController();
    const reload = () => { void employeeApi.self(controller.signal).then(employee => {
      if (!controller.signal.aborted && employee.userId === userId) setProfile({ employee, owner: userId });
    }).catch(() => { /* Authenticated identity remains available if personnel reads fail. */ }); };
    reload(); window.addEventListener(CORRECTIONS_CHANGED, reload);
    return () => { controller.abort(); window.removeEventListener(CORRECTIONS_CHANGED, reload); };
  }, [userId]);
  if (session.kind !== 'authenticated') return null;
  const employee = profile?.owner === userId ? profile.employee : null;
  const { firstName, lastName, email } = employee ?? session.user;
  const summary = <><h2>{firstName} {lastName}</h2>{employee?.jobTitle && <p>{employee.jobTitle}</p>}
    {employee?.departmentName && <p>{employee.departmentName}</p>}<p>{email}</p></>;
  return <><PageHeading>My Profile</PageHeading>
    <section className="panel">{userId ? <EmployeeIdentity key={`photo-${userId}`} id={userId} management={false}
      display="photo" initials={`${firstName.charAt(0)}${lastName.charAt(0)}`} summary={summary} /> : summary}</section>
    <section className="panel"><h2>Organizational Information</h2>{profile && profile.owner === userId ? <EmployeeFields employee={profile.employee} /> : <p>Official employee information is currently unavailable or loading.</p>}</section>
    {userId && <><PersonalInformation key={userId} id={userId} /><EmployeeCorrections key={`correction-${userId}`} id={userId} /></>}
    <section className="panel"><h2>Account Security</h2>
      <Link className="team-navigation-button" to="/change-password">Change Password</Link>{userId && <OwnWorkEmailVerification key={userId} owner={userId} />}
    </section>
  </>;
}
