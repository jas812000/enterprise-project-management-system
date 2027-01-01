import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { ProjectReports } from './ProjectReporting';
import { downloadFile } from '../api/projectSupport';

vi.mock('../api/projectSupport', async importOriginal => ({
  ...await importOriginal<typeof import('../api/projectSupport')>(),
  downloadFile: vi.fn(),
}));

const path = '/api/project-portfolio';
const project = { projectId: 'alpha', name: 'Project Alpha', status: 'IN_PROGRESS', startDate: '2027-01-01', endDate: '2027-01-31' };
const json = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));
function show(respond?: (url: string) => Promise<Response>) {
  const fetcher = vi.fn((url: string) => {
    if (respond) return respond(url);
    if (url.startsWith(path + '/metrics?')) return json({ total: 1, overdue: 0 });
    if (url.startsWith(path + '?')) return json([project]);
    return json({}, 404);
  });
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter><ProjectReports /></MemoryRouter>);
  return fetcher;
}

it('uses the same applied filter and offset for protected report metrics and rows', async () => {
  const fetcher = show();
  const user = userEvent.setup();
  expect(await screen.findByRole('link', { name: 'Project Alpha' })).toHaveAttribute('href', '/projects/alpha');
  await user.type(screen.getByLabelText('Project Name'), ' Alpha & review ');
  await user.selectOptions(screen.getByLabelText('Status'), 'IN_PROGRESS');
  fireEvent.change(screen.getByLabelText('From Date'), { target: { value: '2027-01-01' } });
  fireEvent.change(screen.getByLabelText('To Date'), { target: { value: '2027-01-31' } });
  await user.click(screen.getByRole('button', { name: 'Apply Report Filters' }));
  const expected = new URLSearchParams({ query: 'Alpha & review', status: 'IN_PROGRESS', from: '2027-01-01', to: '2027-01-31', sort: 'NAME', limit: '20', offset: '0' });
  await waitFor(() => expect(fetcher.mock.calls.map(([url]) => url)).toContain(path + '/metrics?' + expected));
  expect(fetcher.mock.calls.map(([url]) => url)).toContain(path + '?' + expected);
  await screen.findByRole('link', { name: 'Project Alpha' });
  await user.click(screen.getByRole('button', { name: 'Clear Filters' }));
  await waitFor(() => expect(fetcher.mock.calls.filter(([url]) => url === path + '?sort=NAME&limit=20&offset=0')).toHaveLength(2));
  expect(screen.getByLabelText('Project Name')).toHaveValue('');
  expect(screen.getByLabelText('Status')).toHaveValue('');
});

it('rejects inverted report dates without contacting the server', async () => {
  const fetcher = show();
  await screen.findByRole('link', { name: 'Project Alpha' });
  fireEvent.change(screen.getByLabelText('From Date'), { target: { value: '2027-02-01' } });
  fireEvent.change(screen.getByLabelText('To Date'), { target: { value: '2027-01-01' } });
  await userEvent.click(screen.getByRole('button', { name: 'Apply Report Filters' }));
  expect(screen.getByRole('alert')).toHaveTextContent('Select a valid date range.');
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it.each([['CSV', '', 'csv'], ['XLSX', '/xlsx', 'xlsx'], ['PDF', '/pdf', 'pdf']] as const)('requests the protected %s export for the applied report', async (label, suffix, extension) => {
  vi.mocked(downloadFile).mockClear();
  const fetcher = show(url => {
    if (url.startsWith(path + '/metrics?')) return json({ total: 1 });
    if (url.startsWith(path + '?')) return json([project]);
    if (url.startsWith(path + '/export' + suffix + '?')) return Promise.resolve(new Response('fixture export', { headers: { 'Content-Type': 'application/octet-stream' } }));
    return json({}, 404);
  });
  await screen.findByRole('link', { name: 'Project Alpha' });
  await userEvent.click(screen.getByRole('button', { name: 'Export ' + label }));
  await waitFor(() => expect(downloadFile).toHaveBeenCalledWith(expect.objectContaining({ size: 14 }), 'project-portfolio.' + extension));
  expect(fetcher.mock.calls.map(([url]) => url)).toContain(path + '/export' + suffix + '?sort=NAME&limit=20&offset=0');
});

it('withholds all report data and export controls when one protected read is denied', async () => {
  show(url => url.startsWith(path + '/metrics?') ? json({}, 403) : json([project]));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.queryByRole('link', { name: 'Project Alpha' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Export CSV' })).not.toBeInTheDocument();
});

it('requests team workload using date filters without project-name or project-status filters', async () => {
  const fetcher = show(url => {
    if (url.startsWith(path + '/metrics?')) return json({ total: 1 });
    if (url.startsWith(path + '/team-workload?')) return json([{ teamId: 'dev', teamName: 'Development Alpha', status: 'IN_PROGRESS', projects: 1 }]);
    return json([project]);
  });
  await screen.findByRole('link', { name: 'Project Alpha' });
  const user = userEvent.setup();
  await user.type(screen.getByLabelText('Project Name'), 'Alpha');
  await user.selectOptions(screen.getByLabelText('Status'), 'IN_PROGRESS');
  fireEvent.change(screen.getByLabelText('From Date'), { target: { value: '2027-01-01' } });
  fireEvent.change(screen.getByLabelText('To Date'), { target: { value: '2027-01-31' } });
  await user.click(screen.getByRole('button', { name: 'Apply Report Filters' }));
  await screen.findByRole('link', { name: 'Project Alpha' });
  await user.click(screen.getByRole('button', { name: 'Team Workload' }));
  expect(await screen.findByText('Development Alpha — In Progress: 1 project')).toBeVisible();
  expect(fetcher.mock.calls.map(([url]) => url)).toContain(path + '/team-workload?from=2027-01-01&to=2027-01-31&sort=NAME&limit=20&offset=0');
  expect(screen.queryByRole('button', { name: 'Export CSV' })).not.toBeInTheDocument();
});
