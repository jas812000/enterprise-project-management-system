import { fireEvent, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { EmployeeIdentity, preparePhoto, CorrectionList } from './EmployeeIdentity';

const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });
const identity = { version: 3, middleName: null, dateOfBirth: null, photo: null };
const csrf = { headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'fixture' };

it('reports HTTP 413 explicitly and does not claim that the photo was saved', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation((path: string) => Promise.resolve(
    path.endsWith('/csrf') ? json(csrf) : path.endsWith('/photo') ? json({}, 413) : json(identity))));
  const user = userEvent.setup();
  render(<EmployeeIdentity id="fixture" management={false} display="photo" />);
  await user.click(await screen.findByRole('button', { name: 'Add Photograph' }));
  const input = screen.getByLabelText<HTMLInputElement>('Profile Photograph');
  await user.upload(input, new File(['fixture'], 'large.png', { type: 'image/png' }));
  const form = input.closest('form');
  if (!form) throw new Error('Photograph form missing');
  fireEvent.submit(form);
  expect(await screen.findByText(/server rejected the photograph because the upload exceeds/)).toBeVisible();
  expect(screen.queryByText('Profile photograph saved successfully.')).not.toBeInTheDocument();
});

it('tries the alternate native image decoder when createImageBitmap cannot read HEIC', async () => {
  const bitmap = vi.fn().mockRejectedValue(new Error('Unsupported decoder'));
  vi.stubGlobal('createImageBitmap', bitmap);
  const create = vi.fn(() => 'blob:fixture');
  const revoke = vi.fn();
  const originalURL = globalThis.URL;
  class FixtureURL extends originalURL {
    static createObjectURL = create;
    static revokeObjectURL = revoke;
  }
  vi.stubGlobal('URL', FixtureURL);
  const decode = vi.fn().mockResolvedValue(undefined);
  class FixtureImage {
    src = '';
    naturalWidth = 1254;
    naturalHeight = 1254;
    decode = decode;
  }
  vi.stubGlobal('Image', FixtureImage);
  const draw = vi.fn();
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    fillStyle: '', fillRect: vi.fn(), drawImage: draw,
  } as unknown as CanvasRenderingContext2D);
  vi.spyOn(HTMLCanvasElement.prototype, 'toBlob').mockImplementation(callback => callback(new Blob(['jpeg'], { type: 'image/jpeg' })));
  const result = await preparePhoto(new File(['heic'], 'phone.heic', { type: 'image/heic' }));
  expect(bitmap).toHaveBeenCalledOnce();
  expect(decode).toHaveBeenCalledOnce();
  expect(draw).toHaveBeenCalledOnce();
  expect(result).toMatchObject({ name: 'profile.jpg', type: 'image/jpeg' });
  expect(revoke).toHaveBeenCalledWith('blob:fixture');
});

it('shows decision colors and moves to the second page only at six visible requests', async () => {
  const request = (i: number, status: string) => ({ requestId: String(i), field: 'lastName', requestedValue: 'Fixture', reason: 'Fixture',
    createdAt: '2026-12-14T12:00:00Z', status, reviewReason: null, reviewedAt: null });
  const first = Array.from({ length: 5 }, (_, i) => request(i, i === 0 ? 'APPROVED' : i === 1 ? 'DECLINED' : 'PENDING'));
  const fetcher = vi.fn().mockImplementation((path: string) => Promise.resolve(json({ total: 6,
    requests: path.endsWith('offset=5') ? [request(5, 'APPROVED')] : first })));
  vi.stubGlobal('fetch', fetcher);
  const user = userEvent.setup(); render(<CorrectionList id="fixture" management />);
  expect(await screen.findByText('Approved')).toHaveAttribute('data-positive', 'true');
  expect(screen.getByText('Declined')).toHaveAttribute('data-positive', 'false');
  expect(screen.getAllByText('Pending')[0]).toHaveClass('correction-pending-status');
  expect(screen.getByText('1–5 of 6')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Previous' })).toBeDisabled();
  await user.click(screen.getByRole('button', { name: 'Next' }));
  expect(await screen.findByText('6–6 of 6')).toBeVisible();
  expect(screen.getByRole('button', { name: 'Next' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Previous' })).toBeEnabled();
});

it('hides pagination when there are no correction requests', async () => {
  vi.stubGlobal('fetch', vi.fn().mockImplementation(() => Promise.resolve(json({ total: 0, requests: [] }))));
  render(<CorrectionList id="fixture" management />);
  expect(await screen.findByText('No correction requests.')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Previous' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Next' })).not.toBeInTheDocument();
});
