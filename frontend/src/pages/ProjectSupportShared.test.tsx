import { act, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { ApiError } from '../api/client';
import { Button } from '../components/ui';
import { DecisionForm, Pagination, Result, useCommand, useResource } from './ProjectSupportShared';

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((done, fail) => { resolve = done; reject = fail; });
  return { promise, resolve, reject };
}
function Resource({ load }: { load: (signal: AbortSignal) => Promise<string> }) {
  const state = useResource(load);
  return <Result state={state}>{data => <p>{data}</p>}</Result>;
}

it('distinguishes loading from an authorization failure and never renders denied data', async () => {
  const response = deferred<string>();
  render(<Resource load={() => response.promise} />);
  expect(screen.getByRole('status')).toHaveTextContent('Loading');
  await act(async () => { response.reject(new ApiError(403)); await response.promise.catch(() => undefined); });
  expect(screen.getByRole('alert')).toHaveTextContent('unavailable within your current authorization');
  expect(screen.queryByRole('status')).not.toBeInTheDocument();
});

it('cancels an old keyed workspace read and ignores its late response', async () => {
  const old = deferred<string>(), current = deferred<string>();
  const oldLoad = vi.fn<(signal: AbortSignal) => Promise<string>>().mockReturnValue(old.promise);
  const { rerender } = render(<Resource key="old" load={oldLoad} />);
  const signal = oldLoad.mock.calls[0][0];
  rerender(<Resource key="new" load={() => current.promise} />);
  expect(signal.aborted).toBe(true);
  await act(async () => { current.resolve('Current scope'); await current.promise; });
  expect(screen.getByText('Current scope')).toBeVisible();
  await act(async () => { old.resolve('Old restricted scope'); await old.promise; });
  expect(screen.queryByText('Old restricted scope')).not.toBeInTheDocument();
  expect(screen.getByText('Current scope')).toBeVisible();
});

function Command({ action, reload }: { action: () => Promise<unknown>; reload: () => void }) {
  const command = useCommand(reload);
  return <><Button pending={command.busy} disabled={command.disabled} onClick={() => void command.run(action)}>Apply</Button>
    {command.error && <p role="alert">{command.error}</p>}</>;
}

it('blocks a duplicate pending command and refreshes once after confirmed success', async () => {
  const response = deferred<void>();
  const action = vi.fn(() => response.promise);
  const reload = vi.fn();
  render(<Command action={action} reload={reload} />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Apply' }));
  expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Apply' }));
  expect(action).toHaveBeenCalledTimes(1);
  expect(reload).not.toHaveBeenCalled();
  await act(async () => { response.resolve(undefined); await response.promise; });
  expect(reload).toHaveBeenCalledTimes(1);
  expect(screen.getByRole('button', { name: 'Apply' })).toBeEnabled();
});

it('locks a stale command until the workspace reloads, without automatically retrying', async () => {
  const action = vi.fn().mockRejectedValue(new ApiError(409));
  const reload = vi.fn();
  render(<Command action={action} reload={reload} />);
  const user = userEvent.setup();
  await user.click(screen.getByRole('button', { name: 'Apply' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('Reload before trying again.');
  expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Apply' }));
  expect(action).toHaveBeenCalledTimes(1);
  expect(reload).not.toHaveBeenCalled();
});

it('enforces candidate, reason category, confirmation and a nonblank reason before sending', async () => {
  const send = vi.fn();
  render(<DecisionForm decision={{ title: 'Approve', path: '/fixture', body: { version: 7 },
    options: [{ id: 'candidate', name: 'Candidate A' }], targetKey: 'candidateId', targetLabel: 'Candidate',
    reasonCodes: [{ id: 'verified', name: 'Verified' }], confirmation: true }} disabled={false} send={send} />);
  const user = userEvent.setup();
  expect(screen.getByRole('button', { name: 'Approve' })).toBeDisabled();
  await user.selectOptions(screen.getByLabelText('Candidate'), 'candidate');
  await user.selectOptions(screen.getByLabelText('Reason Category'), 'verified');
  await user.type(screen.getByRole('textbox', { name: 'Reason' }), '   ');
  await user.click(screen.getByRole('checkbox', { name: 'Confirm approve' }));
  await user.click(screen.getByRole('button', { name: 'Approve' }));
  expect(send).not.toHaveBeenCalled();
  await user.clear(screen.getByRole('textbox', { name: 'Reason' }));
  await user.type(screen.getByRole('textbox', { name: 'Reason' }), ' Verified evidence ');
  await user.click(screen.getByRole('button', { name: 'Approve' }));
  expect(send).toHaveBeenCalledTimes(1);
  expect(send).toHaveBeenCalledWith({ version: 7, reason: 'Verified evidence', candidateId: 'candidate', reasonCode: 'verified' });
});

it('honors provided pagination boundaries with keyboard-operable controls', async () => {
  const change = vi.fn();
  const user = userEvent.setup();
  const { rerender } = render(<Pagination offset={0} size={20} onPage={change} />);
  expect(screen.getByRole('button', { name: 'Previous Page' })).toBeDisabled();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Next Page' })).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(change).toHaveBeenCalledWith(20);
  rerender(<Pagination offset={20} size={3} onPage={change} />);
  expect(screen.getByText('Page 2')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Next Page' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Previous Page' }));
  expect(change).toHaveBeenLastCalledWith(0);
});
