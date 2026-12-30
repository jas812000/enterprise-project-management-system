import { useEffect, useState } from 'react';
import { request } from '../api/client';
import { useSession } from './session';

export function useRecoveryAvailability() {
  const [availability, setAvailability] = useState({ enabled: false, assistedEnabled: false });
  useEffect(() => {
    const controller = new AbortController();
    void request<{ enabled: boolean; assistedEnabled?: boolean }>('/api/auth/recovery/status', { signal: controller.signal })
      .then(result => { if (!controller.signal.aborted) setAvailability({ enabled: result?.enabled === true,
        assistedEnabled: result?.enabled === true && result?.assistedEnabled === true }); })
      .catch(() => { if (!controller.signal.aborted) setAvailability({ enabled: false, assistedEnabled: false }); });
    return () => controller.abort();
  }, []);
  return availability;
}

export function useRecoveryEnabled() {
  return useRecoveryAvailability().enabled;
}

export type AssistanceCase = { caseId: string; targetEmail: string; mode: 'ADMIN_ASSISTED' | 'EMERGENCY';
  expiresAt: string; approved: boolean; canApprove: boolean };
export const recovery = {
  request: (email: string, assisted = false) => request<void>('/api/auth/recovery/request', { method: 'POST', body: assisted ? { email, assisted: true } : { email } }),
  complete: (token: string, newPassword: string) => request<void>('/api/auth/recovery/complete', {
    method: 'POST', body: { token, newPassword },
  }),
  capability: (signal: AbortSignal) => request<{ canAssist: boolean }>('/api/auth/recovery/administration', { signal }),
  pending: () => request<AssistanceCase[]>('/api/auth/recovery/administration/cases'),
  start: (email: string, emergency: boolean, verificationReference: string, identityVerified: boolean) =>
    request<{ caseId: string }>('/api/auth/recovery/administration/cases', { method: 'POST',
      body: { email, emergency, verificationReference, identityVerified } }),
  inspect: (caseId: string) => request<AssistanceCase>(`/api/auth/recovery/administration/cases/${encodeURIComponent(caseId)}`),
  approve: (caseId: string, verificationReference: string, identityVerified: boolean) =>
    request<void>(`/api/auth/recovery/administration/cases/${encodeURIComponent(caseId)}/approve`, {
      method: 'POST', body: { verificationReference, identityVerified },
    }),
};


export type AssistedRequest = { requestId: string; targetEmail: string; stage: 'FIRST' | 'SECOND'; approvalDeadline: string;
  targetName: string; targetRoles: string; department: string | null; firstOfficerName: string | null; firstOfficerRoles: string | null };
export type AssistedApproval = { stage: 'FIRST' | 'SECOND'; temporaryPassword?: string; expiresAt?: string };
const assistedPath = '/api/auth/recovery/assisted';
export const assistedRecovery = {
  capability: (signal: AbortSignal) => request<{ canAssist: boolean }>(`${assistedPath}/capability`, { signal }),
  queue: (signal?: AbortSignal) => request<AssistedRequest[]>(`${assistedPath}/queue`, { signal }),
  approve: (requestId: string, stage: 'FIRST' | 'SECOND', officerPassword: string, identityVerified: boolean) =>
    request<AssistedApproval>(`${assistedPath}/queue/${encodeURIComponent(requestId)}/approve`, {
      method: 'POST', body: { stage, officerPassword, identityVerified },
    }),
  signIn: (email: string, password: string) => request<{ expiresAt: string }>(`${assistedPath}/sign-in`, {
    method: 'POST', body: { email, password },
  }),
  status: (signal?: AbortSignal) => request<{ expiresAt: string }>(`${assistedPath}/session`, { signal }),
  changePassword: (newPassword: string) => request<void>(`${assistedPath}/change-password`, {
    method: 'POST', body: { newPassword },
  }),
};

export function useAssistedRecoveryOfficer() {
  const { assistedEnabled } = useRecoveryAvailability();
  const { session } = useSession();
  const userId = session.kind === 'authenticated' && !session.user.mustChangePassword && !session.user.initialAccessRestricted && !session.user.externalStakeholder ? session.user.userId : '';
  const [authority, setAuthority] = useState('');
  useEffect(() => {
    if (!assistedEnabled || !userId) return;
    const controller = new AbortController();
    void assistedRecovery.capability(controller.signal).then(result => {
      if (!controller.signal.aborted) setAuthority(result?.canAssist ? userId : '');
    }).catch(() => { if (!controller.signal.aborted) setAuthority(''); });
    return () => controller.abort();
  }, [assistedEnabled, userId]);
  return assistedEnabled && !!userId && authority === userId;
}
