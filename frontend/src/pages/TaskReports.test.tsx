import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { TaskReports } from './TaskReports';
import { downloadFile } from '../api/projectSupport';

vi.mock('../api/projectSupport', async importOriginal => ({
  ...await importOriginal<typeof import('../api/projectSupport')>(),
  downloadFile: vi.fn(),
}));

const path = '/api/projects/alpha/tasks/reports';
function show(total = 205, metricsStatus = 200, exportStatus = 200) {
  vi.mocked(downloadFile).mockClear();
  const fetcher = vi.fn(async (url: string) => {
    if (url === path + '/metrics') return Response.json({ total }, { status: metricsStatus });
    if (url.startsWith(path + '/export')) return new Response('fixture export', { status: exportStatus });
    return Response.json({}, { status: 404 });
  });
  vi.stubGlobal('fetch', fetcher);
  render(<TaskReports project="alpha" />);
  return fetcher;
}

it.each([['CSV', '', 'csv'], ['XLSX', '/xlsx', 'xlsx'], ['PDF', '/pdf', 'pdf']] as const)(
  'downloads the authorized %s task page', async (label, suffix, extension) => {
    const fetcher = show();
    const user = userEvent.setup();
    expect(fetcher).not.toHaveBeenCalled();
    await user.click(screen.getByRole('button', { name: 'Open Task Reports' }));
    await user.click(await screen.findByRole('button', { name: 'Next Page' }));
    expect(screen.getByText('Tasks 101–200 of 205')).toBeVisible();
    await user.click(screen.getByRole('button', { name: 'Export ' + label }));
    await waitFor(() => expect(downloadFile).toHaveBeenCalledWith(expect.objectContaining({ size: 14 }), 'task-report.' + extension));
    expect(fetcher.mock.calls.map(([url]) => url)).toContain(path + '/export' + suffix + '?limit=100&offset=100');
  },
);

it('honors page boundaries and resets pagination on refresh', async () => {
  const fetcher = show();
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Open Task Reports' }));
  const next = await screen.findByRole('button', { name: 'Next Page' });
  expect(screen.getByRole('button', { name: 'Previous Page' })).toBeDisabled();
  await user.click(next);
  await user.click(next);
  expect(next).toBeDisabled();
  expect(screen.getByText('Tasks 201–205 of 205')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Previous Page' }));
  expect(screen.getByText('Page 2')).toBeVisible();
  await user.click(screen.getByRole('button', { name: 'Refresh Task Report' }));
  expect(await screen.findByText('Page 1')).toBeVisible();
  expect(fetcher.mock.calls.filter(([url]) => url === path + '/metrics')).toHaveLength(2);
});

it('permits an authorized empty export without additional pages', async () => {
  show(0);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Open Task Reports' }));
  expect(await screen.findByText('No matching tasks.')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Previous Page' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Next Page' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Export CSV' }));
  await waitFor(() => expect(downloadFile).toHaveBeenCalledTimes(1));
});

it('withholds export controls when report metrics are forbidden', async () => {
  const fetcher = show(0, 403);
  await userEvent.click(screen.getByRole('button', { name: 'Open Task Reports' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.queryByRole('button', { name: 'Export CSV' })).toBeNull();
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual([path + '/metrics']);
  expect(downloadFile).not.toHaveBeenCalled();
});

it('does not download a forbidden response and disables exports until refreshed', async () => {
  show(1, 200, 403);
  await userEvent.click(screen.getByRole('button', { name: 'Open Task Reports' }));
  await userEvent.click(await screen.findByRole('button', { name: 'Export PDF' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.getByRole('button', { name: 'Export CSV' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Export XLSX' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Export PDF' })).toBeDisabled();
  expect(downloadFile).not.toHaveBeenCalled();
});

it('prevents duplicate downloads and cancels an in-flight export when closed', async () => {
  vi.mocked(downloadFile).mockClear();
  let complete: (response: Response) => void = () => undefined;
  const deferred = new Promise<Response>(resolve => { complete = resolve; });
  const fetcher = vi.fn((url: string, init: RequestInit) => {
    if (url === path + '/metrics') return Promise.resolve(Response.json({ total: 1 }));
    expect(init.method).toBe('GET');
    return deferred;
  });
  vi.stubGlobal('fetch', fetcher);
  render(<TaskReports project="alpha" />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Open Task Reports' }));
  await user.click(await screen.findByRole('button', { name: 'Export PDF' }));
  expect(screen.getByRole('button', { name: 'Export CSV' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Next Page' })).toBeDisabled();
  const exportCall = fetcher.mock.calls.find(([url]) => url.includes('/export'));
  expect(exportCall?.[1].signal?.aborted).toBe(false);
  await user.click(screen.getByRole('button', { name: 'Close Task Reports' }));
  expect(exportCall?.[1].signal?.aborted).toBe(true);
  await act(async () => {
    complete(new Response('fixture export'));
    await deferred;
  });
  expect(downloadFile).not.toHaveBeenCalled();
});
