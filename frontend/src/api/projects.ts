import { request } from './client';

export const PROJECT_PAGE_SIZE = 20;
export const PROJECT_MAX_OFFSET = 10000;
export const projectStatuses = ['PENDING_SETUP', 'PLANNED', 'IN_PROGRESS', 'IN_REVIEW', 'RETURNED', 'DELIVERED', 'COMPLETED', 'ON_HOLD', 'CANCELLED'] as const;
export type ProjectStatus = typeof projectStatuses[number];
export type ProjectSummary = { projectId: string; name: string; status: ProjectStatus; startDate: string | null; endDate: string | null };
export type ProjectOverview = ProjectSummary & { canReadDraft: boolean; canEditDraft: boolean; canReadOperational: boolean };
export type ProjectDescription = { projectId: string; name: string; description: string | null; startDate: string | null; endDate: string | null; version: number };
export type AssistantProject = ProjectDescription & { setupStatus: ProjectStatus; lifecycleStatus: ProjectStatus | null };
export type ProjectFilters = { query: string; status: ProjectStatus | ''; from: string; to: string; sort: 'NAME' | 'START' | 'UPDATED' };
export const defaultProjectFilters: ProjectFilters = { query: '', status: '', from: '', to: '', sort: 'NAME' };
export const projectStatusLabel = (status: string) => status.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ');
export const validProjectId = (id: string) => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
function params(filters: ProjectFilters, offset: number) {
  const result = new URLSearchParams({ sort: filters.sort, limit: String(PROJECT_PAGE_SIZE), offset: String(offset) });
  for (const [key, value] of Object.entries(filters)) if (value) result.set(key, value);
  return result.toString();
}
export const projectsApi = {
  portfolio: async (filters: ProjectFilters, offset: number, signal?: AbortSignal) => {
    const query = params(filters, offset);
    const [projects, count] = await Promise.all([
      request<ProjectSummary[]>(`/api/project-portfolio?${query}`, { signal }),
      request<{ total: number }>(`/api/project-portfolio/count?${query}`, { signal }),
    ]);
    return { projects, total: count.total };
  },
  capabilities: (signal?: AbortSignal) => request<{ canCreate: boolean }>('/api/project-portfolio/capabilities', { signal }),
  overview: (id: string, signal?: AbortSignal) => request<ProjectOverview>(`/api/project-portfolio/${encodeURIComponent(id)}/overview`, { signal }),
  draft: (id: string, signal?: AbortSignal) => request<ProjectDescription>(`/api/projects/${encodeURIComponent(id)}`, { signal }),
  operational: (id: string, signal?: AbortSignal) => request<ProjectDescription>(`/api/projects/${encodeURIComponent(id)}/operational`, { signal }),
  assigned: (offset: number, signal?: AbortSignal) => request<{ projects: ProjectSummary[]; total: number }>(`/api/projects/assistant-projects?limit=${PROJECT_PAGE_SIZE}&offset=${offset}`, { signal }),
  assistant: (id: string, signal?: AbortSignal) => request<AssistantProject>(`/api/projects/${encodeURIComponent(id)}/assistant-project`, { signal }),
};
