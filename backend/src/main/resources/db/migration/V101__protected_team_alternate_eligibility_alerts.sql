-- B6.2: confidential Team succession coverage snapshots, without authority grants.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.team_alternate_eligibility_events (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(),
 organization_id uuid NOT NULL, team_id uuid NOT NULL,
 eligible_alternate_ids uuid[] NOT NULL, ineligible_alternate_ids uuid[] NOT NULL,
 eligible_count integer NOT NULL CHECK (eligible_count BETWEEN 0 AND 2),
 severity text NOT NULL CHECK (severity IN ('NORMAL','HIGH','CRITICAL')),
 event_code text NOT NULL CHECK (event_code IN ('INITIAL','COVERAGE_CHANGED','RESTORED','CLOSED')),
 source_table text NOT NULL, source_id uuid,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY (organization_id,team_id) REFERENCES public.teams(organization_id,team_id),
 CHECK (eligible_count=cardinality(eligible_alternate_ids)),
 CHECK (cardinality(eligible_alternate_ids)+cardinality(ineligible_alternate_ids)<=2),
 CHECK (NOT (eligible_alternate_ids && ineligible_alternate_ids)),
 CHECK (severity=CASE WHEN event_code='CLOSED' OR eligible_count=2 THEN 'NORMAL'
  WHEN eligible_count=1 THEN 'HIGH' ELSE 'CRITICAL' END)
);
CREATE INDEX ix_team_alt_eligibility_latest ON public.team_alternate_eligibility_events
 (team_id,occurred_at DESC,event_id DESC);
REVOKE ALL ON public.team_alternate_eligibility_events
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.team_alternate_eligibility_events TO epms_rbac_function_owner;
CREATE TRIGGER trg_team_alt_eligibility_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.team_alternate_eligibility_events FOR EACH STATEMENT
 EXECUTE FUNCTION public.epms_project_history_immutable();

-- Match the actual V44 emergency activation predicate (including unrevoked
-- conflicting grants). Do not change Team authority or reopen ended memberships.
CREATE FUNCTION public.epms_team_record_alternate_coverage(p_org uuid,p_team uuid,
 p_source text,p_source_id uuid) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE t record; v_good uuid[]; v_bad uuid[]; v_count integer; v_event text;
 v_previous public.team_alternate_eligibility_events%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR t IN SELECT team_id,organization_id,is_archived,lifecycle_status FROM public.teams
  WHERE organization_id=p_org AND (p_team IS NULL OR team_id=p_team) ORDER BY team_id LOOP
  SELECT * INTO v_previous FROM public.team_alternate_eligibility_events e
   WHERE e.team_id=t.team_id ORDER BY occurred_at DESC,event_id DESC LIMIT 1;
  IF t.is_archived THEN
   IF v_previous.event_id IS NOT NULL AND v_previous.event_code<>'CLOSED' THEN
    INSERT INTO public.team_alternate_eligibility_events(organization_id,team_id,
     eligible_alternate_ids,ineligible_alternate_ids,eligible_count,severity,event_code,source_table,source_id)
    VALUES(t.organization_id,t.team_id,ARRAY[]::uuid[],ARRAY[]::uuid[],0,'NORMAL','CLOSED',p_source,p_source_id);
   END IF;
   CONTINUE;
  END IF;
  SELECT coalesce(array_agg(x.alt ORDER BY x.priority) FILTER (WHERE x.eligible),ARRAY[]::uuid[]),
   coalesce(array_agg(x.alt ORDER BY x.priority) FILTER (WHERE NOT x.eligible),ARRAY[]::uuid[])
  INTO v_good,v_bad FROM (
   SELECT a.team_leadership_alternate_id AS alt,a.priority,
    EXISTS (SELECT 1 FROM public.team_memberships m JOIN public.users u
      ON u.organization_id=m.organization_id AND u.user_id=m.user_id
      JOIN public.account_types k ON k.account_type_id=u.account_type_id
      WHERE m.team_membership_id=a.team_membership_id AND m.team_id=a.team_id
       AND m.organization_id=a.organization_id AND m.user_id=a.user_id
       AND m.left_at IS NULL AND u.is_active AND NOT u.is_archived AND k.code='HUMAN')
    AND EXISTS (SELECT 1 FROM public.security_roles sr WHERE sr.code='TEAM_LEAD' AND sr.is_active)
    AND NOT EXISTS (SELECT 1 FROM public.team_leadership_assignments l
      WHERE l.user_id=a.user_id AND l.ended_at IS NULL)
    AND NOT EXISTS (SELECT 1 FROM public.security_user_roles r JOIN public.security_roles s USING(role_id)
      WHERE r.user_id=a.user_id AND r.revoked_at IS NULL AND s.code IN ('TEAM_LEAD','AUDITOR')) AS eligible
   FROM public.team_leadership_alternates a WHERE a.team_id=t.team_id AND a.organization_id=t.organization_id
    AND a.revoked_at IS NULL AND a.designated_at<=clock_timestamp()) x;
  v_count:=cardinality(v_good);
  -- Do not report missing slots on never-configured, non-active Teams.
  IF v_previous.event_id IS NULL AND t.lifecycle_status<>'ACTIVE'
   AND cardinality(v_good)+cardinality(v_bad)=0 THEN CONTINUE; END IF;
  IF v_previous.event_id IS NOT NULL AND v_previous.eligible_alternate_ids=v_good
   AND v_previous.ineligible_alternate_ids=v_bad AND v_previous.event_code<>'CLOSED' THEN CONTINUE; END IF;
  v_event:=CASE WHEN v_previous.event_id IS NULL THEN 'INITIAL'
   WHEN v_count>v_previous.eligible_count THEN 'RESTORED' ELSE 'COVERAGE_CHANGED' END;
  INSERT INTO public.team_alternate_eligibility_events(organization_id,team_id,eligible_alternate_ids,
   ineligible_alternate_ids,eligible_count,severity,event_code,source_table,source_id)
  VALUES(t.organization_id,t.team_id,v_good,v_bad,v_count,
   CASE WHEN v_count=2 THEN 'NORMAL' WHEN v_count=1 THEN 'HIGH' ELSE 'CRITICAL' END,
   v_event,p_source,p_source_id);
 END LOOP;
END $$;
ALTER FUNCTION public.epms_team_record_alternate_coverage(uuid,uuid,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_record_alternate_coverage(uuid,uuid,text,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;

CREATE FUNCTION public.epms_team_alternate_coverage_changed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_team_record_alternate_coverage(NEW.organization_id,NEW.team_id,
  TG_TABLE_NAME,CASE WHEN TG_TABLE_NAME='team_leadership_alternates'
   THEN (to_jsonb(NEW)->>'team_leadership_alternate_id')::uuid
   ELSE (to_jsonb(NEW)->>'team_leadership_assignment_id')::uuid END);
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_team_alternate_coverage_changed() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_team_alternate_coverage_changed()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE CONSTRAINT TRIGGER trg_team_alt_coverage_designation AFTER INSERT OR UPDATE ON public.team_leadership_alternates
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.epms_team_alternate_coverage_changed();
-- Existing deferred V97 and V99 triggers are extended by the next migration.
DO $$ DECLARE o uuid; BEGIN
 FOR o IN SELECT DISTINCT organization_id FROM public.teams ORDER BY organization_id LOOP
  PERFORM public.epms_team_record_alternate_coverage(o,NULL,'MIGRATION',NULL);
 END LOOP;
END $$;

-- Retain dormant slots during non-terminal emergency account loss. They remain ineligible
-- because their membership period is closed; reactivation never silently restores authority.
CREATE OR REPLACE FUNCTION public.epms_team_disable_account(p_actor uuid,p_target uuid,p_type text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
 v_org uuid; v_event uuid; v_operation uuid; v_now timestamptz;
 v_emergency boolean; v_archive boolean; v_end_type text; v_reason_code text;
 l record; m record; r record; s record;
BEGIN
 IF p_actor IS NULL OR p_target IS NULL OR p_actor=p_target OR p_reason IS NULL
 OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR p_type IS NULL OR p_type NOT IN
 ('PLANNED_DEACTIVATION','PLANNED_ARCHIVAL','ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION') THEN
  RAISE EXCEPTION 'Invalid account lifecycle request' USING ERRCODE='22023';
 END IF;
 -- Acquire shared RBAC lock before per-user credential lock, before row locks.
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_target::text,82302026));
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_target AND u.is_active AND NOT u.is_archived AND a.code='HUMAN' FOR NO KEY UPDATE OF u;
 IF v_org IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
  JOIN public.security_user_roles x ON x.user_id=u.user_id JOIN public.security_roles sr ON sr.role_id=x.role_id
  WHERE u.user_id=p_actor AND u.organization_id=v_org AND u.is_active AND NOT u.is_archived
  AND a.code='HUMAN' AND sr.code='SYSTEM_ADMIN' AND sr.is_active AND x.revoked_at IS NULL
  AND x.valid_from<=clock_timestamp() AND (x.valid_until IS NULL OR x.valid_until>clock_timestamp())
 ) THEN RAISE EXCEPTION 'Account lifecycle requires current SYSTEM_ADMIN authority' USING ERRCODE='42501'; END IF;
 v_emergency:=p_type IN ('ACCOUNT_SECURITY','EMERGENCY_DEACTIVATION','EMERGENCY_TERMINATION');
 v_archive:=p_type IN ('PLANNED_ARCHIVAL','EMERGENCY_TERMINATION');
 v_end_type:=CASE WHEN v_archive THEN 'ACCOUNT_ARCHIVED' ELSE 'ACCOUNT_DEACTIVATED' END;
 v_reason_code:=CASE WHEN p_type='ACCOUNT_SECURITY' THEN 'ACCOUNT_SECURITY'
  WHEN p_type='EMERGENCY_TERMINATION' THEN 'EMPLOYMENT_ENDED' ELSE 'ADMINISTRATIVE_DECISION' END;
 INSERT INTO public.team_account_lifecycle_events(organization_id,actor_user_id,target_user_id,event_type,reason)
 VALUES(v_org,p_actor,p_target,p_type,btrim(p_reason)) RETURNING event_id INTO v_event;
 -- Revoke sessions through the existing protected session-before-token operation.
 FOR s IN SELECT session_id FROM public.user_auth_sessions WHERE user_id=p_target AND revoked_at IS NULL ORDER BY session_id LOOP
  PERFORM public.epms_auth_revoke_internal(s.session_id,CASE WHEN v_emergency THEN 'SECURITY_EVENT' ELSE 'ADMIN_REVOKED' END);
 END LOOP;
 -- Close leadership before membership and before disabling the account.
 FOR l IN SELECT a.team_leadership_assignment_id,a.team_id,t.is_active
   FROM public.team_leadership_assignments a JOIN public.teams t USING(team_id)
   WHERE a.user_id=p_target AND a.ended_at IS NULL ORDER BY a.team_id LOOP
  IF v_emergency AND l.is_active THEN
   PERFORM public.epms_team_emergency_succession(p_actor,l.team_id,l.team_leadership_assignment_id,p_type,p_reason);
   SELECT end_event_id INTO STRICT v_operation FROM public.team_leadership_assignments
    WHERE team_leadership_assignment_id=l.team_leadership_assignment_id;
  ELSE
   v_operation:=public.epms_team_record_event(v_org,l.team_id,p_actor,p_target,
      CASE WHEN v_emergency THEN 'EMERGENCY' ELSE 'LEADER_END' END,p_reason);
   PERFORM public.epms_team_close_leadership(l.team_leadership_assignment_id,v_operation);
   IF l.is_active AND NOT public.epms_team_has_eligible_leader(l.team_id) THEN
    RAISE EXCEPTION 'Planned departure requires leadership replacement or prior Team deactivation' USING ERRCODE='23514';
   END IF;
  END IF;
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
 END LOOP;
 FOR m IN SELECT team_membership_id,team_id FROM public.team_memberships
   WHERE user_id=p_target AND left_at IS NULL ORDER BY team_id LOOP
  v_operation:=public.epms_team_record_event(v_org,m.team_id,p_actor,p_target,'MEMBER_LEAVE',p_reason);
  INSERT INTO public.team_account_operation_links VALUES(v_operation,v_event);
  v_now:=clock_timestamp();
  UPDATE public.team_leadership_alternates SET revoked_at=v_now,revoked_by_user_id=p_actor,revocation_reason=btrim(p_reason)
   WHERE team_membership_id=m.team_membership_id AND revoked_at IS NULL AND (NOT v_emergency OR v_archive);
  UPDATE public.team_memberships SET left_at=v_now,end_type_code=v_end_type,
   removal_reason_code=v_reason_code,removal_comment=btrim(p_reason),removed_by_user_id=p_actor,
   account_lifecycle_event_id=v_event,updated_at=v_now,version=version+1 WHERE team_membership_id=m.team_membership_id;
 END LOOP;
 -- Revoke remaining RBAC assignments so reactivation cannot silently restore them.
 -- Future-dated grants are not issued by the current administration path; retain
 -- the existing revoked_at>=valid_from constraint rather than weakening it.
 FOR r IN SELECT assignment_id,valid_from FROM public.security_user_roles WHERE user_id=p_target AND revoked_at IS NULL ORDER BY assignment_id LOOP
  UPDATE public.security_user_roles SET revoked_at=greatest(clock_timestamp(),r.valid_from),revoked_by_user_id=p_actor
   WHERE assignment_id=r.assignment_id;
  INSERT INTO public.security_role_assignment_history(assignment_id,target_user_id,actor_user_id,action,reason)
   VALUES(r.assignment_id,p_target,p_actor,'REVOKE',btrim(p_reason));
 END LOOP;
 v_now:=clock_timestamp();
 UPDATE public.users SET is_active=false,is_archived=v_archive,
  archived_at=CASE WHEN v_archive THEN v_now END,archived_by_user_id=CASE WHEN v_archive THEN p_actor END,
  archive_reason=CASE WHEN v_archive THEN btrim(p_reason) END,
  updated_by_user_id=p_actor,updated_at=v_now,version=version+1 WHERE user_id=p_target;
 PERFORM public.epms_project_reconcile_management_security(p_actor,p_target,v_event,'ACCOUNT',v_emergency,p_reason);
 RETURN v_event;
END $$;
