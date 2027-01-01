import { request } from './client';

export type Definition = { deficiencyId?: string; title: string; description: string; priorityCode: string; startDate: string; dueDate: string };
export type Card = {
  task_id: string; title: string; priority_code: string; start_date: string; due_date: string;
  lifecycle_status_code: string; team_id: string; team_name: string; version: number;
  recovery_required?:boolean; participation_id?:string; blocked?:boolean; completed_by?:string;
  assignee_id: string | null; overdue: boolean; board_column: string; labels: { label_id: string; name: string }[];
};
export type Deficiency = { deficiency_id:string; event_id:string; required_correction:string };
export type ReviewTeam = {team_id:string; team_name:string; participation_id:string; canManage:boolean; reviewers:{id:string;name:string;lead:boolean}[]};
export type ReviewerHistoryPage = { total:number; events:{event_id:string; operation_code:'GRANT'|'REVOKE';
  reason:string; occurred_at:string; reviewer_name:string; actor_name:string}[] };
export type Detail = Pick<Card, 'task_id' | 'title' | 'priority_code' | 'start_date' | 'due_date' | 'version' | 'lifecycle_status_code'> &
  { deficiency_event_id?: string | null; participation_id: string; description: string | null };
const path = (project: string) => '/api/projects/' + encodeURIComponent(project) + '/tasks';
const item = (project: string, task: string) => path(project) + '/' + encodeURIComponent(task);
export const TASK_REPORT_PAGE_SIZE = 100;
export const taskApi = {
  reportMetrics: (project: string, signal: AbortSignal) =>
    request<{ total: number }>(path(project) + '/reports/metrics', { signal }),
  reportExport: (project: string, format: 'csv' | 'xlsx' | 'pdf', offset: number, signal: AbortSignal) =>
    request<Blob>(path(project) + '/reports/export' + (format === 'csv' ? '' : '/' + format)
      + '?limit=' + TASK_REPORT_PAGE_SIZE + '&offset=' + offset, { response: 'blob', signal }),
  page: (project: string, offset: number, signal: AbortSignal, query = "") =>
    request<{ cards: Card[]; total: number; reviewTeams?:ReviewTeam[]; openDeficiencies?:Deficiency[] }>(path(project) + '/board?limit=25&offset=' + offset + query, { signal }),
  reviewerHistory: (project:string, participation:string, limit:number, offset:number, signal:AbortSignal) =>
    request<ReviewerHistoryPage>(path(project) + '/reviewers/history?participationId=' +
      encodeURIComponent(participation) + '&limit=' + limit + '&offset=' + offset, {signal}),
  transition: (project: string, card: Card, operation: string) =>
    request(item(project, card.task_id) + '/lifecycle', { method: 'POST', body: { version: card.version, operation } }),
  read: (project: string, task: string, signal: AbortSignal) => request<Detail>(item(project, task), { signal }),
  create: (project: string, participationId: string, fields: Definition) =>
    request(path(project), { method: 'POST', body: { ...fields, participationId } }),
  update: (project: string, task: string, version: number, fields: Definition) =>
    request(item(project, task), { method: 'PUT', body: { ...fields, version } }),
  assign: (project: string, card: Card, command: { action: 'select' } | { action: 'assign'; assigneeId: string } | { action: 'reassign'; assigneeId: string; reason: string }) => {
    const { action, ...fields } = command;
    return request(item(project, card.task_id) + '/' + action, { method: 'POST', body: { version: card.version, ...fields } });
  },
};
