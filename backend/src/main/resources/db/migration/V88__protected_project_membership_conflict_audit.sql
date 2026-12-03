-- B5.10: persist rejected cross-module membership operations before error translation.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_governance_denial_history DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE','EMERGENCY_SUCCESSION','REMOVE_TEAM','REPLACE_TEAM','TEAM_JOIN_PROJECT_CONFLICT'));
-- Preserve the V33 command owner and execute grants. The exception block rolls
-- back the attempted membership and its success events before recording denial.
CREATE OR REPLACE FUNCTION public.epms_team_command_join_member(p_actor uuid,p_team uuid,p_user uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_message text;
BEGIN
 BEGIN
  RETURN public.epms_team_join_member(p_actor,p_team,p_user,p_reason);
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
  IF v_message IS DISTINCT FROM 'Project independence conflict' THEN RAISE; END IF;
  INSERT INTO public.project_governance_denial_history(organization_id,actor_user_id,operation)
  SELECT organization_id,user_id,'TEAM_JOIN_PROJECT_CONFLICT' FROM public.users WHERE user_id=p_actor;
  RETURN NULL;
 END;
END $$;
REVOKE ALL ON FUNCTION public.epms_team_command_join_member(uuid,uuid,uuid,text)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_team_command_join_member(uuid,uuid,uuid,text) TO epms_rbac_runtime;
