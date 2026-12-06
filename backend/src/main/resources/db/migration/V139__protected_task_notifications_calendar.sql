-- Extend the existing in-application notification dispatcher with scoped Task events and deadline reminders.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('TASK_ASSIGNED','Task assigned or selected','PARTICIPATION'),
 ('TASK_REASSIGNED','Task reassigned','PARTICIPATION'),
 ('TASK_STATUS_CHANGED','Task lifecycle changed','LIFECYCLE'),
 ('TASK_REVIEW_REQUESTED','Task submitted for review','ASSURANCE'),
 ('TASK_RETURNED','Task returned for correction','ASSURANCE'),
 ('TASK_DEADLINE_APPROACHING','Task deadline approaching','PARTICIPATION'),
 ('TASK_OVERDUE','Task deadline passed','PARTICIPATION');
CREATE TABLE public.task_notification_events (
 event_id uuid PRIMARY KEY, task_id uuid NOT NULL REFERENCES public.tasks(task_id),
 event_code varchar(60) NOT NULL REFERENCES public.project_notification_event_types(code),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),
 target_user_id uuid REFERENCES public.users(user_id), occurred_at timestamptz NOT NULL);
CREATE TABLE public.task_deadline_reminders (
 reminder_id uuid PRIMARY KEY DEFAULT uuidv7(), task_id uuid NOT NULL REFERENCES public.tasks(task_id),
 task_version bigint NOT NULL, due_date date NOT NULL,
 event_code varchar(60) NOT NULL REFERENCES public.project_notification_event_types(code),
 UNIQUE(task_id,task_version,event_code));
CREATE INDEX ix_task_deadline_revision ON public.task_deadline_reminders(task_id,task_version DESC);
REVOKE ALL ON public.task_notification_events,public.task_deadline_reminders FROM PUBLIC,epms_app,
 epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT SELECT,INSERT ON public.task_notification_events,public.task_deadline_reminders TO epms_rbac_function_owner;
CREATE TRIGGER trg_task_notification_events_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.task_notification_events FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_task_deadline_reminders_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.task_deadline_reminders FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_task_record_notification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_TABLE_NAME='task_assignments' THEN
  INSERT INTO public.task_notification_events(event_id,task_id,event_code,actor_user_id,target_user_id,occurred_at)
  VALUES(NEW.task_assignment_id,NEW.task_id,CASE WHEN NEW.assignment_period_number=1 THEN 'TASK_ASSIGNED'
   ELSE 'TASK_REASSIGNED' END,NEW.assigned_by_user_id,NEW.user_id,NEW.assigned_at);
 ELSIF NEW.previous_status_code IS NOT NULL THEN
  INSERT INTO public.task_notification_events(event_id,task_id,event_code,actor_user_id,occurred_at)
  VALUES(NEW.task_status_history_id,NEW.task_id,CASE NEW.new_status_code WHEN 'IN_REVIEW' THEN 'TASK_REVIEW_REQUESTED'
   WHEN 'RETURNED' THEN 'TASK_RETURNED' ELSE 'TASK_STATUS_CHANGED' END,NEW.changed_by_user_id,NEW.changed_at);
 END IF;
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_record_notification() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_record_notification()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_task_assignment_notice AFTER INSERT ON public.task_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_record_notification();
CREATE TRIGGER trg_task_status_notice AFTER INSERT ON public.task_status_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_record_notification();
CREATE FUNCTION public.epms_task_record_deadline() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF TG_OP='INSERT' OR NEW.due_date IS DISTINCT FROM OLD.due_date THEN
  INSERT INTO public.task_deadline_reminders(task_id,task_version,due_date,event_code)
  SELECT NEW.task_id,NEW.version,NEW.due_date,code FROM (VALUES('TASK_DEADLINE_APPROACHING'),('TASK_OVERDUE')) e(code);
 END IF;
 RETURN NEW;
END $$;

ALTER FUNCTION public.epms_task_record_deadline() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_record_deadline()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

CREATE TRIGGER trg_task_deadline_notice AFTER INSERT OR UPDATE OF due_date ON public.tasks
 FOR EACH ROW EXECUTE FUNCTION public.epms_task_record_deadline();
-- Backfill deadlines for existing active Tasks, not old assignment or status notifications.
INSERT INTO public.task_deadline_reminders(task_id,task_version,due_date,event_code)
 SELECT t.task_id,t.version,t.due_date,e.code FROM public.tasks t
 CROSS JOIN (VALUES('TASK_DEADLINE_APPROACHING'),('TASK_OVERDUE')) e(code)
 WHERE NOT t.is_archived AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED');
CREATE FUNCTION public.epms_task_deadline_open(p_reminder uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.task_deadline_reminders r JOIN public.tasks t USING(task_id)
 JOIN public.projects d ON d.project_id=t.project_id
 LEFT JOIN LATERAL (SELECT zone_name FROM public.project_calendar_timezone_history h
  WHERE h.organization_id=t.organization_id ORDER BY revision DESC LIMIT 1) z ON true
 WHERE r.reminder_id=p_reminder AND NOT t.is_archived AND NOT d.is_archived
 AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND d.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED','DELIVERED')
 AND t.due_date=r.due_date AND NOT EXISTS(SELECT 1 FROM public.task_deadline_reminders x
  WHERE x.task_id=r.task_id AND x.task_version>r.task_version)
 AND CASE r.event_code WHEN 'TASK_DEADLINE_APPROACHING' THEN
  (clock_timestamp() AT TIME ZONE coalesce(z.zone_name,'UTC'))::date BETWEEN r.due_date-1 AND r.due_date
  ELSE (clock_timestamp() AT TIME ZONE coalesce(z.zone_name,'UTC'))::date>r.due_date END)
$$;

ALTER FUNCTION public.epms_task_deadline_open(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_deadline_open(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;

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
 WHERE a.end_reason_code IN ('SECURITY_INELIGIBILITY','TEAM_REPLACEMENT')
 UNION ALL SELECT 'TASK_EVENT',e.event_id,t.organization_id,t.project_id,NULL,p.team_id,e.event_code,'NORMAL',e.occurred_at
 FROM public.task_notification_events e JOIN public.tasks t USING(task_id)
 JOIN public.project_team_participations p USING(participation_id)
 UNION ALL SELECT 'TASK_REMINDER',r.reminder_id,t.organization_id,t.project_id,NULL,p.team_id,r.event_code,'NORMAL',
  ((CASE r.event_code WHEN 'TASK_DEADLINE_APPROACHING' THEN r.due_date-1 ELSE r.due_date+1 END)::timestamp
   AT TIME ZONE coalesce(z.zone_name,'UTC'))
 FROM public.task_deadline_reminders r JOIN public.tasks t USING(task_id)
 JOIN public.project_team_participations p USING(participation_id)
 LEFT JOIN LATERAL (SELECT zone_name FROM public.project_calendar_timezone_history h
  WHERE h.organization_id=t.organization_id ORDER BY revision DESC LIMIT 1) z ON true
 WHERE public.epms_task_deadline_open(r.reminder_id) OR EXISTS(SELECT 1 FROM public.project_notification_attempts a
  WHERE a.source_kind='TASK_REMINDER' AND a.source_id=r.reminder_id AND a.outcome='DELIVERED');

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
 WHEN p_kind IN ('TASK_EVENT','TASK_REMINDER') THEN EXISTS(
 SELECT 1 FROM public.tasks t WHERE t.organization_id=p_org AND t.project_id=p_project
 AND t.task_id=CASE p_kind WHEN 'TASK_EVENT' THEN (SELECT e.task_id FROM public.task_notification_events e WHERE e.event_id=p_source)
 ELSE (SELECT r.task_id FROM public.task_deadline_reminders r WHERE r.reminder_id=p_source) END
 AND public.epms_task_collaboration_scope(p_actor,p_project,t.task_id)
 AND (p_kind<>'TASK_REMINDER' OR public.epms_task_deadline_open(p_source))
 AND (public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
  OR public.epms_project_stage_lead(p_actor,p_project,t.participation_id,'DEVELOPMENT')
  OR (p_code='TASK_REVIEW_REQUESTED' AND public.epms_task_delegated_reviewer(p_actor,p_project,t.participation_id)
   AND NOT EXISTS(SELECT 1 FROM public.task_assignments a WHERE a.task_id=t.task_id AND a.user_id=p_actor))
  OR EXISTS(SELECT 1 FROM public.task_assignments a WHERE a.task_id=t.task_id AND a.user_id=p_actor
   AND a.unassigned_at IS NULL AND public.epms_task_assignee_eligible(t.task_id,p_actor)
   AND (p_code NOT IN ('TASK_ASSIGNED','TASK_REASSIGNED') OR EXISTS(SELECT 1 FROM public.task_notification_events e
    WHERE e.event_id=p_source AND e.target_user_id=p_actor)))))
 ELSE public.epms_project_notification_scope(p_actor,p_org,p_project,p_section,p_team,p_code,p_when) END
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
  CASE s.source_kind WHEN 'TASK_ASSIGNMENT_LOSS' THEN (SELECT a.task_id FROM public.task_assignments a
    WHERE a.task_assignment_id=s.source_id)
  WHEN 'TASK_EVENT' THEN (SELECT e.task_id FROM public.task_notification_events e WHERE e.event_id=s.source_id)
  WHEN 'TASK_REMINDER' THEN (SELECT r.task_id FROM public.task_deadline_reminders r WHERE r.reminder_id=s.source_id)
  END AS "taskId",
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

CREATE OR REPLACE FUNCTION public.epms_project_portfolio_calendar(p_actor uuid,p_from date,p_to date,p_limit integer,p_offset integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 OR p_offset>10000 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid calendar range'; END IF;
 WITH scoped AS MATERIALIZED (SELECT d.project_id FROM public.projects d WHERE d.organization_id=v_org
 AND public.epms_project_reporting_scope(p_actor,d.project_id)), latest AS (
 SELECT DISTINCT ON (h.item_id) h.item_id,h.project_id,h.kind,h.title,h.scheduled_on,h.operation_code,h.scheduled_at,h.zone_name
 FROM public.project_operational_calendar_history h JOIN scoped s USING(project_id)
 ORDER BY h.item_id,h.project_version DESC), items AS (
 SELECT item_id,project_id,kind,title,scheduled_on,scheduled_at,zone_name FROM latest WHERE operation_code='SCHEDULE'
 UNION ALL SELECT m.item_id,m.project_id,m.kind,m.title,m.due_date,NULL::timestamptz,NULL::text FROM public.project_schedule_items m
 JOIN scoped s USING(project_id) WHERE m.kind='MILESTONE' AND m.removed_at IS NULL
 UNION ALL SELECT t.task_id,t.project_id,'TASK_DEADLINE',t.title,t.due_date,NULL::timestamptz,NULL::text
 FROM public.tasks t JOIN public.projects d USING(project_id) WHERE t.organization_id=v_org
 AND NOT t.is_archived AND t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED')
 AND d.lifecycle_status_code NOT IN ('DELIVERED','COMPLETED','CANCELLED')
 AND public.epms_task_collaboration_scope(p_actor,t.project_id,t.task_id))
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."scheduledOn",x."itemId"),'[]'::jsonb) INTO v_result FROM
 (SELECT item_id AS "itemId",project_id AS "projectId",kind,title,scheduled_on AS "scheduledOn",scheduled_at AS "scheduledAt",zone_name AS "timezone" FROM items
 WHERE scheduled_on BETWEEN p_from AND p_to ORDER BY scheduled_on,item_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
