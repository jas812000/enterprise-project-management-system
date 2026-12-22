import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes } from 'react-router';
import { expect, it, vi } from 'vitest';
import { AssignedProjects, ProjectDetails, Projects } from './Projects';

const id = '12345678-1234-1234-1234-123456789abc';
const summary = { projectId: id, name: 'Project Alpha', status: 'PENDING_SETUP', startDate: '2027-01-01', endDate: null };
const overview = { ...summary, canReadDraft: false, canEditDraft: false, canReadOperational: false };
const json = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
function show(path: string, respond: (path: string) => Promise<Response>) {
  const fetcher = vi.fn(respond);
  vi.stubGlobal('fetch', fetcher);
  render(<MemoryRouter initialEntries={[path]}><Routes><Route path="/projects" element={<Projects />} /><Route path="/projects/:projectId" element={<ProjectDetails />} /><Route path="/" element={<AssignedProjects />} /></Routes></MemoryRouter>);
  return fetcher;
}
it('loads the scoped portfolio, submits filters, pages and opens a limited overview', async () => {
  const fetcher = show('/projects', url => {
    if (url.includes('/capabilities')) return json({ canCreate: false });
    if (url.includes('/overview')) return json(overview);
    if (url.includes('/setup-context')) return json({}, 403);
    if (url.includes('/count?')) return json({ total: 21 });
    return json([summary]);
  });
  const user = userEvent.setup();
  await screen.findByRole('link', { name: summary.name });
  const assigned = screen.getByRole('button', { name: 'Assigned Projects' });
  assigned.focus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Project Reports' })).toHaveFocus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Project Inbox' })).toHaveFocus();
  await user.type(screen.getByLabelText('Project Name'), 'Alpha & Beta');
  await user.selectOptions(screen.getByLabelText('Status'), 'PENDING_SETUP');
  await user.selectOptions(screen.getByLabelText('Sort By'), 'UPDATED');
  await user.click(screen.getByRole('button', { name: 'Search Projects' }));
  await waitFor(() => expect(fetcher.mock.calls.some(([url]) => url.includes('query=Alpha+%26+Beta') && url.includes('status=PENDING_SETUP') && url.includes('sort=UPDATED'))).toBe(true));
  await user.click(await screen.findByRole('button', { name: 'Next Projects' }));
  await screen.findByText('Page 2 · 21 matching projects');
  expect(screen.getByRole('button', { name: 'Next Projects' })).toBeDisabled();
  await user.click(screen.getByText('Jan 1, 2027'));
  expect(await screen.findByRole('heading', { name: summary.name })).toBeVisible();
  expect(screen.queryByText(/authorized to edit/)).not.toBeInTheDocument();
  expect(screen.queryByRole('heading', { name: 'Project Setup' })).not.toBeInTheDocument();
  expect(screen.getByRole('button', { name: 'Back to Projects' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url === '/api/projects/' + id)).toBe(false);
});
it('reads draft details only when authorized and clears previously shown data on denied reload', async () => {
  let revoked = false;
  const fetcher = show('/projects/' + id, url => {
    if (url.endsWith('/setup-context')) return json({}, 403);
    if (url.endsWith('/overview')) return revoked ? json({}, 403) : json({ ...overview, canReadDraft: true, canEditDraft: true });
    return json({ ...summary, description: 'Private draft description', version: 1 });
  });
  expect(await screen.findByText('Private draft description')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledWith('/api/projects/' + id, expect.objectContaining({ method: 'GET' }));
  revoked = true;
  await userEvent.click(screen.getByRole('button', { name: 'Reload Project' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('Private draft description')).not.toBeInTheDocument();
});
it('loads operational descriptions only through the operational endpoint', async () => {
  const fetcher = show('/projects/' + id, url => url.endsWith('/overview')
    ? json({ ...overview, status: 'PLANNED', canReadOperational: true }) : json({ ...summary, description: 'Operational description', version: 1 }));
  expect(await screen.findByText('Operational description')).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith('/api/projects/' + id + '/operational', expect.anything());
  expect(fetcher).not.toHaveBeenCalledWith('/api/projects/' + id, expect.anything());
});
it('uses only assistant discovery and detail APIs in the assigned workspace', async () => {
  let revoked = false;
  const fetcher = show('/', url => url.includes('assistant-projects?')
    ? json({ total: 1, projects: [summary] })
    : revoked ? json({}, 403) : json({ ...summary, description: 'Assistant description', version: 1, setupStatus: 'PENDING_SETUP', lifecycleStatus: null }));
  await userEvent.click(await screen.findByRole('button', { name: summary.name }));
  expect(await screen.findByText('Assistant description', { selector: 'p.project-description' })).toBeVisible();
  expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole('button',{name:'Propose Draft Changes'}));
  expect(screen.getByRole('textbox', { name: 'Description' })).toHaveValue('Assistant description');
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual(['/api/projects/assistant-projects?limit=20&offset=0', '/api/projects/' + id + '/assistant-project']);
  revoked = true;
  await userEvent.click(screen.getByRole('button', { name: 'Reload Assigned Projects' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('Assistant description', { selector: 'p.project-description' })).not.toBeInTheDocument();
  expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
});
it('rejects malformed direct project identifiers before HTTP', () => {
  const fetcher = show('/projects/invalid', () => json({}));
  expect(screen.getByRole('alert')).toHaveTextContent('Invalid project identifier');
  expect(fetcher).not.toHaveBeenCalled();
});
it('shows empty and unavailable portfolios without exposing management controls', async () => {
  show('/projects', url => url.includes('/capabilities') ? json({ canCreate: false }) : url.includes('/count?') ? json({ total: 0 }) : json([]));
  expect(await screen.findByText('No authorized projects on this page.')).toBeVisible();
  expect(screen.queryByText(/authorized to create/)).not.toBeInTheDocument();
});
it('does not render a denied portfolio as an empty successful result', async () => {
  show('/projects', () => json({}, 403));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByText('No authorized projects on this page.')).not.toBeInTheDocument();
});

it('opens the overview with scoped leadership and opens authorized sections directly', async () => {
  const fetcher = show('/projects', url => {
    if (url.endsWith('/capabilities')) return json({ canCreate: false });
    if (url.endsWith('/overview')) return json(overview);
    if (url.endsWith('/setup-context')) return json({ version: 1, canAppointPm: true, pmName: 'Taylor Manager', canAppointPad: true, padName: 'Cameron Assurance', teams: [] });
    if (url.includes('/setup-options?')) return json({ total: 0, items: [] });
    if (url.includes('/count?')) return json({ total: 1 });
    return json([summary]);
  });
  const user = userEvent.setup();
  const card = await screen.findByRole('link', { name: summary.name });
  screen.getByRole('button', { name: 'Clear Filters' }).focus();
  await user.tab();
  expect(card).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(await screen.findByText('Taylor Manager')).toBeVisible();
  expect(screen.getByText('Cameron Assurance')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Create New Project' })).not.toBeInTheDocument();
  screen.getByRole('button', { name: 'Reload Project' }).focus();
  await user.tab();
  expect(screen.getByRole('button', { name: 'Relationships' })).toHaveFocus();
  await user.keyboard('{Enter}');
  expect(await screen.findByRole('heading', { name: 'Current Appointments and Allocations' })).toBeVisible();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(true);
});

it('refuses an unauthorized project before loading leadership or edit controls', async () => {
  const fetcher = show('/projects/' + id, () => json({}, 403));
  expect(await screen.findByRole('alert')).toHaveTextContent('current authorization');
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(false);
});

it('creates a draft directly from the landing page and opens its overview', async () => {
  const fetcher = show('/projects', url => {
    if (url.endsWith('/capabilities')) return json({ canCreate: true });
    if (url === '/api/auth/csrf') return json({ headerName: 'X-CSRF-TOKEN', parameterName: '_csrf', token: 'test' });
    if (url === '/api/projects') return json({ projectId: id }, 201);
    if (url.endsWith('/overview')) return json(overview);
    if (url.endsWith('/setup-context')) return json({ version: 1, canEdit: true, canRead: true, teams: [] });
    if (url.includes('/count?')) return json({ total: 0 });
    return json([]);
  });
  const user = userEvent.setup();
  await user.click(await screen.findByRole('button', { name: 'Create New Project' }));
  await user.type(screen.getByLabelText('Project Name'), 'Project Alpha');
  await user.type(screen.getByLabelText('Description'), 'Acceptance project');
  await user.click(screen.getByRole('button', { name: 'Create Draft' }));
  expect(await screen.findByRole('heading', { name: summary.name })).toBeVisible();
  expect(await screen.findByRole('button', { name: 'Draft' })).toBeVisible();
  expect(fetcher).toHaveBeenCalledWith('/api/projects', expect.objectContaining({ method: 'POST' }));
});

it('does not load setup mutations for a finalized project', async () => {
  const fetcher = show('/projects/' + id, url => url.endsWith('/overview') ? json({ ...overview, status: 'PLANNED' }) : json({ management: [], teams: [] }));
  expect(await screen.findByRole('button', { name: 'Open Project Workflow' })).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Edit Project' })).not.toBeInTheDocument();
  expect(fetcher.mock.calls.some(([url]) => url.endsWith('/setup-context'))).toBe(false);
});
