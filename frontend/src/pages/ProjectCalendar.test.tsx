import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { ProjectCalendar } from './ProjectCalendar';
import { calendarInstant, calendarTime, reminderOffset } from './CalendarTime';
import type { Calendar, Support } from '../api/projectSupport';

const project = 'alpha';
const path = '/api/projects/' + project + '/calendar';
const context: Support = { version: 7, actorId: 'manager', active: true, canCommunicate: false, canUpload: false,
  canAdministerRetention: false, canReport: false, canReadCalendar: true, calendarKinds: ['MILESTONE'], people: [],
  commentTargets: [], management: [], teams: [] };
const event = { item_id: 'event', operation_code: 'SCHEDULE', project_version: 6, title: 'Previous title',
  kind: 'MILESTONE', scheduled_on: '2027-01-10' };
const latest = { ...event, operation_code: 'SCHEDULE', project_version: 7, title: 'Updated title', scheduled_on: '2027-01-12' };
const calendar: Calendar = { version: 7, history: [event, latest], milestones: [] };
const json = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));
function show(scope = context, value = calendar) {
  const reload = vi.fn();
  const fetcher = vi.fn((url: string, init?: RequestInit) => {
    if (url === '/api/auth/csrf') return json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' });
    if (url === '/api/project-calendar-settings') return json({ timezone: 'America/Chicago' });
    if (url === path) return json(value);
    if (url.startsWith(path + '/') && init?.method === 'POST') return json({});
    return json({}, 404);
  });
  vi.stubGlobal('fetch', fetcher);
  render(<ProjectCalendar id={project} context={scope} reload={reload} />);
  return { fetcher, reload };
}

it('shows only the latest active event and retains protected read-only calendar access', async () => {
  show({ ...context, calendarKinds: [] }, { ...calendar, history: [...calendar.history, { ...event, item_id: 'cancelled', title: 'Cancelled event', operation_code: 'CANCEL' }] });
  expect(await screen.findByText('Updated title')).toBeVisible();
  expect(screen.getByText('Event Type:', {selector:'strong'}).parentElement).toHaveTextContent('Event Type: Milestone');
  expect(screen.getByText('Date:', {selector:'strong'}).parentElement).toHaveTextContent('Date: Tuesday, January 12, 2027');
  expect(screen.queryByText('Previous title')).not.toBeInTheDocument();
  expect(screen.queryByText('Cancelled event')).not.toBeInTheDocument();
  for (const name of ['Schedule Event', 'Reschedule', 'Cancel Event']) expect(screen.queryByRole('button', { name })).not.toBeInTheDocument();
});

it('rejects duplicate reminders, then submits the corrected time and exact calendar version', async () => {
  const { fetcher, reload } = show();
  const user = userEvent.setup();
  expect(await screen.findByText('Organizational time zone: America/Chicago')).toBeVisible();
  await user.click(await screen.findByRole('button', { name: 'Schedule Event' }));
  await user.selectOptions(screen.getByLabelText('Event Type'), 'MILESTONE');
  await user.type(screen.getByLabelText('Event Title'), 'Fixture event');
  fireEvent.change(screen.getByLabelText('Event Date'), { target: { value: '2027-01-15' } });
  await user.type(screen.getByLabelText('Event Time (Optional)'), '9am');
  await user.selectOptions(screen.getByLabelText('Unit 2'), 'days');
  await user.type(screen.getByLabelText('Reason'), 'Fixture timing');
  await user.click(screen.getByRole('button', { name: 'Save Calendar Event' }));
  expect(screen.getByRole('alert')).toHaveTextContent('Choose distinct reminder times');
  expect(fetcher.mock.calls.some(([url]) => url === path + '/schedule')).toBe(false);
  await user.selectOptions(screen.getByLabelText('Unit 2'), 'hours');
  await user.click(screen.getByRole('button', { name: 'Save Calendar Event' }));
  await waitFor(() => expect(reload).toHaveBeenCalledTimes(1));
  expect(fetcher).toHaveBeenCalledWith(path + '/schedule', expect.objectContaining({ method: 'POST', body: JSON.stringify({
    kind: 'MILESTONE', title: 'Fixture event', scheduledOn: '2027-01-15', reason: 'Fixture timing',
    scheduledAt: '2027-01-15T15:00:00.000Z', reminderMinutes: [1440, 60], version: 7,
  }) }));
});

it('cancels an existing event only after explicit confirmation with its ID and revision', async () => {
  const { fetcher, reload } = show();
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Cancel Event' }));
  const submit = screen.getByRole('button', { name: 'Cancel Updated title' });
  expect(submit).toBeDisabled();
  await user.type(screen.getByLabelText('Reason'), 'Fixture cancellation');
  await user.click(screen.getByRole('checkbox', { name: /Confirm cancel updated title/i }));
  await user.click(submit);
  await waitFor(() => expect(reload).toHaveBeenCalledTimes(1));
  expect(fetcher).toHaveBeenCalledWith(path + '/cancel', expect.objectContaining({ method: 'POST', body: JSON.stringify({ version: 7, itemId: 'event', reason: 'Fixture cancellation' }) }));
});

it('supports friendly 12/24 hour entry with the organizational time zone and DST', () => {
  const zone='America/Chicago';
  for(const time of ['0900','9am','09:00']) expect(calendarInstant('2027-01-15',time,zone)).toBe('2027-01-15T15:00:00.000Z');
  for(const time of ['330pm','3:30pm','1530']) expect(calendarInstant('2027-07-15',time,zone)).toBe('2027-07-15T20:30:00.000Z');
  expect(calendarTime('2027-07-15T20:30:00Z',zone)).toBe('15:30');
  expect(()=>calendarInstant('2027-03-14','230am',zone)).toThrow(/daylight saving/);
  expect(()=>calendarInstant('2027-11-07','130am',zone)).toThrow(/daylight saving/);
  expect(()=>calendarInstant('2027-01-15','2500',zone)).toThrow();
  expect(reminderOffset('2','days')).toBe(2880);
  expect(reminderOffset('1','hours')).toBe(60);
  expect(()=>reminderOffset('31','days')).toThrow();
});

 it.each([['12', /9:00 AM CST/], ['24', /09:00 CST/]])('honors saved clock %s for timed events', async (clock, expected) => {
  localStorage.setItem('epms-clock-manager', clock);
  try {
    show(context, {...calendar, history: [{...latest, scheduled_at:'2027-01-12T15:00:00Z', zone_name:'America/Chicago'}]});
    expect(await screen.findByText(expected)).toBeVisible();
    expect(screen.getByText('Time:', {selector:'strong'}).parentElement).toHaveTextContent(expected);
    expect(screen.getByRole('button',{name:'Reschedule'})).toHaveAttribute('data-intent','primary');
    expect(screen.getByRole('button',{name:'Cancel Event'})).toHaveAttribute('data-intent','danger');
  } finally { localStorage.removeItem('epms-clock-manager'); }
});
