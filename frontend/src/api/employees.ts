import { request } from './client';
export type SecurityPosition = 'CYBERSECURITY_ANALYST' | 'CYBERSECURITY_MANAGER' | 'AUDITOR' | 'AUDITING_MANAGER';
export type Employee = {
  userId: string; firstName: string; lastName: string; email: string;
  employeeNumber: string | null; departmentId: string | null; departmentName: string | null;
  supervisorUserId: string | null; supervisorName: string | null;
  jobCode?: string | null; jobTitle?: string | null; workPhone?: string | null; workPhoneExtension?: string | null;
  employmentStartDate?: string | null; employmentType?: string | null;
  active: boolean; archived: boolean; version: number; hrEnabled?: boolean;
  departmentalPosition?: 'HR_GENERALIST' | 'HR_MANAGER' | SecurityPosition | null;
  securityRestricted?: boolean; securityResumePending?: boolean; activeSecurityPosition?: SecurityPosition | null; restrictionClearance?: boolean;
  employmentStatus?: 'ACTIVE' | 'SUSPENDED' | 'SEPARATED' | 'NOT_RECORDED';
  roles?: { code: string; name: string; assignmentId: string }[];
};
export type EmployeeDirectory = { matchingTotal: number; employees: Employee[] };
export type ProvisionMember = { firstName: string; lastName: string; email: string; password: string; reason: string };
export type OfficialEmployeeEdit = {
  version: number; firstName: string; lastName: string; employeeNumber: string | null;
  departmentId: string | null; supervisorUserId: string | null; jobTitle: string | null;
  workPhone: string | null; workPhoneExtension: string | null; employmentStartDate: string | null;
  employmentType: string | null; reason: string;
};
export type JobOption = { code: string; name: string };
export type DepartmentOption = { id: string; name: string; departmentCode?: string; jobs?: JobOption[] };
export type OfficialOptions = { departments: DepartmentOption[]; supervisors: { id: string; name: string; email: string }[] };
export type OnboardingOptions = OfficialOptions & { teams: { id: string; name: string }[]; teamAssignmentAllowed: boolean };
export const EMPLOYEE_PAGE_SIZE = 20;
export const employeeApi = {
  directory: (search: string, offset: number, signal?: AbortSignal, limit = EMPLOYEE_PAGE_SIZE) => request<EmployeeDirectory>(
    '/api/employees?' + new URLSearchParams({ search, offset: String(offset), limit: String(limit) }), { signal }),
  archive: (search: string, offset: number, signal?: AbortSignal) => request<EmployeeDirectory>(
    '/api/employees/archive?' + new URLSearchParams({ search, offset: String(offset), limit: String(EMPLOYEE_PAGE_SIZE) }), { signal }),
  self: (signal?: AbortSignal) => request<Employee>('/api/employees/me', { signal }),
  officialOptions: (signal?: AbortSignal) => request<OfficialOptions>('/api/employees/official-options', { signal }),
  editOfficial: (id: string, body: OfficialEmployeeEdit) => request<void>(`/api/employees/${encodeURIComponent(id)}/official`, { method: 'POST', body }),
  changeDepartment: (id: string, version: number, departmentId: string | null, reason: string) => request<void>(
    `/api/employees/${encodeURIComponent(id)}/department`, { method: 'POST', body: { version, departmentId, reason } }),
  changeJob: (id: string, version: number, jobCode: string, reason: string) => request<void>(
    `/api/employees/${encodeURIComponent(id)}/job`, { method: 'POST', body: { version, jobCode, reason } }),
  onboardingOptions: (signal?: AbortSignal) => request<OnboardingOptions>('/api/employees/onboarding-options', { signal }),
  onboard: (body: FormData) => request<{ code: string; userId: string }>('/api/employees/onboard', { method: 'POST', body }),
  provision: (body: ProvisionMember) => request<{ userId: string }>('/api/security/users/provision-member', { method: 'POST', body }),
};
