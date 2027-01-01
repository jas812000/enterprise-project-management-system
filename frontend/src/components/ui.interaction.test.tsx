import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { Button, Field } from './ui';

it('associates a field with its accessible name, help and native required validation', async () => {
  const submit = vi.fn();
  render(<form onSubmit={event => { event.preventDefault(); submit(); }}>
    <Field id="reference" label="Reference" required aria-describedby="reference-help" />
    <p id="reference-help">Use the assigned reference.</p>
    <Button type="submit">Submit</Button>
  </form>);
  const user = userEvent.setup();
  const field = screen.getByRole('textbox', { name: 'Reference' });
  expect(field).toBeRequired();
  expect(field).toHaveAccessibleDescription('Use the assigned reference.');
  await user.click(screen.getByRole('button', { name: 'Submit' }));
  expect(submit).not.toHaveBeenCalled();
  await user.click(screen.getByText('Reference', { selector: 'label' }));
  expect(field).toHaveFocus();
  await user.type(field, 'Fixture reference');
  await user.keyboard('{Enter}');
  expect(submit).toHaveBeenCalledTimes(1);
});

it('keeps a disabled field and confirmed action out of keyboard traversal', async () => {
  const submit = vi.fn();
  render(<form onSubmit={event => { event.preventDefault(); submit(); }}>
    <Field id="read-only" label="Unavailable field" disabled />
    <Button type="submit" saved>Save</Button>
    <Button>Cancel</Button>
  </form>);
  const user = userEvent.setup();
  expect(screen.getByRole('textbox', { name: 'Unavailable field' })).toBeDisabled();
  const saved = screen.getByRole('button', { name: 'Saved' });
  expect(saved).toBeDisabled();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Cancel' })).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(submit).not.toHaveBeenCalled();
});
