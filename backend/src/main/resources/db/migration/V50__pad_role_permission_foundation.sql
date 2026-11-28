-- B3.1: approved catalog expansion; PAD assignment remains closed until protected appointments.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.security_roles(code,display_name)
VALUES ('PROJECT_ASSURANCE_DELIVERY_MANAGER','Project Assurance & Delivery Manager');
INSERT INTO public.security_permissions(code,description) VALUES
 ('PROJECT_SECTION_TERMINOLOGY_MANAGE','Project section terminology manage'),
 ('PROJECT_TEAM_CLASSIFICATION_MANAGE','Project team classification manage'),
 ('PROJECT_MANAGER_APPOINT','Project manager appoint'),
 ('PAD_MANAGER_APPOINT','Pad manager appoint'),
 ('PROJECT_MANAGEMENT_ALTERNATE_MANAGE','Project management alternate manage'),
 ('PROJECT_GOVERNANCE_DISPUTE_RESOLVE','Project governance dispute resolve'),
 ('PROJECT_DEVELOPMENT_TEAM_ALLOCATE','Project development team allocate'),
 ('PROJECT_PAD_TEAM_REQUEST','Project pad team request'),
 ('PROJECT_PAD_TEAM_ALLOCATE','Project pad team allocate'),
 ('PROJECT_PAD_OVERSIGHT_READ','Project pad oversight read'),
 ('PROJECT_PAD_REVIEW_COORDINATE','Project pad review coordinate'),
 ('PROJECT_PAD_RETURN_COORDINATE','Project pad return coordinate'),
 ('PROJECT_PAD_DELIVERY_COORDINATE','Project pad delivery coordinate'),
 ('PROJECT_PAD_CLOSEOUT_VERIFY','Project pad closeout verify');
WITH grants(role_code,permission_code) AS (VALUES
 ('ORG_ADMIN','PROJECT_SECTION_TERMINOLOGY_MANAGE'),
 ('ORG_ADMIN','PROJECT_TEAM_CLASSIFICATION_MANAGE'),
 ('ORG_ADMIN','PROJECT_MANAGER_APPOINT'),
 ('ORG_ADMIN','PAD_MANAGER_APPOINT'),
 ('ORG_ADMIN','PROJECT_MANAGEMENT_ALTERNATE_MANAGE'),
 ('ORG_ADMIN','PROJECT_GOVERNANCE_DISPUTE_RESOLVE'),
 ('PROJECT_MANAGER','PROJECT_DEVELOPMENT_TEAM_ALLOCATE'),
 ('PROJECT_MANAGER','PROJECT_PAD_TEAM_REQUEST'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_TEAM_ALLOCATE'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_OVERSIGHT_READ'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_REVIEW_COORDINATE'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_RETURN_COORDINATE'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_DELIVERY_COORDINATE'),
 ('PROJECT_ASSURANCE_DELIVERY_MANAGER','PROJECT_PAD_CLOSEOUT_VERIFY')
)
INSERT INTO public.security_role_permissions(role_id,permission_id)
SELECT r.role_id,p.permission_id FROM grants g
JOIN public.security_roles r ON r.code=g.role_code
JOIN public.security_permissions p ON p.code=g.permission_code;

-- Guard the underlying INSERT, including generic V13 and any other assignment route.
-- The trigger predicate binds the seeded UUID, so callers need no extra catalog privileges.
CREATE FUNCTION public.epms_pad_assignment_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='PAD assignments require protected appointment operations';
END $$;
REVOKE ALL ON FUNCTION public.epms_pad_assignment_closed() FROM PUBLIC;
DO $$
DECLARE pad_role uuid;
BEGIN
 SELECT role_id INTO STRICT pad_role FROM public.security_roles
 WHERE code='PROJECT_ASSURANCE_DELIVERY_MANAGER';
 EXECUTE format('CREATE TRIGGER trg_pad_assignment_closed BEFORE INSERT ON public.security_user_roles '
  'FOR EACH ROW WHEN (NEW.role_id = %L::uuid) '
  'EXECUTE FUNCTION public.epms_pad_assignment_closed()',pad_role);
END $$;

-- Keep the generic effective permission view closed to PAD as it already is to TEAM_LEAD.
-- B3.4 must implement appointment-scoped authorization and replace the insert guard safely.
CREATE OR REPLACE VIEW public.security_effective_user_permissions AS
 SELECT DISTINCT x.user_id,p.code AS permission_code
 FROM public.security_user_roles x
 JOIN public.users u ON u.user_id=x.user_id
 JOIN public.account_types a ON a.account_type_id=u.account_type_id
 JOIN public.security_roles r ON r.role_id=x.role_id
 JOIN public.security_role_permissions rp ON rp.role_id=r.role_id
 JOIN public.security_permissions p ON p.permission_id=rp.permission_id
 WHERE u.is_active AND NOT u.is_archived AND a.code='HUMAN'
   AND r.code NOT IN ('TEAM_LEAD','PROJECT_ASSURANCE_DELIVERY_MANAGER')
   AND r.is_active AND p.is_active AND x.revoked_at IS NULL
   AND x.valid_from<=clock_timestamp()
   AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp());
