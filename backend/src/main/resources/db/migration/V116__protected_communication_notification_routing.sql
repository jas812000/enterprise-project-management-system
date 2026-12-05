-- Route new communication notices through V113 without exposing message contents or recipients.
SELECT pg_advisory_xact_lock(1832,12);
INSERT INTO public.project_notification_event_types(code,description,category) VALUES
 ('PROJECT_COMMUNICATION_RECORDED','Project communication recorded','PARTICIPATION');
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
  'PROJECT_COMMUNICATION_RECORDED','NORMAL',occurred_at FROM public.project_communications;
CREATE FUNCTION public.epms_project_notification_source_scope(p_actor uuid,p_kind text,p_source uuid,
 p_org uuid,p_project uuid,p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_kind='COMMUNICATION' THEN EXISTS(SELECT 1 FROM public.project_communications e
  WHERE e.event_id=p_source AND e.organization_id=p_org AND e.project_id=p_project AND e.author_user_id<>p_actor
  AND public.epms_project_communication_visible(p_actor,e.event_id))
 ELSE public.epms_project_notification_scope(p_actor,p_org,p_project,p_section,p_team,p_code,p_when) END
$$;
ALTER FUNCTION public.epms_project_notification_source_scope(uuid,text,uuid,uuid,uuid,uuid,uuid,text,timestamptz)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_notification_source_scope(uuid,text,uuid,uuid,uuid,uuid,uuid,text,timestamptz)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_notification_attempt(p_kind text,p_source uuid,p_actor uuid,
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
  WHERE u.organization_id=e.organization_id AND public.epms_project_notification_source_scope(u.user_id,e.source_kind,e.source_id,e.organization_id,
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
  s.occurred_at AS "occurredAt",n.delivered_at AS "deliveredAt",rd.occurred_at AS "readAt",ack.occurred_at AS "acknowledgedAt"
 FROM public.project_notifications n JOIN public.project_notification_sources s USING(source_kind,source_id)
 LEFT JOIN public.project_notification_receipts rd ON rd.notification_id=n.notification_id AND rd.action='READ'
 LEFT JOIN public.project_notification_receipts ack ON ack.notification_id=n.notification_id AND ack.action='ACKNOWLEDGE'
 WHERE n.recipient_user_id=p_actor AND n.organization_id=v_org AND s.organization_id=v_org
 AND public.epms_project_notification_source_scope(p_actor,s.source_kind,s.source_id,v_org,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)
 ORDER BY n.delivered_at DESC,n.notification_id DESC LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_notification_receipt(p_actor uuid,p_notification uuid,p_action text) RETURNS boolean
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
 AND public.epms_project_notification_source_scope(p_actor,s.source_kind,s.source_id,v_org,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Notification unavailable'; END IF;
 INSERT INTO public.project_notification_receipts(notification_id,recipient_user_id,action)
 VALUES(p_notification,p_actor,'READ') ON CONFLICT DO NOTHING;
 IF p_action='ACKNOWLEDGE' THEN
  INSERT INTO public.project_notification_receipts(notification_id,recipient_user_id,action)
  VALUES(p_notification,p_actor,'ACKNOWLEDGE') ON CONFLICT DO NOTHING;
 END IF;
 RETURN true;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_notification_failures(p_actor uuid,p_limit integer,p_offset integer) RETURNS text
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
 AND (s.source_kind<>'COMMUNICATION' OR public.epms_project_communication_visible(p_actor,s.source_id))
 AND NOT EXISTS(SELECT 1 FROM public.project_notification_attempts b WHERE b.source_kind=a.source_kind
  AND b.source_id=a.source_id AND b.attempt_no>a.attempt_no)
 ORDER BY a.attempted_at DESC,a.source_kind,a.source_id LIMIT p_limit OFFSET p_offset) x;
 RETURN v_result::text;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_notification_retry(p_actor uuid,p_kind text,p_source uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,true);
 IF NOT EXISTS(SELECT 1 FROM public.project_notification_attempts a WHERE a.organization_id=v_org
  AND a.source_kind=p_kind AND a.source_id=p_source AND a.outcome<>'DELIVERED'
  AND (p_kind<>'COMMUNICATION' OR public.epms_project_communication_visible(p_actor,p_source))) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Retry unavailable'; END IF;
 RETURN public.epms_project_notification_attempt(p_kind,p_source,p_actor,5,30,900);
END $$;
