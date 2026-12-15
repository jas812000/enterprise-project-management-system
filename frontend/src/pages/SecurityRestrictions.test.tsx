import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { SecurityRestrictions, SecurityAudit } from './SecurityRestrictions';
const json = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
const employee = { userId: 'employee', name: 'Fixture Employee', email: 'employee@example.invalid', active: true, archived: false, employmentStatus: 'ACTIVE', securityRestricted: false, version: 3, position: null, clearance: false };
it('does not offer a cleared analyst authority to lift a restriction', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({ canLift: false, matchingTotal: 1, employees: [{ ...employee, active: false, securityRestricted: true }] })));
  render(<SecurityRestrictions />);
  expect(await screen.findByText('Security restriction active')).toBeVisible();
  expect(screen.queryByRole('option', { name: 'Lift Security Restriction' })).not.toBeInTheDocument();
});
it('allows a manager to submit a confirmed restriction', async () => {
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(path === '/api/auth/csrf' ? json({ token: 'fixture', headerName: 'X-CSRF-TOKEN' }) : path.includes('security-restrictions?') ? json({ canLift: true, matchingTotal: 1, employees: [employee] }) : json({ code: 'APPLIED' })));
  vi.stubGlobal('fetch', fetcher);
  render(<SecurityRestrictions />);
  const user = userEvent.setup();
  await user.selectOptions(await screen.findByLabelText('Security Operation for Fixture Employee'), 'IMPOSE');
  await user.type(screen.getByLabelText('Security Operation Reason'), 'Fixture reason');
  await user.click(screen.getByLabelText('Confirm Security Operation'));
  await user.click(screen.getByRole('button', { name: 'Apply Security Operation' }));
  expect(await screen.findByText('Security operation applied.')).toBeVisible();
  expect(fetcher.mock.calls.some(([path]) => path === '/api/employees/employee/security-restriction')).toBe(true);
});
it('displays independent audit history without mutation controls', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(json({ matchingTotal: 1, events: [{ eventId: 'event', actorUserId: 'actor', targetUserId: 'target', operation: 'IMPOSE', outcome: 'APPLIED', reason: 'Fixture reason', occurredAt: '2026-01-01T12:00:00Z' }] })));
  render(<SecurityAudit />);
  expect(await screen.findByText('IMPOSE — APPLIED')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Apply Security Operation' })).not.toBeInTheDocument();
});
