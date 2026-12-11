import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { expect, it, vi } from 'vitest';
import { App } from './App';
import { Field } from '../components/ui';
function show(path = '/') { render(<MemoryRouter initialEntries={[path]}><App /></MemoryRouter>); }
it('renders layout and navigates', async () => { show(); expect(screen.getByRole('heading', { name: 'Welcome to EPMS' })).toBeVisible(); await userEvent.click(screen.getByRole('link', { name: 'About' })); expect(screen.getByRole('heading', { name: 'About EPMS' })).toBeVisible(); expect(screen.getByRole('link', { name: 'About' })).toHaveAttribute('aria-current', 'page'); });
it('provides a not found route', () => { show('/unknown'); expect(screen.getByRole('heading', { name: 'Page not found' })).toBeVisible(); });
it('provides an accessible field label', () => { render(<Field id="example" label="Example" />); expect(screen.getByRole('textbox', { name: 'Example' })).toBeVisible(); });
it('reports reachable unauthenticated backend', async () => { vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(new Response(JSON.stringify({ token: 'test', headerName: 'X-CSRF-TOKEN' }))).mockResolvedValueOnce(new Response(null, { status: 401 }))); show(); await userEvent.click(screen.getByRole('button', { name: 'Check connection' })); expect(await screen.findByText('Backend reachable; no authenticated session.')).toBeVisible(); });
it('reports connection failure', async () => { vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new Error('offline'))); show(); await userEvent.click(screen.getByRole('button', { name: 'Check connection' })); expect(await screen.findByRole('alert')).toHaveTextContent('Unable to verify backend connectivity.'); });
