-- B8.3-B8.5: in-application delivery, receipts, retries and bounded escalation.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_notification_attempts (
 source_kind text NOT NULL,source_id uuid NOT NULL,organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
 attempt_no integer NOT NULL CHECK(attempt_no>0),actor_user_id uuid,
 outcome text NOT NULL CHECK(outcome IN ('DELIVERED','NO_RECIPIENTS','FAILED')),
 failure_sqlstate text CHECK(failure_sqlstate ~ '^[A-Z0-9]{5}$'),
 attempted_at timestamptz NOT NULL DEFAULT clock_timestamp(),next_retry_at timestamptz,
 automatic_limit integer NOT NULL CHECK(automatic_limit BETWEEN 1 AND 20),
 PRIMARY KEY(source_kind,source_id,attempt_no),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK((outcome='FAILED')=(failure_sqlstate IS NOT NULL)),
 CHECK(outcome<>'DELIVERED' OR next_retry_at IS NULL)
);
CREATE TABLE public.project_notifications (
 notification_id uuid PRIMARY KEY DEFAULT uuidv7(),organization_id uuid NOT NULL,
 recipient_user_id uuid NOT NULL,source_kind text NOT NULL,source_id uuid NOT NULL,
 delivery_kind text NOT NULL CHECK(delivery_kind IN ('INITIAL','UNACKNOWLEDGED','UNRESOLVED')),
 delivered_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(source_kind,source_id,recipient_user_id,delivery_kind),
 UNIQUE(notification_id,recipient_user_id),
 FOREIGN KEY(organization_id,recipient_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX ix_project_notification_inbox ON public.project_notifications(recipient_user_id,delivered_at DESC,notification_id DESC);
CREATE TABLE public.project_notification_receipts (
 notification_id uuid NOT NULL,recipient_user_id uuid NOT NULL,
 action text NOT NULL CHECK(action IN ('READ','ACKNOWLEDGE')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(notification_id,action),
 FOREIGN KEY(notification_id,recipient_user_id) REFERENCES public.project_notifications(notification_id,recipient_user_id)
);
CREATE TABLE public.project_notification_escalations (
 source_kind text NOT NULL,source_id uuid NOT NULL,
 stage text NOT NULL CHECK(stage IN ('UNACKNOWLEDGED','UNRESOLVED')),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(source_kind,source_id,stage)
);
REVOKE ALL ON public.project_notification_attempts,public.project_notifications,
 public.project_notification_receipts,public.project_notification_escalations
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_notification_attempts,public.project_notifications,
 public.project_notification_receipts,public.project_notification_escalations TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_notification_attempts_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_notification_attempts FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_notifications_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_notifications FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_notification_receipts_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_notification_receipts FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE TRIGGER trg_project_notification_escalations_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_notification_escalations FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();

CREATE FUNCTION public.epms_project_notification_page(p_limit integer,p_offset integer) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid notification page'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
END $$;
CREATE FUNCTION public.epms_project_notification_actor(p_actor uuid,p_admin boolean) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 SELECT u.organization_id INTO v_org FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
 AND EXISTS(SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles r USING(role_id)
  WHERE ur.user_id=u.user_id AND r.is_active AND ur.revoked_at IS NULL AND ur.valid_from<=clock_timestamp()
  AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp()));
 IF v_org IS NULL OR (p_admin AND NOT public.epms_project_role_allowed(p_actor,v_org,'ORG_ADMIN','PROJECT_READ')) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Notification access denied'; END IF;
 RETURN v_org;
END $$;
-- Restricted one-source dispatch. Subtransaction failures cannot lose source business history.
CREATE FUNCTION public.epms_project_notification_attempt(p_kind text,p_source uuid,p_actor uuid,
 p_max_attempts integer,p_base_seconds integer,p_max_seconds integer) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE e record; v_attempt integer; v_count integer; v_outcome text; v_state text; v_retry timestamptz;
BEGIN
 SELECT * INTO e FROM public.project_notification_sources WHERE source_kind=p_kind AND source_id=p_source;
 IF NOT FOUND THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM public.project_notification_attempts a WHERE a.source_kind=p_kind
  AND a.source_id=p_source AND a.outcome='DELIVERED') THEN RETURN false; END IF;
 SELECT coalesce(max(a.attempt_no),0)+1 INTO v_attempt FROM public.project_notification_attempts a
  WHERE a.source_kind=p_kind AND a.source_id=p_source;
 BEGIN
  INSERT INTO public.project_notifications(organization_id,recipient_user_id,source_kind,source_id,delivery_kind)
  SELECT e.organization_id,u.user_id,e.source_kind,e.source_id,'INITIAL' FROM public.users u
  WHERE u.organization_id=e.organization_id AND public.epms_project_notification_scope(u.user_id,e.organization_id,
   e.project_id,e.section_id,e.team_id,e.event_code,e.occurred_at)
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_count=ROW_COUNT;
  v_outcome:=CASE WHEN v_count>0 THEN 'DELIVERED' ELSE 'NO_RECIPIENTS' END;
 EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state=RETURNED_SQLSTATE;
  v_outcome:='FAILED';
 END;
 IF v_outcome<>'DELIVERED' AND v_attempt<p_max_attempts THEN
  v_retry:=clock_timestamp()+make_interval(secs=>least(p_max_seconds::numeric,
   p_base_seconds::numeric*power(2::numeric,least(v_attempt-1,20)))::double precision);
 END IF;
 INSERT INTO public.project_notification_attempts(source_kind,source_id,organization_id,attempt_no,actor_user_id,
  outcome,failure_sqlstate,next_retry_at,automatic_limit)
 VALUES(e.source_kind,e.source_id,e.organization_id,v_attempt,p_actor,v_outcome,v_state,v_retry,p_max_attempts);
 RETURN v_outcome='DELIVERED';
END $$;
-- Fixed actor-free automation boundary; only the restricted server datasource can call it.
CREATE FUNCTION public.epms_project_system_dispatch_notifications(p_limit integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE e record; v_count integer:=0;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR e IN SELECT s.source_kind,s.source_id FROM public.project_notification_sources s
 LEFT JOIN LATERAL (SELECT a.outcome,a.attempt_no,a.next_retry_at FROM public.project_notification_attempts a
  WHERE a.source_kind=s.source_kind AND a.source_id=s.source_id ORDER BY a.attempt_no DESC LIMIT 1) last ON true
 WHERE (last.attempt_no IS NULL OR (last.outcome<>'DELIVERED' AND last.attempt_no<5 AND last.next_retry_at<=clock_timestamp()))
 ORDER BY CASE s.severity WHEN 'CRITICAL' THEN 0 WHEN 'HIGH' THEN 1 ELSE 2 END,s.occurred_at,s.source_id LIMIT p_limit
 LOOP
  PERFORM public.epms_project_notification_attempt(e.source_kind,e.source_id,NULL,5,30,900);
  v_count:=v_count+1;
 END LOOP;
 RETURN v_count;
END $$;
CREATE FUNCTION public.epms_project_notification_inbox(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."deliveredAt" DESC,x."notificationId" DESC),'[]'::jsonb) INTO v_result
 FROM (SELECT n.notification_id AS "notificationId",s.project_id AS "projectId",s.section_id AS "sectionId",
  s.team_id AS "teamId",s.event_code AS "eventCode",s.severity,n.delivery_kind AS "deliveryKind",
  s.occurred_at AS "occurredAt",n.delivered_at AS "deliveredAt",rd.occurred_at AS "readAt",ack.occurred_at AS "acknowledgedAt"
 FROM public.project_notifications n JOIN public.project_notification_sources s USING(source_kind,source_id)
 LEFT JOIN public.project_notification_receipts rd ON rd.notification_id=n.notification_id AND rd.action='READ'
 LEFT JOIN public.project_notification_receipts ack ON ack.notification_id=n.notification_id AND ack.action='ACKNOWLEDGE'
 WHERE n.recipient_user_id=p_actor AND n.organization_id=v_org AND s.organization_id=v_org
 AND public.epms_project_notification_scope(p_actor,v_org,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)
 ORDER BY n.delivered_at DESC,n.notification_id DESC LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
CREATE FUNCTION public.epms_project_notification_receipt(p_actor uuid,p_notification uuid,p_action text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 IF p_action IS NULL OR p_action NOT IN ('READ','ACKNOWLEDGE') OR p_notification IS NULL THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid notification receipt'; END IF;
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF NOT EXISTS(SELECT 1 FROM public.project_notifications n JOIN public.project_notification_sources s USING(source_kind,source_id)
 WHERE n.notification_id=p_notification AND n.recipient_user_id=p_actor AND n.organization_id=v_org AND s.organization_id=v_org
 AND public.epms_project_notification_scope(p_actor,v_org,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Notification unavailable'; END IF;
 INSERT INTO public.project_notification_receipts(notification_id,recipient_user_id,action)
 VALUES(p_notification,p_actor,'READ') ON CONFLICT DO NOTHING;
 IF p_action='ACKNOWLEDGE' THEN
  INSERT INTO public.project_notification_receipts(notification_id,recipient_user_id,action)
  VALUES(p_notification,p_actor,'ACKNOWLEDGE') ON CONFLICT DO NOTHING;
 END IF;
 RETURN true;
END $$;
CREATE FUNCTION public.epms_project_notification_failures(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_result jsonb;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,p_offset);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,true);
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."attemptedAt" DESC),'[]'::jsonb) INTO v_result
 FROM (SELECT a.source_kind AS "sourceKind",a.source_id AS "sourceId",s.event_code AS "eventCode",s.severity,
  a.attempt_no AS "attemptNo",a.outcome,a.failure_sqlstate AS "failureSqlstate",a.attempted_at AS "attemptedAt",
  a.next_retry_at AS "nextRetryAt",a.automatic_limit AS "automaticLimit"
 FROM public.project_notification_attempts a JOIN public.project_notification_sources s USING(source_kind,source_id)
 WHERE a.organization_id=v_org AND a.outcome<>'DELIVERED'
 AND NOT EXISTS(SELECT 1 FROM public.project_notification_attempts b WHERE b.source_kind=a.source_kind
  AND b.source_id=a.source_id AND b.attempt_no>a.attempt_no)
 ORDER BY a.attempted_at DESC,a.source_kind,a.source_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
CREATE FUNCTION public.epms_project_notification_retry(p_actor uuid,p_kind text,p_source uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,true);
 IF NOT EXISTS(SELECT 1 FROM public.project_notification_attempts a WHERE a.organization_id=v_org
  AND a.source_kind=p_kind AND a.source_id=p_source AND a.outcome<>'DELIVERED') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Retry unavailable'; END IF;
 RETURN public.epms_project_notification_attempt(p_kind,p_source,p_actor,5,30,900);
END $$;

-- Acknowledging a notice never resolves an operational condition.
-- Recheck source-specific current state before raising an unresolved escalation.
CREATE FUNCTION public.epms_project_notification_condition_open(p_kind text,p_source uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.project_notification_sources s WHERE s.source_kind=p_kind AND s.source_id=p_source
  AND s.severity='CRITICAL' AND CASE s.source_kind
  WHEN 'EXECUTION_ELIGIBILITY' THEN EXISTS(SELECT 1 FROM public.project_execution_eligibility_events e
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
CREATE FUNCTION public.epms_project_system_escalate_notifications(p_limit integer,p_ack_seconds integer,p_resolution_seconds integer)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE e record; v_count integer:=0; v_inserted integer;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,0);
 IF p_ack_seconds IS NULL OR p_ack_seconds NOT BETWEEN 1 AND 86400 OR p_resolution_seconds IS NULL
  OR p_resolution_seconds NOT BETWEEN p_ack_seconds AND 604800 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid escalation timing'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR e IN SELECT s.*,st.stage FROM public.project_notification_sources s
 CROSS JOIN (VALUES ('UNACKNOWLEDGED'),('UNRESOLVED')) st(stage)
 WHERE s.severity='CRITICAL' AND public.epms_project_notification_condition_open(s.source_kind,s.source_id)
 AND EXISTS(SELECT 1 FROM public.project_notifications n WHERE n.source_kind=s.source_kind AND n.source_id=s.source_id
  AND n.delivery_kind='INITIAL' AND n.delivered_at<=clock_timestamp()-make_interval(secs=>CASE st.stage
    WHEN 'UNACKNOWLEDGED' THEN p_ack_seconds ELSE p_resolution_seconds END)
  AND (st.stage='UNRESOLVED' OR NOT EXISTS(SELECT 1 FROM public.project_notification_receipts r
   WHERE r.notification_id=n.notification_id AND r.action='ACKNOWLEDGE')))
 AND NOT EXISTS(SELECT 1 FROM public.project_notification_escalations x WHERE x.source_kind=s.source_kind AND x.source_id=s.source_id AND x.stage=st.stage)
 ORDER BY s.occurred_at,s.source_id,st.stage LIMIT p_limit LOOP
  INSERT INTO public.project_notifications(organization_id,recipient_user_id,source_kind,source_id,delivery_kind)
  SELECT e.organization_id,u.user_id,e.source_kind,e.source_id,e.stage FROM public.users u WHERE u.organization_id=e.organization_id
   AND public.epms_project_role_allowed(u.user_id,e.organization_id,'ORG_ADMIN','PROJECT_READ')
   AND public.epms_project_notification_scope(u.user_id,e.organization_id,e.project_id,e.section_id,e.team_id,e.event_code,e.occurred_at)
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_inserted=ROW_COUNT;
  IF v_inserted>0 THEN
   INSERT INTO public.project_notification_escalations(source_kind,source_id,stage) VALUES(e.source_kind,e.source_id,e.stage);
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END $$;
-- All helpers are private; only fixed public commands are exposed to the trusted RBAC datasource.
DO $$ DECLARE f regprocedure; BEGIN
 FOREACH f IN ARRAY ARRAY[
 'public.epms_project_notification_page(integer,integer)'::regprocedure,
 'public.epms_project_notification_actor(uuid,boolean)'::regprocedure,
 'public.epms_project_notification_attempt(text,uuid,uuid,integer,integer,integer)'::regprocedure,
 'public.epms_project_notification_condition_open(text,uuid)'::regprocedure,
 'public.epms_project_system_dispatch_notifications(integer)'::regprocedure,
 'public.epms_project_notification_inbox(uuid,integer,integer)'::regprocedure,
 'public.epms_project_notification_receipt(uuid,uuid,text)'::regprocedure,
 'public.epms_project_notification_failures(uuid,integer,integer)'::regprocedure,
 'public.epms_project_notification_retry(uuid,text,uuid)'::regprocedure,
 'public.epms_project_system_escalate_notifications(integer,integer,integer)'::regprocedure] LOOP
  EXECUTE format('ALTER FUNCTION %s OWNER TO epms_rbac_function_owner',f);
  EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime',f);
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.epms_project_system_dispatch_notifications(integer),
 public.epms_project_notification_inbox(uuid,integer,integer),public.epms_project_notification_receipt(uuid,uuid,text),
 public.epms_project_notification_failures(uuid,integer,integer),public.epms_project_notification_retry(uuid,text,uuid),
 public.epms_project_system_escalate_notifications(integer,integer,integer) TO epms_rbac_runtime;
