import { request } from './client';

export const PROJECT_PAGE_SIZE = 20;
export const PROJECT_MAX_OFFSET = 10000;
export const projectStatuses = ['PENDING_SETUP', 'PLANNED', 'IN_PROGRESS', 'IN_REVIEW', 'RETURNED', 'DELIVERED', 'COMPLETED', 'ON_HOLD', 'CANCELLED'] as const;
export type ProjectStatus = typeof projectStatuses[number];
export type ProjectSummary = { projectId: string; name: string; status: ProjectStatus; startDate: string | null; endDate: string | null; taskCompletion?: number | null };
export type ProjectOverview = ProjectSummary & { viewerRead?: boolean; canManageViewers?: boolean; canManageStakeholders?: boolean; canReadTasks?: boolean; canReadDraft: boolean; canEditDraft: boolean; canReadOperational: boolean };
export type ProjectDescription = { projectId: string; name: string; description: string | null; startDate: string | null; endDate: string | null; version: number };
export type AssistantProject = ProjectDescription & { setupStatus: ProjectStatus; lifecycleStatus: ProjectStatus | null; taskCompletion?: number | null; taskStatusCounts?: Record<string,number> };
export type ProjectFilters = { query: string; status: ProjectStatus | ''; from: string; to: string; sort: 'NAME' | 'START' | 'UPDATED' };
export const defaultProjectFilters: ProjectFilters = { query: '', status: '', from: '', to: '', sort: 'NAME' };
export const projectStatusLabel = (status: string) => status.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ');
export const validProjectId = (id: string) => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
function params(filters: ProjectFilters, offset: number) {
  const result = new URLSearchParams({ sort: filters.sort, limit: String(PROJECT_PAGE_SIZE), offset: String(offset) });
  for (const [key, value] of Object.entries(filters)) if (value) result.set(key, value);
  return result.toString();
}
export type ViewerCandidate = {id:string;name:string;eligible:boolean;active:boolean;assigned:boolean};
export const projectsApi = {
  viewerCandidates: (id:string, query:string, offset:number, signal?:AbortSignal) => request<{total:number;viewers:ViewerCandidate[]}>(`/api/project-portfolio/${encodeURIComponent(id)}/viewers?${new URLSearchParams({query,limit:'20',offset:String(offset)})}`,{signal}),
  viewerAssignment: (id:string,target:string,enabled:boolean,reason:string) => request<{eventId:string;assigned:boolean}>(`/api/project-portfolio/${encodeURIComponent(id)}/viewers/${encodeURIComponent(target)}`,{method:'PUT',body:{enabled,reason}}),
  viewerProjects: async (offset:number,signal?:AbortSignal) => {
    const page=await request<{projects:ProjectSummary[];totalProjects:number}>(`/api/project-portfolio/dashboard?limit=${PROJECT_PAGE_SIZE}&offset=${offset}`,{signal});
    return {projects:page.projects,total:page.totalProjects};
  },
  portfolio: async (filters: ProjectFilters, offset: number, signal?: AbortSignal) => {
    const query = params(filters, offset);
    const [projects, count] = await Promise.all([
      request<ProjectSummary[]>(`/api/project-portfolio?${query}`, { signal }),
      request<{ total: number }>(`/api/project-portfolio/count?${query}`, { signal }),
    ]);
    return { projects, total: count.total };
  },
  capabilities: (signal?: AbortSignal) => request<{ canCreate: boolean; viewer?: boolean }>('/api/project-portfolio/capabilities', { signal }),
  overview: (id: string, signal?: AbortSignal) => request<ProjectOverview>(`/api/project-portfolio/${encodeURIComponent(id)}/overview`, { signal }),
  draft: (id: string, signal?: AbortSignal) => request<ProjectDescription>(`/api/projects/${encodeURIComponent(id)}`, { signal }),
  operational: (id: string, signal?: AbortSignal) => request<ProjectDescription>(`/api/projects/${encodeURIComponent(id)}/operational`, { signal }),
  assigned: (offset: number, signal?: AbortSignal) => request<{ projects: ProjectSummary[]; total: number; statusCounts?: Record<string,number> }>(`/api/projects/assistant-projects?limit=${PROJECT_PAGE_SIZE}&offset=${offset}`, { signal }),
  assistant: (id: string, signal?: AbortSignal) => request<AssistantProject>(`/api/projects/${encodeURIComponent(id)}/assistant-project`, { signal }),
};

export const deliveryStages = ['AWAITING_ASSURANCE','AWAITING_DELIVERY_ASSIGNMENT','DELIVERY_IN_PROGRESS','READY_FOR_DELIVERY','DELIVERED','ON_HOLD','CANCELLED'] as const;
export type DeliveryStage = typeof deliveryStages[number];
type DeliveryProject = ProjectSummary & {deliveryStage?: DeliveryStage | null};
type DashboardPage = {projects: DeliveryProject[]; totalProjects: number; deliveryCounts?: Record<string,number>};

// Read only existing server-authorized pages; fail closed on inconsistent pagination.
async function collectScoped<T extends {projectId:string}>(first:{projects:T[];total:number},size:number,fetchPage:(offset:number)=>Promise<{projects:T[];total:number}>) {
  if (!Number.isSafeInteger(first.total) || first.total<0) throw new Error('Invalid project count');
  const rows = new Map(first.projects.map(project=>[project.projectId,project]));
  for (let next=size;next<first.total;next+=size) {
    const page=await fetchPage(next);
    if (page.total!==first.total || !page.projects.length) throw new Error('Project data changed; reload');
    for (const project of page.projects) rows.set(project.projectId,project);
  }
  if (rows.size!==first.total) throw new Error('Project data changed; reload');
  return [...rows.values()];
}
export async function filteredAssignedProjects(status:ProjectStatus,offset:number,signal?:AbortSignal) {
  const first=await projectsApi.assigned(0,signal);
  if (first.total>PROJECT_MAX_OFFSET+PROJECT_PAGE_SIZE) throw new Error('Assigned project filter exceeds supported range');
  const rows=await collectScoped(first,PROJECT_PAGE_SIZE,next=>projectsApi.assigned(next,signal));
  const counts:Record<string,number>={...first.statusCounts};
  if (!first.statusCounts) for (const row of rows) counts[row.status]=(counts[row.status]??0)+1;
  const matching=rows.filter(project=>project.status===status);
  if (matching.length!==(counts[status]??0)) throw new Error('Project data changed; reload');
  return {...first,allTotal:first.total,statusCounts:counts,total:matching.length,projects:matching.slice(offset,offset+PROJECT_PAGE_SIZE)};
}
const dashboardPage=(offset:number,signal?:AbortSignal)=>request<DashboardPage>('/api/project-portfolio/dashboard?limit=50&offset='+offset,{signal});
export async function deliveryProjects(stage:DeliveryStage,signal?:AbortSignal) {
  const first=await dashboardPage(0,signal);
  if (!first.deliveryCounts) throw new Error('Delivery scope unavailable');
  const rows=await collectScoped({projects:first.projects,total:first.totalProjects},50,async offset=>{
    const page=await dashboardPage(offset,signal);
    return {projects:page.projects,total:page.totalProjects};
  });
  const matching=rows.filter(project=>project.deliveryStage===stage);
  if (matching.length!==(first.deliveryCounts[stage]??0)) throw new Error('Delivery data changed; reload');
  return matching;
}
export async function deliveryProject(id:string,signal?:AbortSignal) {
  const first=await dashboardPage(0,signal);
  if (!first.deliveryCounts) return null;
  // Stop when the individually authorized project is found.
  for (let offset=0;offset<first.totalProjects;offset+=50) {
    const page=offset===0?first:await dashboardPage(offset,signal);
    if (page.totalProjects!==first.totalProjects||!page.projects.length) throw new Error('Project data changed; reload');
    const match=page.projects.find(project=>project.projectId===id);
    if (match) return match.deliveryStage?match:null;
  }
  return null;
}
