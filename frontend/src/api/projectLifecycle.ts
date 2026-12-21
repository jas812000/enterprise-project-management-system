import { request } from './client';

export type Option = { id: string; name: string };
export type Event = {
  event_id?: string; operation_code?: string; operation?: string; project_version?: number; version?: number;
  actor_user_id?: string; actorUserId?: string; participation_id?: string; participationId?: string;
  request_id?: string; request_type?: string; blocker_id?: string; deficiency_id?: string;
  state_code?: string; category?: string; severity?: string; responsible_user_id?: string; affected_stage?: string;
  blocking?: boolean; criteria?: string; reason?: string; comment?: string; findings?: string; recommendations?: string;
  required_correction?: string; evidence?: string; reference_id?: string; reference_event_id?: string; external_evidence_id?: string;
  criterion_id?: string; criterion_revision?: number; assignment_version?: number; occurred_at?: string; occurredAt?: string;
};
export type History = { events: Event[] };
export type Review = {
  id: string; history: History | null; followup?: History | null; assignment: string | null; current?: boolean;
  complete?: boolean; canAssign?: boolean; canComplete?: boolean; canClarify?: boolean; canRespond?: boolean;
  canAmend?: boolean; canAcknowledge?: boolean; canFindings?: boolean; canDecide?: boolean;
  canDeficiency?: boolean; canSubmit?: boolean; canVerify?: boolean; canRestart?: boolean;
};
export type Criterion = { criterionId: string; title: string; revision: number; agreementStatus: string };
export type Workspace = {
  version: number; status: string; resumeStatus: string | null; actorId: string; active: boolean;
  pm: boolean; pad: boolean; admin: boolean; lead: boolean;
  canStart: boolean; canHold: boolean; canResume: boolean; canCancel: boolean;
  canRequestInterim: boolean; canRequestFinal: boolean;
  deliveryPad: boolean; closeout: boolean; deliveryMember: boolean; deliveryLead: boolean;
  recipient: boolean; deliveryApproved: boolean; deliveryAssignment: string | null; deliveryAssignmentVersion: number | null;
  interim: Review[]; finalReviews: Review[]; returned: Review[];
  requests: History | null; blockers: History | null; delivery: (History & { criteria: { items: Criterion[] } }) | null;
  teams: (Option & { kind: string })[]; people: (Option & { blocker: boolean; attendee: boolean })[];
  holdReasons: Option[]; cancelReasons: Option[];
};
const path = (id: string) => '/api/projects/' + encodeURIComponent(id);
export type ExternalEvidence = { evidenceId: string; externalRecipient: string; evidenceReference: string; reviewStatus: string };
export const lifecycleApi = {
  workspace: (id: string, signal?: AbortSignal) => request<Workspace>(path(id) + '/lifecycle-workspace', { signal }),
  evidence: (id: string, criterion: string, before: number, signal?: AbortSignal) => request<{items: ExternalEvidence[]}>(path(id) + '/criteria/' + encodeURIComponent(criterion) + '/external-evidence?' + new URLSearchParams({before:String(before),limit:'1'}), { signal }),
  command: (id: string, suffix: string, body: Record<string, unknown>) =>
    request(path(id) + suffix, { method: 'POST', body }),
};
