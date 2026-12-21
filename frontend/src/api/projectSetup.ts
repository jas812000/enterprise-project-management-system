import { request } from './client';
import type { ProjectDescription } from './projects';

export type DraftFields = { name: string; description: string | null; startDate: string | null; endDate: string | null };
export type CandidateKind = 'PM' | 'PAD' | 'TEAM' | 'RECIPIENT' | 'ASSISTANT';
export type Candidate = { id: string; name: string; assigned: boolean };
export type SetupContext = { version: number; canAppointPm: boolean; canAppointPad: boolean; canAllocateDevelopment: boolean; canAllocatePad: boolean; canManage: boolean; canReviewProposals: boolean; canEdit: boolean; canRead: boolean; canAgree: boolean; canVerify: boolean; pmId: string | null; pmName: string | null; padAssignmentId: string | null; padName: string | null; recipientName: string | null; teams: { id: string; name: string; function: string }[] };
export type ScheduleItem = { itemId: string; kind: 'OBJECTIVE' | 'MILESTONE'; title: string; description: string | null; dueDate: string | null; completed: boolean };
export type Criterion = { criterionId: string; title: string; measurement: string; evidenceRequirement: string; revision: number; agreementStatus: string; verificationStatus: string };
export type Proposal = { proposal_id: string; assistant_id: string; base_version: number; name: string; description: string | null; start_date: string | null; end_date: string | null; decision: { approved: boolean; reason: string } | null };
export type Readiness = { version: number; ready: boolean; blockers: string[]; warnings: string[] };
const path = (id: string, suffix = '') => `/api/projects/${encodeURIComponent(id)}${suffix}`;
const post = <T>(id: string, suffix: string, body: unknown) => request<T>(path(id, suffix), { method: 'POST', body });
const put = <T>(id: string, suffix: string, body: unknown) => request<T>(path(id, suffix), { method: 'PUT', body });
export const setupApi = {
  create: (body: DraftFields) => request<ProjectDescription>('/api/projects', { method: 'POST', body }),
  save: (id: string, version: number, fields: DraftFields) => put<ProjectDescription>(id, '/setup', { version, ...fields }),
  archive: (id: string, version: number, reason: string) => post(id, '/archive-draft', { version, reason }),
  context: (id: string, signal?: AbortSignal) => request<SetupContext>(path(id, '/setup-context'), { signal }),
  candidates: (id: string, kind: CandidateKind, query: string, offset: number, signal?: AbortSignal) => request<{ items: Candidate[]; total: number }>(path(id, '/setup-options?' + new URLSearchParams({ kind, query, offset: String(offset) })), { signal }),
  relationship: (id: string, suffix: string, version: number, targetId: string, reason: string, expectedAssignmentId?: string) => post(id, suffix, { version, targetId, reason, ...(expectedAssignmentId ? { expectedAssignmentId } : {}) }),
  recipient: (id: string, version: number, targetId: string, reason: string) => put(id, '/acceptance-recipient', { version, targetId, reason }),
  assistantAssignment: (id: string, employeeId: string, enabled: boolean, reason: string) => post(id, '/assistant-assignments', { employeeId, enabled, reason }),
  schedule: (id: string, signal?: AbortSignal) => request<{ version: number; items: ScheduleItem[] }>(path(id, '/schedule'), { signal }),
  saveSchedule: (id: string, version: number, item: Omit<ScheduleItem, 'itemId'> & { itemId: string | null }) => put(id, '/schedule', { version, ...item }),
  removeSchedule: (id: string, version: number, itemId: string, reason: string) => post(id, `/schedule/${encodeURIComponent(itemId)}/remove`, { version, reason }),
  criteria: (id: string, signal?: AbortSignal) => request<{ version: number; items: Criterion[]; recipientUserId: string | null; recipientEligible: boolean }>(path(id, '/criteria'), { signal }),
  saveCriterion: (id: string, version: number, criterion: { criterionId: string | null; title: string; measurement: string; evidenceRequirement: string }) => put(id, '/criteria', { version, ...criterion }),
  removeCriterion: (id: string, version: number, criterionId: string, reason: string) => post(id, `/criteria/${encodeURIComponent(criterionId)}/remove`, { version, reason }),
  decideCriterion: (id: string, version: number, criterion: Criterion, operation: 'agreement' | 'verification', approved: boolean, reason: string) => post(id, `/criteria/${encodeURIComponent(criterion.criterionId)}/${operation}`, { version, criterionRevision: criterion.revision, approved, reason }),
  readiness: (id: string, signal?: AbortSignal) => request<Readiness>(path(id, '/readiness'), { signal }),
  finalize: (id: string, version: number) => post(id, '/finalize', { version }),
  propose: (id: string, version: number, fields: DraftFields) => post(id, '/assistant-proposals', { version, ...fields }),
  proposals: (id: string, signal?: AbortSignal) => request<Proposal[]>(path(id, '/assistant-proposals'), { signal }),
  decideProposal: (id: string, proposalId: string, approved: boolean, reason: string) => post(id, `/assistant-proposals/${encodeURIComponent(proposalId)}/decision`, { approved, reason }),
};
