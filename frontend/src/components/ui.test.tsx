import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { Button } from './ui';

it('uses explicit action intents without changing native submit semantics', () => {
  render(<><Button type="submit">Save</Button><Button intent="secondary">Cancel</Button><Button intent="success">Approve</Button><Button intent="danger">Reject</Button><Button intent="warning">Suspend</Button></>);
  expect(screen.getByRole('button', { name: 'Save' })).toHaveAttribute('data-intent', 'primary');
  expect(screen.getByRole('button', { name: 'Save' })).toHaveAttribute('type', 'submit');
  expect(screen.getByRole('button', { name: 'Cancel' })).toHaveAttribute('data-intent', 'secondary');
  expect(screen.getByRole('button', { name: 'Cancel' })).toHaveAttribute('type', 'button');
  expect(screen.getByRole('button', { name: 'Approve' })).toHaveAttribute('data-intent', 'success');
  expect(screen.getByRole('button', { name: 'Reject' })).toHaveAttribute('data-intent', 'danger');
  expect(screen.getByRole('button', { name: 'Suspend' })).toHaveAttribute('data-intent', 'warning');
});

it('shows saved only after explicit confirmation and blocks pending duplicates', async () => {
  const click = vi.fn();
  const { rerender } = render(<Button onClick={click}>Save</Button>);
  await userEvent.click(screen.getByRole('button', { name: 'Save' }));
  expect(click).toHaveBeenCalledTimes(1);
  expect(screen.getByRole('button', { name: 'Save' })).toHaveAttribute('data-state', 'idle');
  rerender(<Button pending pendingLabel="Saving…" onClick={click}>Save</Button>);
  const pending = screen.getByRole('button', { name: 'Saving…' });
  expect(pending).toBeDisabled();
  expect(pending).toHaveAttribute('aria-busy', 'true');
  await userEvent.click(pending);
  expect(click).toHaveBeenCalledTimes(1);
  rerender(<Button onClick={click}>Save</Button>);
  expect(screen.queryByRole('button', { name: 'Saved' })).not.toBeInTheDocument();
  rerender(<Button saved onClick={click}>Save</Button>);
  expect(screen.getByRole('button', { name: 'Saved' })).toHaveAttribute('data-state', 'saved');
  rerender(<Button onClick={click}>Save</Button>);
  expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
});
