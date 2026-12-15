import { request } from './client';

export type TeamStatus = 'PENDING_SETUP' | 'ACTIVE' | 'INACTIVE' | 'ARCHIVED';
export type TeamSummary = {
  teamId: string;
  name: string;
  description: string | null;
  lifecycleStatus: TeamStatus;
  version: number;
  classificationCode: string | null;
  classificationName: string | null;
  sectionName: string | null;
  memberCount: number;
};
export type TeamDirectory = {
  canCreate: boolean;
  total: number;
  active: number;
  pendingSetup: number;
  inactive: number;
  archived: number;
  matchingTotal: number;
  teams: TeamSummary[];
};
export type MembershipSort = 'LAST_NAME' | 'FIRST_NAME' | 'JOINED_AT';
export type TeamMember = { membershipId: string; userId: string; displayName: string; firstName?: string; lastName?: string; joinedAt: string; active: boolean };
export type TeamLeader = { assignmentId: string; membershipId: string; userId: string; displayName: string; assignmentType: string; assignedAt: string };
export type TeamAlternate = { priority: number; readiness: string; alternateId: string | null; membershipId: string | null; userId: string | null; displayName: string | null };
export type ClassificationOption = { sectionId: string; sectionName: string; functionCode: string; functionName: string };
export type TeamWorkspace = TeamSummary & {
  sectionId: string | null;
  classificationVersion: number;
  canEditProfile: boolean;
  canManageOperations: boolean;
  canManageClassification: boolean;
  canViewRoster: boolean;
  canViewHistory: boolean;
  canViewLifecycle?: boolean;
  canReviewHistory?: boolean;
  canViewAlternates: boolean;
  members: TeamMember[] | null;
  leaders: TeamLeader[] | null;
  alternates: TeamAlternate[] | null;
  membershipEndReasons: { code: string; displayName: string }[] | null;
  classificationOptions: ClassificationOption[] | null;
};
export type MembershipCandidates = { matchingTotal: number; candidates: { userId: string; displayName: string; email: string }[] };
export type TeamNotification = { notificationId: string; teamId: string; kind: string; severity: string; occurredAt: string; readAt: string | null; acknowledgedAt: string | null; teamName?: string | null; subjectName?: string | null };
export const NOTIFICATION_PAGE_SIZE = 5;
export const teamNotifications = {
  inbox: (offset: number, signal?: AbortSignal) => request<TeamNotification[]>(`/api/team-notifications?limit=${NOTIFICATION_PAGE_SIZE + 1}&offset=${offset}`, { signal }),
  receipt: (notificationId: string, action: 'read' | 'acknowledge') => request<void>(`/api/team-notifications/${encodeURIComponent(notificationId)}/${action}`, { method: 'POST' }),
};
export type TeamHistoryEvent = { eventId: string; sourceKind: string; eventKind: string; occurredAt: string };
export type TeamHistoryDetail = { eventId: string; eventKind: string; occurredAt: string; actorName?: string; targetName?: string;
  reason?: string; disclosureStatus?: string; fromStatus?: string; toStatus?: string; successorNames?: string[];
  accountLifecycle?: { eventType: string; reason: string; occurredAt: string };
  disclosures?: { audience: 'ORG_ADMIN' | 'TEAM_LEAD'; decision: 'RELEASE' | 'WITHHOLD'; excerpt: string | null; occurredAt: string }[] };
export type HistoryReview = { sourceKind: string; audience: 'ORG_ADMIN' | 'TEAM_LEAD'; decision: 'RELEASE' | 'WITHHOLD'; excerpt: string | null; justification: string };
export type TeamProfileChange = { name: string; description: string | null; override: boolean; reason: string; reviewedConflicts: string | null };
export const TEAM_PAGE_SIZE = 10;
export const ROSTER_PAGE_SIZE = 50;
export const HISTORY_PAGE_SIZE = 50;
const TEAMS = '/api/teams';
const query = (values: Record<string, string | number>) => new URLSearchParams(Object.entries(values).map(([key, value]) => [key, String(value)])).toString();
const teamPath = (teamId: string) => `${TEAMS}/${encodeURIComponent(teamId)}`;

export type TeamCommand =
  | { kind: 'join'; userId: string; reason: string; notesScope: 'ORGANIZATIONAL' | 'RESTRICTED' }
  | { kind: 'leave'; membershipId: string; endType: 'VOLUNTARY' | 'ADMINISTRATIVE'; reasonCode: string; reason: string; notesScope: 'ORGANIZATIONAL' | 'RESTRICTED' }
  | { kind: 'appoint'; membershipId: string; reason: string }
  | { kind: 'replace'; assignmentId: string; replacementMembershipId: string | null; reason: string }
  | { kind: 'designate'; membershipId: string; priority: 1 | 2; reason: string }
  | { kind: 'revoke'; alternateId: string; reason: string }
  | { kind: 'emergency'; assignmentId: string; type: 'EMERGENCY_LEADERSHIP_SUSPENSION' | 'EMERGENCY_UNAVAILABILITY'; reason: string }
  | { kind: 'lifecycle'; type: 'ACTIVE' | 'INACTIVE' | 'ARCHIVED'; reason: string };

export function executeTeamCommand(teamId: string, command: TeamCommand): Promise<unknown> {
  const base = teamPath(teamId);
  const post = (path: string, body: unknown) => request(`${base}/${path}`, { method: 'POST', body });
  const { reason } = command;
  switch (command.kind) {
    case 'join': return post('memberships', { userId: command.userId, reason, notesScope: command.notesScope });
    case 'leave': return post(`memberships/${encodeURIComponent(command.membershipId)}/end`, { endType: command.endType, reasonCode: command.reasonCode, comment: reason, notesScope: command.notesScope });
    case 'appoint': return post('leadership', { membershipId: command.membershipId, reason });
    case 'replace': return post(`leadership/${encodeURIComponent(command.assignmentId)}/end`, { replacementMembershipId: command.replacementMembershipId, reason });
    case 'designate': return post('alternates', { membershipId: command.membershipId, priority: command.priority, reason });
    case 'revoke': return post(`alternates/${encodeURIComponent(command.alternateId)}/revoke`, { reason });
    case 'emergency': return post(`leadership/${encodeURIComponent(command.assignmentId)}/emergency`, { type: command.type, reason });
    case 'lifecycle': return post('lifecycle', { type: command.type, reason });
  }
}

export const teamApi = {
  directory: (search: string, status: TeamStatus | '', offset: number, signal?: AbortSignal) =>
    request<TeamDirectory>(`${TEAMS}/directory?${query({ search, status, limit: TEAM_PAGE_SIZE, offset })}`, { signal }),
  workspace: (teamId: string, offset: number, signal?: AbortSignal, sort: MembershipSort = 'LAST_NAME', descending = false) =>
    request<TeamWorkspace>(`${teamPath(teamId)}/workspace?${query({ limit: ROSTER_PAGE_SIZE, offset, sort, descending: String(descending) })}`, { signal }),
  candidates: (teamId: string, search: string, offset: number, signal?: AbortSignal) =>
    request<MembershipCandidates>(`${teamPath(teamId)}/membership-candidates?${query({ search, limit: ROSTER_PAGE_SIZE, offset })}`, { signal }),
  history: (teamId: string, offset: number, signal?: AbortSignal) =>
    request<TeamHistoryEvent[]>(`${teamPath(teamId)}/history?${query({ limit: HISTORY_PAGE_SIZE, offset })}`, { signal }),
  historyDetail: (teamId: string, event: TeamHistoryEvent, justification: string) =>
    request<TeamHistoryDetail>(`${teamPath(teamId)}/history/${encodeURIComponent(event.eventId)}/confidential`,
      { method: 'POST', body: { sourceKind: event.sourceKind, justification } }),
  reviewHistory: (teamId: string, eventId: string, review: HistoryReview) =>
    request<void>(`${teamPath(teamId)}/history/${encodeURIComponent(eventId)}/disclosure`, { method: 'POST', body: review }),
  reviewName: (teamId: string | null, name: string) => request<{ reviewedConflicts: string }>(`${TEAMS}/name-conflict-review`, { method: 'POST', body: { teamId, name } }),
  create: (profile: TeamProfileChange) => request<{ teamId: string }>(TEAMS, { method: 'POST', body: profile }),
  update: (teamId: string, version: number, profile: TeamProfileChange) =>
    request<{ version: number }>(teamPath(teamId), { method: 'PUT', body: { version, profile } }),
  classify: (teamId: string, sectionId: string, functionCode: string, version: number, reason: string) =>
    request<{ classificationId: string }>(`/api/project-governance/teams/${encodeURIComponent(teamId)}/classification`, {
      method: 'PUT', body: { sectionId, function: functionCode, version, reason },
    }),
};

export type TeamGroup = '' | 'DEVELOPMENT' | 'PAD' | 'UNCLASSIFIED';
export const PROJECT_RELATIONSHIP_PAGE_SIZE = 25;
export type TeamProject = { projectId: string; name: string; status: string; startDate: string | null; endDate: string | null };

export function matchesTeamGroup(team: TeamSummary, group: TeamGroup): boolean {
  if (!group) return true;
  if (group === 'DEVELOPMENT') return team.classificationCode === 'DEVELOPMENT';
  if (group === 'PAD') return ['REVIEW', 'RETURN_ASSESSMENT', 'DELIVERY'].includes(team.classificationCode ?? '');
  return !team.classificationCode;
}

// Filtering must consider all authorized pages, not just the current visible page.
export async function groupedTeamDirectory(search: string, status: TeamStatus | '', group: TeamGroup,
  offset: number, signal?: AbortSignal): Promise<TeamDirectory> {
  if (!group) return teamApi.directory(search, status, offset, signal);
  const first = await teamApi.directory(search, status, 0, signal);
  const collected = new Map(first.teams.map(team => [team.teamId, team]));
  for (let next = TEAM_PAGE_SIZE; next < first.matchingTotal; next += TEAM_PAGE_SIZE) {
    const page = await teamApi.directory(search, status, next, signal);
    if (page.matchingTotal !== first.matchingTotal || !page.teams.length) throw new Error('Team directory changed; reload');
    for (const team of page.teams) collected.set(team.teamId, team);
  }
  if (collected.size !== first.matchingTotal) throw new Error('Team directory changed; reload');
  const matching = [...collected.values()].filter(team => matchesTeamGroup(team, group));
  return { ...first, matchingTotal: matching.length, teams: matching.slice(offset, offset + TEAM_PAGE_SIZE) };
}

// The portfolio endpoint independently enforces project and reporting scope.
export function teamProjects(teamId: string, offset: number, signal?: AbortSignal) {
  return request<TeamProject[]>(`/api/project-portfolio?${query({ teamId, sort: 'NAME', limit: PROJECT_RELATIONSHIP_PAGE_SIZE + 1, offset })}`, { signal });
}
