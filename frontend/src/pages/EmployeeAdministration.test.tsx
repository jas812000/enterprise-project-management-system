import { render, screen } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import userEvent from '@testing-library/user-event';
import { EmploymentAdministration } from './EmployeeAdministration';
import type { Employee } from '../api/employees';
import { validWorkEmail } from '../api/workEmail';
import { Status } from '../components/ui';
import { NOTIFICATION_PAGE_SIZE } from '../api/teams';
it('rejects incomplete domains and preserves fixture domains', () => {
  expect(validWorkEmail('browser-onboard3@example')).toBe(false);
  expect(validWorkEmail('name@example.invalid')).toBe(true);
  expect(validWorkEmail('name@example.com')).toBe(true);
  expect(validWorkEmail('a..b@example.com')).toBe(false);
  expect(validWorkEmail('a@-example.com')).toBe(false);
});
it('marks positive feedback green and negative feedback red without changing neutral messages', () => {
  render(<><Status success>Created</Status><Status error>Rejected</Status><Status>Loading</Status></>);
  expect(screen.getByText('Created')).toHaveAttribute('data-tone','success');
  expect(screen.getByText('Rejected')).toHaveAttribute('data-tone','error');
  expect(screen.getByText('Loading')).toHaveAttribute('data-tone','neutral');
  expect(NOTIFICATION_PAGE_SIZE).toBe(5);
});

it('explains duplicate pending requests without claiming employment was changed', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation((path: string) => Promise.resolve(path.endsWith('/csrf') ? new Response(JSON.stringify({ headerName: 'X-CSRF-TOKEN', token: 'fixture' })) : new Response(JSON.stringify({ code: 'CONFLICT' }), { status: 409, headers: { 'Content-Type': 'application/json' } }))));
  const saved = vi.fn();
  render(<EmploymentAdministration employee={{ userId: 'one', version: 1, employmentStatus: 'ACTIVE' } as Employee} requestOnly saved={saved} />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Request Employment Change' }));
  await user.selectOptions(screen.getByLabelText('Employment Operation'), 'SUSPEND');
  const warning = screen.getByText('Access, existing roles and Team duties will be revoked. Resolve leadership and direct-report obligations before proceeding.');
  expect(warning).toHaveAttribute('role', 'alert');
  expect(warning).toHaveAttribute('data-tone', 'warning');
  await user.type(screen.getByLabelText('Employment Change Reason'), 'Fixture');
  await user.click(screen.getByLabelText('Confirm This Operation'));
  await user.click(screen.getByRole('button', { name: 'Submit Employment Request' }));
  const error = await screen.findByText('An employment request is already pending for this employee. Resolve it before submitting another.');
  expect(error).toHaveAttribute('role', 'alert');
  expect(error).toHaveAttribute('data-tone', 'error');
  expect(warning).toBeVisible();
  expect(saved).not.toHaveBeenCalled();
});
