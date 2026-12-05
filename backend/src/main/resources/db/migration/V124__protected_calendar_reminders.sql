-- V124: immutable timed calendar revisions, organization timezone and due reminder sources.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_calendar_timezone_history (
 organization_id uuid NOT NULL REFERENCES public.organizations(organization_id), revision bigint NOT NULL CHECK(revision>0),
 actor_user_id uuid NOT NULL REFERENCES public.users(user_id),zone_name text NOT NULL,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(organization_id,revision)
);
REVOKE ALL ON public.project_calendar_timezone_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_calendar_timezone_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_calendar_timezone_history_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_calendar_timezone_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

CREATE FUNCTION public.epms_project_calendar_timezone(p_actor uuid,p_zone text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_zone text; v_revision bigint;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,p_zone IS NOT NULL);
 SELECT h.zone_name,h.revision INTO v_zone,v_revision FROM public.project_calendar_timezone_history h
 WHERE h.organization_id=v_org ORDER BY h.revision DESC LIMIT 1;
 IF p_zone IS NOT NULL THEN
  IF length(p_zone)>100 OR NOT EXISTS(SELECT 1 FROM pg_timezone_names WHERE name=p_zone)
   OR (p_zone<>'UTC' AND (position('/' IN p_zone)=0 OR p_zone LIKE 'posix/%' OR p_zone LIKE 'right/%')) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid organizational timezone'; END IF;
  IF v_zone IS DISTINCT FROM p_zone THEN
   v_revision:=coalesce(v_revision,0)+1; v_zone:=p_zone;
   INSERT INTO public.project_calendar_timezone_history(organization_id,revision,actor_user_id,zone_name)
   VALUES(v_org,v_revision,p_actor,v_zone);
  END IF;
 END IF;
 RETURN jsonb_build_object('timezone',v_zone,'revision',coalesce(v_revision,0))::text;
END $$;
ALTER FUNCTION public.epms_project_calendar_timezone(uuid,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_calendar_timezone(uuid,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_calendar_timezone(uuid,text) TO epms_rbac_runtime;

ALTER TABLE public.project_operational_calendar_history ADD COLUMN scheduled_at timestamptz,
 ADD COLUMN zone_name text,ADD COLUMN reminder_minutes integer[],
 ADD CONSTRAINT ck_project_calendar_timed CHECK(
 (scheduled_at IS NULL AND zone_name IS NULL AND reminder_minutes IS NULL) OR
 (operation_code='SCHEDULE' AND scheduled_at IS NOT NULL AND zone_name IS NOT NULL AND reminder_minutes IS NOT NULL));
CREATE TABLE public.project_calendar_reminder_sources (
 reminder_id uuid PRIMARY KEY DEFAULT uuidv7(),event_id uuid NOT NULL REFERENCES public.project_operational_calendar_history(event_id),
 minutes_before integer NOT NULL CHECK(minutes_before BETWEEN 1 AND 43200),due_at timestamptz NOT NULL,
 UNIQUE(event_id,minutes_before)
);
CREATE INDEX ix_project_calendar_reminder_due ON public.project_calendar_reminder_sources(due_at);
REVOKE ALL ON public.project_calendar_reminder_sources FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT SELECT,INSERT ON public.project_calendar_reminder_sources TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_calendar_reminder_sources_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_calendar_reminder_sources FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_operational_calendar(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_date date,p_reason text,p_at timestamptz,p_offsets text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; prior public.project_operational_calendar_history%ROWTYPE;
 v_pm boolean; v_pad boolean; v_recipient boolean; v_delivery boolean; v_review boolean; v_returned boolean;
 v_item uuid; v_kind text; v_title text; v_date date; v_items jsonb; v_milestones jsonb;
 v_zone text; v_offsets integer[]; v_event uuid;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN ('READ','SCHEDULE','CANCEL')
 OR (p_operation='READ' AND (p_version IS NOT NULL OR p_item IS NOT NULL OR p_kind IS NOT NULL OR p_title IS NOT NULL
  OR p_date IS NOT NULL OR p_reason IS NOT NULL OR p_at IS NOT NULL OR p_offsets IS NOT NULL))
 OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
 OR (p_operation='SCHEDULE' AND (p_kind IS NULL OR p_kind NOT IN ('MILESTONE','INTERIM_REVIEW','FINAL_REVIEW','TRAINING','DELIVERY','ACCEPTANCE','AAR')
  OR p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 200 OR p_date IS NULL))
 OR (p_operation='CANCEL' AND (p_item IS NULL OR p_kind IS NOT NULL OR p_title IS NOT NULL OR p_date IS NOT NULL
  OR p_at IS NOT NULL OR p_offsets IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid operational calendar command'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,CASE WHEN p_operation='READ' THEN 'PROJECT_READ' ELSE 'PROJECT_UPDATE' END);
 v_pad:=public.epms_project_delivery_pad(p_actor,p_project,false) OR public.epms_project_delivery_pad(p_actor,p_project,true)
  OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW') OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT');
 v_recipient:=public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(SELECT recipient_user_id
  FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1);
 v_delivery:=public.epms_project_delivery_verifier(p_actor,p_project);
 v_review:=EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
  AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,'REVIEW'));
 v_returned:=EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
  AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,'RETURN_ASSESSMENT'));
 IF d.project_id IS NULL OR NOT coalesce(v_pm OR v_pad OR (p_operation='READ' AND (v_recipient OR v_delivery OR v_review OR v_returned)),false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'PROJECT_CALENDAR_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.project_version),'[]'::jsonb) INTO v_items
  FROM public.project_operational_calendar_history h WHERE h.project_id=p_project AND (v_pm OR v_pad
   OR (v_recipient AND h.kind IN ('TRAINING','DELIVERY','ACCEPTANCE'))
   OR (v_delivery AND h.kind IN ('TRAINING','DELIVERY','ACCEPTANCE','AAR'))
   OR (v_review AND h.kind IN ('INTERIM_REVIEW','FINAL_REVIEW','AAR')) OR (v_returned AND h.kind='AAR'));
  SELECT coalesce(jsonb_agg(to_jsonb(s) ORDER BY s.due_date,s.item_id),'[]'::jsonb) INTO v_milestones
  FROM public.project_schedule_items s WHERE s.project_id=p_project AND s.kind='MILESTONE' AND s.removed_at IS NULL AND (v_pm OR v_pad);
  RETURN jsonb_build_object('projectId',p_project,'version',d.version,'milestones',v_milestones,'history',v_items)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF d.lifecycle_status_code IN ('ON_HOLD','COMPLETED','CANCELLED') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Calendar mutation unavailable'; END IF;
 IF p_item IS NOT NULL THEN
  SELECT * INTO prior FROM public.project_operational_calendar_history WHERE project_id=p_project AND item_id=p_item
   ORDER BY project_version DESC LIMIT 1;
  IF prior.event_id IS NULL OR prior.operation_code='CANCEL' OR (p_operation='SCHEDULE' AND prior.kind<>p_kind) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Invalid or cancelled calendar item'; END IF;
 END IF;
 v_item:=coalesce(p_item,uuidv7()); v_kind:=coalesce(p_kind,prior.kind); v_title:=coalesce(btrim(p_title),prior.title);
 v_date:=coalesce(p_date,prior.scheduled_on);
 IF v_date<d.start_date OR v_date>d.end_date THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Calendar date outside Project dates'; END IF;
 IF NOT v_pm AND NOT (CASE v_kind WHEN 'MILESTONE' THEN false
  WHEN 'INTERIM_REVIEW' THEN public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
  WHEN 'FINAL_REVIEW' THEN public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
  WHEN 'AAR' THEN public.epms_project_delivery_pad(p_actor,p_project,true)
  ELSE public.epms_project_delivery_pad(p_actor,p_project,false) END) THEN
  PERFORM public.epms_project_record_denial(p_actor,'PROJECT_CALENDAR_'||p_operation); RETURN NULL; END IF;
 IF d.lifecycle_status_code='DELIVERED' AND v_kind<>'AAR' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Only closeout scheduling remains available'; END IF;

 IF p_operation='SCHEDULE' AND p_at IS NOT NULL THEN
  SELECT h.zone_name INTO v_zone FROM public.project_calendar_timezone_history h
   WHERE h.organization_id=d.organization_id ORDER BY h.revision DESC LIMIT 1;
  IF v_zone IS NULL OR NOT isfinite(p_at) OR (p_at AT TIME ZONE v_zone)::date<>v_date THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Timed event requires configured timezone and matching date'; END IF;
  IF p_offsets IS NULL THEN v_offsets:=ARRAY[1440,60];
  ELSIF p_offsets='' THEN v_offsets:=ARRAY[]::integer[];
  ELSIF length(p_offsets)>60 OR p_offsets !~ '^[0-9]{1,5}(,[0-9]{1,5}){0,4}$' THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid reminder offsets';
  ELSE v_offsets:=string_to_array(p_offsets,',')::integer[]; END IF;
  IF EXISTS(SELECT 1 FROM unnest(v_offsets) AS x(n) WHERE n<1 OR n>43200)
   OR cardinality(v_offsets)<>(SELECT count(DISTINCT n) FROM unnest(v_offsets) AS x(n)) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid reminder offsets'; END IF;
 ELSIF p_offsets IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Untimed event cannot have reminders';
 END IF;
 INSERT INTO public.project_operational_calendar_history(item_id,organization_id,project_id,project_version,actor_user_id,
  operation_code,kind,title,scheduled_on,reason,scheduled_at,zone_name,reminder_minutes)
 VALUES(v_item,d.organization_id,p_project,d.version+1,p_actor,p_operation,v_kind,v_title,v_date,btrim(p_reason),
  p_at,v_zone,v_offsets) RETURNING event_id INTO v_event;
 IF p_at IS NOT NULL THEN
  INSERT INTO public.project_calendar_reminder_sources(event_id,minutes_before,due_at)
   SELECT v_event,n,p_at-make_interval(mins=>n) FROM unnest(v_offsets) AS x(n);
 END IF;

 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp() WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'itemId',v_item)::text;
END $$;
ALTER FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text,timestamptz,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text,timestamptz,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text,timestamptz,text) TO epms_rbac_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_operational_calendar(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_date date,p_reason text) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_project_operational_calendar(p_actor,p_project,p_operation,p_version,p_item,p_kind,p_title,p_date,p_reason,NULL,NULL)
$$;
ALTER FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner;
GRANT EXECUTE ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text) TO epms_rbac_runtime;

INSERT INTO public.project_notification_event_types(code,description,category)
 VALUES('PROJECT_CALENDAR_REMINDER','Scheduled Project calendar reminder','PARTICIPATION');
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
  AND a.source_id=r.reminder_id AND a.outcome='DELIVERED');
CREATE OR REPLACE FUNCTION public.epms_project_notification_source_scope(p_actor uuid,p_kind text,p_source uuid,
 p_org uuid,p_project uuid,p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND CASE WHEN p_kind='COMMUNICATION' THEN EXISTS(SELECT 1 FROM public.project_communications e
  WHERE e.event_id=p_source AND e.organization_id=p_org AND e.project_id=p_project AND e.author_user_id<>p_actor
  AND public.epms_project_communication_visible(p_actor,e.event_id))
 WHEN p_kind='CALENDAR_REMINDER' THEN EXISTS(
 SELECT 1 FROM public.project_calendar_reminder_sources r JOIN public.project_operational_calendar_history h USING(event_id)
 WHERE r.reminder_id=p_source AND h.organization_id=p_org AND h.project_id=p_project
 AND NOT EXISTS(SELECT 1 FROM public.project_operational_calendar_history newer
  WHERE newer.project_id=h.project_id AND newer.item_id=h.item_id AND newer.project_version>h.project_version)
 AND public.epms_project_calendar_attachment_visible(p_actor,h.project_id,h.item_id))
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
 JOIN scoped s USING(project_id) WHERE m.kind='MILESTONE' AND m.removed_at IS NULL)
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."scheduledOn",x."itemId"),'[]'::jsonb) INTO v_result FROM
 (SELECT item_id AS "itemId",project_id AS "projectId",kind,title,scheduled_on AS "scheduledOn",scheduled_at AS "scheduledAt",zone_name AS "timezone" FROM items
 WHERE scheduled_on BETWEEN p_from AND p_to ORDER BY scheduled_on,item_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
