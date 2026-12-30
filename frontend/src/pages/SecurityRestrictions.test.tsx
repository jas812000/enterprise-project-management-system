import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { SecurityRestrictions, SecurityAudit } from './SecurityRestrictions';
async function searchEmployee() {
  const user = userEvent.setup();
  await user.type(screen.getByLabelText('Search Employees'), 'Fixture');
  await user.click(screen.getByRole('button', { name: 'Search' }));
  return user;
}
const json = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
const employee = { userId: 'employee', name: 'Fixture Employee', email: 'employee@example.invalid', active: true, archived: false, employmentStatus: 'ACTIVE', securityRestricted: false, version: 3, position: null, clearance: false };
it('does not offer a cleared analyst authority to lift a restriction', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({ canLift: false, matchingTotal: 1, employees: [{ ...employee, active: false, securityRestricted: true }] })));
  render(<SecurityRestrictions />);
  await searchEmployee();
  expect(await screen.findByText('Security Restriction Active')).toBeVisible();
  expect(screen.queryByRole('option', { name: 'Lift Security Restriction' })).not.toBeInTheDocument();
});
it('allows a manager to submit a confirmed restriction', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path === '/api/auth/csrf' ? json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }) : path.includes('security-restrictions?') ? json({ canLift: true, matchingTotal: 1, employees: [employee] }) : json({ code: 'APPLIED' })));
  vi.stubGlobal('fetch', fetcher);
  render(<SecurityRestrictions />);
  const user = await searchEmployee();
  await user.selectOptions(await screen.findByLabelText('Security Operation for Fixture Employee'), 'IMPOSE');
  await user.type(screen.getByLabelText('Security Operation Reason'), 'Fixture reason');
  await user.click(screen.getByLabelText('Confirm Security Operation'));
  await user.click(screen.getByRole('button', { name: 'Apply Security Operation' }));
  expect(await screen.findByText('Security Restriction — Imposed.')).toBeVisible();
  expect(fetcher.mock.calls.some(([path]) => path === '/api/employees/employee/security-restriction')).toBe(true);
});
it('displays independent audit history without mutation controls', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({ matchingTotal: 1, events: [{ eventId: 'event', actorUserId: 'actor', targetUserId: 'target', operation: 'IMPOSE', outcome: 'APPLIED', reason: 'Fixture reason', occurredAt: '2026-01-01T12:00:00Z' }] })));
  render(<SecurityAudit />);
  expect(await screen.findByText('Security Restriction — Imposed')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Apply Security Operation' })).not.toBeInTheDocument();
});

it('labels the audit record and keeps UUIDs in a disclosure', async () => {
  const event={eventId:'one',actorUserId:'actor-id',targetUserId:'target-id',actorName:'Test Admin',targetName:'Test Auditor',
    operation:'APPOINT',outcome:'GRANTED',reason:'Approved',occurredAt:'2026-01-01T12:00:00Z'};
  vi.stubGlobal('fetch',vi.fn(async()=>json({matchingTotal:1,events:[event]})));
  render(<SecurityAudit/>);
  expect(await screen.findByText('Appointment — Granted')).toBeVisible();
  for (const [label,value] of [['Actor:',event.actorName],['Target:',event.targetName],['Reason:',event.reason],
    ['Actor ID:',event.actorUserId],['Target ID:',event.targetUserId]]) {
    const field=screen.getByText(label);
    expect(field.tagName).toBe('STRONG');
    expect(field.parentElement?.textContent).toBe(label+' '+value);
  }
  expect(screen.getByText('Test Admin')).toBeVisible();
  expect(screen.getByText('Test Auditor')).toBeVisible();
  expect(screen.getByText('1 event')).toBeVisible();
  expect(screen.queryByText('Previous')).toBeNull();
  expect(screen.getByText('actor-id')).not.toBeVisible();
  await userEvent.click(screen.getByText('View Technical Identifiers'));
  expect(screen.getByText('target-id')).toBeVisible();
});
it('paginates audit history with a labeled control group', async()=>{
  vi.stubGlobal('fetch',vi.fn(async()=>json({matchingTotal:21,events:[]})));
  render(<SecurityAudit/>);
  expect(await screen.findByRole('group',{name:'Audit pages'})).toHaveClass('team-pagination');
  await userEvent.click(screen.getByText('Next'));
  expect(await screen.findByText('Page 2')).toBeVisible();
  expect(screen.getByText('Next')).toBeDisabled();
  await userEvent.click(screen.getByText('Previous'));
  expect(await screen.findByText('Page 1')).toBeVisible();
});

it('requires a nonblank employee search and clears the results', async () => {
  const fetcher = vi.fn(async () => json({ canLift: true, matchingTotal: 1, employees: [employee] }));
  vi.stubGlobal('fetch', fetcher);
  render(<SecurityRestrictions />);
  expect(fetcher).not.toHaveBeenCalled();
  expect(screen.getByRole('button', {name:'Search'})).toBeDisabled();
  const user = await searchEmployee();
  expect(await screen.findByText(employee.email)).toBeVisible();
  await user.click(screen.getByRole('button',{name:'Clear Search'}));
  expect(screen.queryByText(employee.email)).toBeNull();
});
it('filters audit records before pagination', async () => {
  const fetcher = vi.fn<(path: string) => Promise<Response>>(async () => json({matchingTotal:0,events:[]}));
  vi.stubGlobal('fetch',fetcher);
  render(<SecurityAudit />);
  const user=userEvent.setup();
  await user.selectOptions(screen.getByLabelText('Event Type'),'LIFT');
  await user.selectOptions(screen.getByLabelText('Outcome'),'APPLIED');
  await user.selectOptions(screen.getByLabelText('Sort By'),'OLDEST');
  await user.click(screen.getByRole('button',{name:'Apply Filters'}));
  await screen.findByText('No matching audit events.');
  expect(fetcher.mock.calls.some(call=>String(call[0]).includes('operation=LIFT&outcome=APPLIED&sort=OLDEST'))).toBe(true);
});

it('separates employment and account status and accurately labels search audit records', async () => {
  vi.stubGlobal('fetch', vi.fn(async()=>json({canLift:true,matchingTotal:1,employees:[employee]})));
  const view=render(<SecurityRestrictions/>);
  await searchEmployee();
  expect(await screen.findByText('Employment: Active')).toBeVisible();
  expect(screen.getByText('Account:')).not.toBe(screen.getByText('Employment: Active'));
  view.unmount();
  vi.stubGlobal('fetch',vi.fn(async()=>json({matchingTotal:1,events:[{eventId:'search',actorUserId:'a',targetUserId:null,
    operation:'DIRECTORY',outcome:'APPLIED',reason:'Searched for: Sage — 1 matching employee(s)',occurredAt:'2026-12-10T12:00:00Z'}]})));
  render(<SecurityAudit/>);
  expect(await screen.findByText('Restrictions Search')).toBeVisible();
  expect(screen.getByText('Searched for: Sage — 1 matching employee(s)')).toBeVisible();
  expect(screen.getByText('Comment:')).toBeVisible();
  expect(screen.getByRole('button',{name:'Apply Filters'}).parentElement).toBe(screen.getByRole('button',{name:'Clear Filters'}).parentElement);
});
