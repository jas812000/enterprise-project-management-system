-- Preserve assignment periods on security loss and transfer active Task ownership atomically.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.task_assignments DROP CONSTRAINT ck_task_assignment_end;
ALTER TABLE public.task_assignments ADD CONSTRAINT ck_task_assignment_end CHECK (isfinite(assigned_at) AND CASE
 WHEN unassigned_at IS NULL THEN ended_by_user_id IS NULL AND end_type_code IS NULL
  AND end_reason_code IS NULL AND end_comment IS NULL
 ELSE isfinite(unassigned_at) AND unassigned_at>=assigned_at
  AND end_type_code IS NOT NULL AND end_type_code ~ '[^[:space:]]' AND end_reason_code IS NOT NULL
  AND end_comment IS NOT NULL AND end_comment ~ '[^[:space:]]'
  AND CASE WHEN end_type_code='SYSTEM_ELIGIBILITY' THEN ended_by_user_id IS NULL
    AND end_reason_code='SECURITY_INELIGIBILITY' ELSE ended_by_user_id IS NOT NULL END END);

CREATE FUNCTION public.epms_task_assignee_eligible(p_task uuid,p_user uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.tasks t WHERE t.task_id=p_task AND NOT t.is_archived
 AND public.epms_project_stage_team_ready(t.project_id,t.participation_id,'DEVELOPMENT')
 AND public.epms_project_stage_member(p_user,t.project_id,t.participation_id,'DEVELOPMENT')
 AND (public.epms_project_role_allowed(p_user,t.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
  OR public.epms_project_role_allowed(p_user,t.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED')))
$$;

ALTER FUNCTION public.epms_task_assignee_eligible(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_assignee_eligible(uuid,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE FUNCTION public.epms_task_reconcile_assignments(p_org uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_count integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 WITH closed AS (
  UPDATE public.task_assignments a SET unassigned_at=greatest(clock_timestamp(),a.assigned_at),
   end_type_code='SYSTEM_ELIGIBILITY',end_reason_code='SECURITY_INELIGIBILITY',
   end_comment='Current Task assignment eligibility lost',ended_by_user_id=NULL,
   version=a.version+1,updated_at=clock_timestamp()
  FROM public.tasks t JOIN public.projects d ON d.project_id=t.project_id
  WHERE a.task_id=t.task_id AND a.unassigned_at IS NULL AND (p_org IS NULL OR t.organization_id=p_org)
   AND NOT t.is_archived AND NOT d.is_archived AND d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
   AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
   AND NOT public.epms_task_assignee_eligible(t.task_id,a.user_id)
  RETURNING a.task_id)
 UPDATE public.tasks t SET version=t.version+1,updated_at=clock_timestamp()
  FROM closed WHERE t.task_id=closed.task_id;
 GET DIAGNOSTICS v_count=ROW_COUNT;
 RETURN v_count;
END $$;

ALTER FUNCTION public.epms_task_reconcile_assignments(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_reconcile_assignments(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE FUNCTION public.epms_task_reconcile_team_change(p_event uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE e public.project_team_change_history%ROWTYPE; t public.tasks%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO STRICT e FROM public.project_team_change_history WHERE event_id=p_event;
 IF NOT EXISTS(SELECT 1 FROM public.tasks WHERE participation_id=e.previous_participation_id
    AND lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND NOT is_archived) THEN RETURN; END IF;
 IF e.replacement_participation_id IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Active Tasks require a replacement Development Team';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.participation_id=e.replacement_participation_id
  AND p.project_id=e.project_id AND p.organization_id=e.organization_id AND p.team_function_code='DEVELOPMENT') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid replacement Task ownership';
 END IF;
 FOR t IN SELECT * FROM public.tasks WHERE participation_id=e.previous_participation_id
    AND lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND NOT is_archived ORDER BY task_id FOR UPDATE LOOP
  UPDATE public.task_assignments a SET unassigned_at=greatest(clock_timestamp(),a.assigned_at),
   ended_by_user_id=e.actor_user_id,end_type_code='TEAM_REPLACEMENT',end_reason_code='TEAM_REPLACEMENT',
   end_comment=e.reason,version=a.version+1,updated_at=clock_timestamp()
  WHERE a.task_id=t.task_id AND a.unassigned_at IS NULL;
  UPDATE public.tasks SET participation_id=e.replacement_participation_id,version=version+1,
   updated_by_user_id=e.actor_user_id,updated_at=clock_timestamp() WHERE task_id=t.task_id RETURNING * INTO t;
  INSERT INTO public.task_definition_history(organization_id,task_id,actor_user_id,version,snapshot)
   VALUES(t.organization_id,t.task_id,e.actor_user_id,t.version,to_jsonb(t));
 END LOOP;
END $$;

ALTER FUNCTION public.epms_task_reconcile_team_change(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_reconcile_team_change(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE FUNCTION public.epms_task_team_change_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_task_reconcile_team_change(NEW.event_id);
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_team_change_trigger() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_team_change_trigger()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_task_team_change AFTER INSERT ON public.project_team_change_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_team_change_trigger();
-- Replay existing replacement chains for previously created active Tasks, never rewrite terminal history.
DO $$ DECLARE e record; BEGIN
 FOR e IN SELECT event_id FROM public.project_team_change_history ORDER BY project_id,project_version LOOP
  PERFORM public.epms_task_reconcile_team_change(e.event_id);
 END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_system_observe_expirations() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE o uuid; v_count integer;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='System eligibility requires Read Committed isolation'; END IF;
 v_count:=public.epms_project_observe_expirations_internal();
 PERFORM public.epms_project_reconcile_expired_pm();
 PERFORM public.epms_project_reconcile_system_development();
 PERFORM public.epms_project_reconcile_assurance_stages(NULL);
 FOR o IN SELECT organization_id FROM public.organizations ORDER BY organization_id LOOP
  PERFORM public.epms_team_record_alternate_coverage(o,NULL,'TEMPORAL_SWEEP',NULL);
  PERFORM public.epms_project_record_execution_eligibility(o,NULL,'TEMPORAL_SWEEP',NULL);
 END LOOP;
 PERFORM public.epms_task_reconcile_assignments(NULL);
 RETURN v_count;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_alternate_eligibility_changed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_source uuid;
BEGIN
 IF TG_TABLE_NAME='security_user_roles' THEN
  SELECT organization_id INTO v_org FROM public.users WHERE user_id=NEW.user_id;
  v_source:=NEW.assignment_id;
 ELSE
  v_org:=NEW.organization_id;
  v_source:=CASE TG_TABLE_NAME WHEN 'users' THEN (to_jsonb(NEW)->>'user_id')::uuid
   WHEN 'team_memberships' THEN (to_jsonb(NEW)->>'team_membership_id')::uuid
   WHEN 'project_management_assignments' THEN (to_jsonb(NEW)->>'assignment_id')::uuid
   WHEN 'project_team_participations' THEN (to_jsonb(NEW)->>'participation_id')::uuid END;
 END IF;
 PERFORM public.epms_project_record_alternate_eligibility(v_org,TG_TABLE_NAME,v_source);
 -- Reuse the existing deferred queue for relevant loss mutations.
 IF TG_OP='UPDATE' THEN
  PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 END IF;
 PERFORM public.epms_team_record_alternate_coverage(v_org,NULL,TG_TABLE_NAME,v_source);
 PERFORM public.epms_project_record_execution_eligibility(v_org,NULL,TG_TABLE_NAME,v_source);
 PERFORM public.epms_project_reconcile_assurance_stages(v_org);
 PERFORM public.epms_task_reconcile_assignments(v_org);
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.epms_project_development_change_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='UPDATE' THEN
  PERFORM public.epms_project_reconcile_development_change(TG_TABLE_NAME,to_jsonb(OLD),to_jsonb(NEW));
 END IF;
 PERFORM public.epms_team_record_alternate_coverage(NEW.organization_id,NEW.team_id,TG_TABLE_NAME,NEW.team_id);
 PERFORM public.epms_project_record_execution_eligibility(NEW.organization_id,NULL,TG_TABLE_NAME,NEW.team_id);
 PERFORM public.epms_project_reconcile_assurance_stages(NEW.organization_id);
 PERFORM public.epms_task_reconcile_assignments(NEW.organization_id);
 RETURN NEW;
END $$;

INSERT INTO public.project_notification_event_types(code,description,category)
 VALUES('TASK_ASSIGNMENT_LOST','Task assignment requires replacement','PARTICIPATION');
CREATE OR REPLACE VIEW public.project_notification_sources AS
 SELECT 'LIFECYCLE'::text AS source_kind,event_id AS source_id,organization_id,project_id,
  NULL::uuid AS section_id,NULL::uuid AS team_id,event_code::text AS event_code,severity,occurred_at
 FROM public.project_lifecycle_notification_events
 UNION ALL SELECT 'FINALIZATION',event_id,organization_id,project_id,NULL,NULL,'PROJECT_FINALIZED','NORMAL',occurred_at
 FROM public.project_finalization_history
 UNION ALL SELECT 'ARCHIVAL',event_id,organization_id,project_id,NULL,NULL,'PROJECT_ARCHIVED','NORMAL',occurred_at
 FROM public.project_draft_history WHERE operation='ARCHIVE'
 UNION ALL SELECT 'PM_REPLACEMENT',event_id,organization_id,project_id,NULL,NULL,'PROJECT_MANAGER_REPLACED','NORMAL',occurred_at
 FROM public.project_manager_replacement_history
 UNION ALL SELECT 'PAD_REPLACEMENT',event_id,organization_id,NULL,section_id,NULL,'PAD_MANAGER_REPLACED','NORMAL',occurred_at
 FROM public.project_pad_manager_replacement_history
 UNION ALL SELECT 'SUCCESSION',h.event_id,h.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_SUCCESSION','HIGH',h.occurred_at
 FROM public.project_management_succession_history h JOIN public.project_management_assignments a
 ON a.assignment_id=h.incumbent_assignment_id
 UNION ALL SELECT 'MANAGEMENT_VACANCY',h.assignment_id,a.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_VACANCY','CRITICAL',h.occurred_at
 FROM public.project_management_revocation_history h JOIN public.project_management_assignments a USING(assignment_id)
 WHERE h.outcome='VACANT'
 UNION ALL SELECT 'TEMPORAL_VACANCY',event_id,organization_id,project_id,NULL,NULL,
  'MANAGEMENT_VACANCY','CRITICAL',occurred_at FROM public.project_temporal_management_actions WHERE outcome='VACANT'
 UNION ALL SELECT 'TEAM_CHANGE',event_id,organization_id,project_id,NULL,NULL,
  CASE operation WHEN 'REMOVE_TEAM' THEN 'PROJECT_TEAM_REMOVED' ELSE 'PROJECT_TEAM_REPLACED' END,'NORMAL',occurred_at
 FROM public.project_team_change_history
 UNION ALL SELECT 'MANAGEMENT_COVERAGE',h.event_id,a.organization_id,a.project_id,a.section_id,NULL,
  'MANAGEMENT_ALTERNATE_COVERAGE',h.severity,h.occurred_at
 FROM public.project_alternate_eligibility_events h JOIN public.project_management_assignments a USING(assignment_id)
 UNION ALL SELECT 'TEAM_COVERAGE',event_id,organization_id,NULL,NULL,team_id,'TEAM_ALTERNATE_COVERAGE',severity,occurred_at
 FROM public.team_alternate_eligibility_events
 UNION ALL SELECT 'EXECUTION_ELIGIBILITY',event_id,organization_id,project_id,NULL,NULL,
  CASE operation_code WHEN 'LOSS' THEN 'EXECUTION_ELIGIBILITY_LOST' ELSE 'EXECUTION_ELIGIBILITY_RESTORED' END,
  severity,observed_at FROM public.project_execution_eligibility_events
 UNION ALL SELECT 'COMMUNICATION',event_id,organization_id,project_id,NULL,NULL,
  'PROJECT_COMMUNICATION_RECORDED','NORMAL',occurred_at FROM public.project_communications
 UNION ALL SELECT 'CALENDAR_REMINDER',r.reminder_id,h.organization_id,h.project_id,NULL,NULL,
  'PROJECT_CALENDAR_REMINDER','NORMAL',r.due_at
 FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h USING(event_id)
 JOIN public.projects d ON d.project_id=h.project_id
 WHERE (r.due_at<=clock_timestamp() AND h.scheduled_at>clock_timestamp()
 AND NOT d.is_archived AND d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
 AND NOT EXISTS(SELECT 1 FROM public.project_operational_calendar_history newer
  WHERE newer.project_id=h.project_id AND newer.item_id=h.item_id AND newer.project_version>h.project_version))
 OR EXISTS(SELECT 1 FROM public.project_notification_attempts a WHERE a.source_kind='CALENDAR_REMINDER'
  AND a.source_id=r.reminder_id AND a.outcome='DELIVERED')
 UNION ALL SELECT 'TASK_ASSIGNMENT_LOSS',a.task_assignment_id,t.organization_id,t.project_id,NULL,p.team_id,
 'TASK_ASSIGNMENT_LOST','CRITICAL',a.unassigned_at
 FROM public.task_assignments a JOIN public.tasks t USING(task_id)
 JOIN public.project_team_participations p ON p.participation_id=t.participation_id
 WHERE a.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT');

CREATE OR REPLACE FUNCTION public.epms_project_notification_source_scope(p_actor uuid,p_kind text,p_source uuid,
 p_org uuid,p_project uuid,p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND CASE WHEN p_kind='COMMUNICATION' THEN EXISTS(SELECT 1 FROM public.project_communications e
  WHERE e.event_id=p_source AND e.organization_id=p_org AND e.project_id IS NOT DISTINCT FROM p_project AND e.author_user_id<>p_actor
  AND public.epms_project_communication_visible(p_actor,e.event_id))
 WHEN p_kind='CALENDAR_REMINDER' THEN EXISTS(
 SELECT 1 FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h USING(event_id)
 WHERE r.reminder_id=p_source AND h.organization_id=p_org AND h.project_id=p_project
 AND NOT EXISTS(SELECT 1 FROM public.project_operational_calendar_history newer
  WHERE newer.project_id=h.project_id AND newer.item_id=h.item_id AND newer.project_version>h.project_version)
 AND public.epms_project_calendar_attachment_visible(p_actor,h.project_id,h.item_id))
 WHEN p_kind='TASK_ASSIGNMENT_LOSS' THEN EXISTS(
 SELECT 1 FROM public.task_assignments a JOIN public.tasks t USING(task_id)
 WHERE a.task_assignment_id=p_source AND t.organization_id=p_org AND t.project_id=p_project
 AND a.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT')
 AND (public.epms_project_effective_pm(p_actor,t.project_id,'PROJECT_READ')
  OR public.epms_project_role_allowed(p_actor,p_org,'ORG_ADMIN','PROJECT_READ')
  OR public.epms_project_stage_lead(p_actor,t.project_id,t.participation_id,'DEVELOPMENT')))
 ELSE public.epms_project_notification_scope(p_actor,p_org,p_project,p_section,p_team,p_code,p_when) END
$$;

CREATE OR REPLACE FUNCTION public.epms_project_notification_condition_open(p_kind text,p_source uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_notification_sources s WHERE s.source_kind=p_kind AND s.source_id=p_source
  AND s.severity='CRITICAL' AND CASE s.source_kind
  WHEN 'TASK_ASSIGNMENT_LOSS' THEN EXISTS(SELECT 1 FROM public.task_assignments a
   JOIN public.tasks t USING(task_id) JOIN public.projects d ON d.project_id=t.project_id
   WHERE a.task_assignment_id=s.source_id AND a.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT')
   AND NOT d.is_archived AND NOT t.is_archived AND d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
   AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
   AND NOT EXISTS(SELECT 1 FROM public.task_assignments x WHERE x.task_id=t.task_id AND x.unassigned_at IS NULL
    AND public.epms_task_assignee_eligible(t.task_id,x.user_id)))
  WHEN 'EXECUTION_ELIGIBILITY'  THEN EXISTS(SELECT 1 FROM public.project_execution_eligibility_events e
   WHERE e.event_id=s.source_id AND e.operation_code='LOSS' AND NOT EXISTS(
    SELECT 1 FROM public.project_execution_eligibility_events x WHERE x.project_id=e.project_id
     AND x.blocker_code=e.blocker_code AND (x.observed_at,x.event_id)>(e.observed_at,e.event_id)))
  WHEN 'MANAGEMENT_COVERAGE' THEN EXISTS(SELECT 1 FROM public.project_alternate_eligibility_events e
   JOIN public.project_management_assignments a USING(assignment_id) WHERE e.event_id=s.source_id AND a.ended_at IS NULL
   AND NOT EXISTS(SELECT 1 FROM public.project_alternate_eligibility_events x WHERE x.assignment_id=e.assignment_id
    AND (x.occurred_at,x.event_id)>(e.occurred_at,e.event_id)))
  WHEN 'TEAM_COVERAGE' THEN EXISTS(SELECT 1 FROM public.team_alternate_eligibility_events e
   WHERE e.event_id=s.source_id AND NOT EXISTS(SELECT 1 FROM public.team_alternate_eligibility_events x
    WHERE x.team_id=e.team_id AND (x.occurred_at,x.event_id)>(e.occurred_at,e.event_id)))
  WHEN 'MANAGEMENT_VACANCY' THEN NOT EXISTS(SELECT 1 FROM public.project_management_assignments m
   WHERE m.organization_id=s.organization_id AND m.project_id IS NOT DISTINCT FROM s.project_id
    AND m.section_id IS NOT DISTINCT FROM s.section_id AND m.ended_at IS NULL AND m.assignment_type IN ('PERMANENT','ACTING'))
  WHEN 'TEMPORAL_VACANCY' THEN NOT EXISTS(SELECT 1 FROM public.project_management_assignments m
   WHERE m.organization_id=s.organization_id AND m.project_id=s.project_id AND m.ended_at IS NULL
    AND m.assignment_type IN ('PERMANENT','ACTING'))
  WHEN 'LIFECYCLE' THEN CASE s.event_code
   WHEN 'PROJECT_HELD' THEN EXISTS(SELECT 1 FROM public.projects d JOIN public.project_lifecycle_notification_events e
     ON e.project_id=d.project_id WHERE e.event_id=s.source_id AND d.lifecycle_status_code='ON_HOLD' AND NOT d.is_archived
     AND NOT EXISTS(SELECT 1 FROM public.project_status_history h WHERE h.project_id=d.project_id AND h.project_version>e.project_version))
   WHEN 'OPERATIONAL_BLOCKER_RECORDED' THEN EXISTS(SELECT 1 FROM public.project_lifecycle_notification_events e
    JOIN public.project_operational_blocker_history h ON h.project_id=e.project_id AND h.project_version=e.project_version
    WHERE e.event_id=s.source_id AND h.state_code<>'RESOLVED' AND NOT EXISTS(
     SELECT 1 FROM public.project_operational_blocker_history x WHERE x.blocker_id=h.blocker_id AND x.project_version>h.project_version))
   ELSE false END
  ELSE false END)
$$;

CREATE OR REPLACE FUNCTION public.epms_project_notification_inbox(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."deliveredAt" DESC,x."notificationId" DESC),'[]'::jsonb) INTO v_result
 FROM (SELECT n.notification_id AS "notificationId",s.project_id AS "projectId",s.section_id AS "sectionId",
  s.team_id AS "teamId",s.event_code AS "eventCode",s.severity,n.delivery_kind AS "deliveryKind",
  CASE WHEN s.source_kind='COMMUNICATION' THEN s.source_id END AS "communicationEventId",
  CASE WHEN s.source_kind='CALENDAR_REMINDER' THEN (SELECT h.item_id FROM public.project_calendar_reminder_sources r
   JOIN public.project_operational_calendar_history h USING(event_id) WHERE r.reminder_id=s.source_id) END AS "calendarItemId",
  CASE WHEN s.source_kind='TASK_ASSIGNMENT_LOSS' THEN (SELECT a.task_id FROM public.task_assignments a
    WHERE a.task_assignment_id=s.source_id) END AS "taskId",
  CASE WHEN s.source_kind='TASK_ASSIGNMENT_LOSS' THEN public.epms_project_notification_condition_open(s.source_kind,s.source_id)
    END AS "actionRequired",
  s.occurred_at AS "occurredAt",n.delivered_at AS "deliveredAt",rd.occurred_at AS "readAt",ack.occurred_at AS "acknowledgedAt"
 FROM public.project_notifications n JOIN public.project_notification_sources s USING(source_kind,source_id)
 LEFT JOIN public.project_notification_receipts rd ON rd.notification_id=n.notification_id AND rd.action='READ'
 LEFT JOIN public.project_notification_receipts ack ON ack.notification_id=n.notification_id AND ack.action='ACKNOWLEDGE'
 WHERE n.recipient_user_id=p_actor AND n.organization_id=v_org AND s.organization_id=v_org
 AND public.epms_project_notification_source_scope(p_actor,s.source_kind,s.source_id,v_org,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)
 ORDER BY n.delivered_at DESC,n.notification_id DESC LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
SELECT public.epms_task_reconcile_assignments(NULL);
