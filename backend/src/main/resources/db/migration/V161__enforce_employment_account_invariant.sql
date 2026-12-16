-- Account activation is forbidden while employment is suspended or separated.
-- Validate all existing rows rather than silently repairing historical personnel records.
ALTER TABLE public.users ADD CONSTRAINT ck_users_employment_account_consistency
 CHECK (employment_status NOT IN ('SUSPENDED','SEPARATED') OR NOT is_active);
