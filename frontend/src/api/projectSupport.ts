import { request } from './client';

export type Person = { id: string; name: string };
export type Alternate = { assignmentId: string; userId: string; name: string; priority: number; eligible: boolean };
export type Management = {
  scope: 'PM' | 'PAD'; incumbentAssignmentId: string | null; incumbentName: string | null; assignmentType: string | null;
  alternates: Alternate[]; candidates: (Person & { canDesignate: boolean; canReplace: boolean })[]; canActivate: boolean;
};
export type Team = { participationId: string; name: string; kind: string; replacements: Person[]; canRemove: boolean };
export type Support = {
  version: number; actorId: string; active: boolean; canCommunicate: boolean; canUpload: boolean;
  canAdministerRetention: boolean; canReport: boolean; canReadCalendar: boolean;
  calendarKinds: string[]; people: Person[]; commentTargets: (Person & {kind:string;people:Person[]})[]; management: Management[]; teams: Team[];
};
export type Attachment = { attachmentId: string; filename: string; mediaType: string; size: number; status: string };
export type Retention = { held: boolean; eligibleAt: string | null; status: string };
export type Communication = { eventId: string; authorId: string; body: string; occurredAt: string; previousId?: string; replyToId?: string; correctionReason?: string; read?: boolean; archived?: boolean; scope?: string };
export type CalendarItem = { item_id: string; operation_code: string; project_version: number; title: string; kind: string; scheduled_on: string; scheduled_at?: string; zone_name?: string; reminder_minutes?: number[] };
export type Calendar = { version: number; history: CalendarItem[]; milestones: { item_id: string; title: string; due_date: string }[] };
export type Notice = { notificationId: string; taskId?: string | null; projectId: string | null; eventCode: string; severity: string; deliveredAt: string; readAt: string | null; acknowledgedAt: string | null };
export type DispatchFailure = { sourceKind: string; sourceId: string; eventCode: string; outcome: string; attemptedAt: string };
const project = (id: string) => '/api/projects/' + encodeURIComponent(id);
export const portfolioPath = '/api/project-portfolio';
export const projectAttachmentPath = (id: string) => '/api/project-attachments/projects/' + encodeURIComponent(id);
export const eventAttachmentPath = (id: string) => '/api/project-attachments/events/' + encodeURIComponent(id);
const attachment = (id: string) => '/api/project-attachments/' + encodeURIComponent(id);
const post = (path: string, body?: unknown) => request(path,{method:'POST',body});
export const supportApi = {
  context: (id: string, signal?: AbortSignal) => request<Support>(portfolioPath+'/'+encodeURIComponent(id)+'/support',{signal}),
  command: (id: string, path: string, body: unknown) => post(project(id)+path,body),
  attachments: (path: string, signal?: AbortSignal) => request<Attachment[]>(path,{signal}),
  upload: (path: string, file: File) => {const body=new FormData();body.set('file',file);return post(path,body);},
  download: (id: string) => request<Blob>(attachment(id),{response:'blob'}),
  retention: (id: string, signal?: AbortSignal) => request<Retention>(attachment(id)+'/retention',{signal}),
  retentionAction: (id: string, action: string, reason: string) => post(attachment(id)+'/'+action,{reason}),
  communications: (id: string, kind: string, offset: number, signal?: AbortSignal) => request<Communication[]>(project(id)+'/communications/'+kind+'?limit=20&offset='+offset,{signal}),
  communicate: (id: string, kind: string, body: unknown) => post(project(id)+'/communications/'+kind,body),
  calendar: (id: string, signal?: AbortSignal) => request<Calendar>(project(id)+'/calendar',{signal}),
  timezone: (signal?: AbortSignal) => request<{timezone: string|null}>('/api/project-calendar-settings',{signal}),
  setTimezone: (timezone:string) => post('/api/project-calendar-settings',{timezone}),
  assurance: (id:string,signal?:AbortSignal) => request<Record<string,number|string>>(portfolioPath+'/'+encodeURIComponent(id)+'/assurance',{signal}),
  unreadNotices: (signal?:AbortSignal) => request<{unread:number}>('/api/project-notifications/unread',{signal}),
  notices: (offset:number,signal?:AbortSignal) => request<Notice[]>('/api/project-notifications?limit=20&offset='+offset,{signal}),
  receipt: (id:string,action:'read'|'acknowledge') => post('/api/project-notifications/'+encodeURIComponent(id)+'/'+action),
  preferences: (signal?:AbortSignal) => request<{communicationEnabled:boolean}>('/api/project-notifications/preferences',{signal}),
  setPreferences: (enabled:boolean) => post('/api/project-notifications/preferences?communicationEnabled='+enabled),
  failures: (offset:number,signal?:AbortSignal) => request<DispatchFailure[]>('/api/project-notifications/dispatch-failures?limit=20&offset='+offset,{signal}),
  retry: (kind:string,id:string) => post('/api/project-notifications/dispatch-failures/'+encodeURIComponent(kind)+'/'+encodeURIComponent(id)+'/retry'),
  messages: (archived:boolean,offset:number,signal?:AbortSignal) => request<Communication[]>('/api/messages?archived='+archived+'&limit=20&offset='+offset,{signal}),
  messageState: (id:string,action:string) => post('/api/messages/'+encodeURIComponent(id)+'/state?action='+action),
  messageReply: (replyToId:string, body:string) => post('/api/messages',{replyToId,body}),
};
export function downloadFile(blob:Blob,name:string) {
  const url=URL.createObjectURL(blob);
  const link=document.createElement('a');link.href=url;link.download=name;link.click();
  window.setTimeout(()=>URL.revokeObjectURL(url),1000);
}
