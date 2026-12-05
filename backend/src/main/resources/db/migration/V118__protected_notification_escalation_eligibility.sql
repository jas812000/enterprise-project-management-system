-- B8 acceptance: escalation must not treat a revoked recipient as currently accountable.
-- Unresolved escalation remains independent of acknowledgement and recipient revocation.
-- Reuse the source-specific scope introduced in V116; preserve ownership, grants and timing.
SELECT pg_advisory_xact_lock(1832,12);
CREATE OR REPLACE FUNCTION public.epms_project_system_escalate_notifications(p_limit integer,p_ack_seconds integer,p_resolution_seconds integer)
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
  AND (st.stage='UNRESOLVED' OR (
   public.epms_project_notification_source_scope(n.recipient_user_id,s.source_kind,s.source_id,
    s.organization_id,s.project_id,s.section_id,s.team_id,s.event_code,s.occurred_at)
   AND NOT EXISTS(SELECT 1 FROM public.project_notification_receipts r
    WHERE r.notification_id=n.notification_id AND r.action='ACKNOWLEDGE'))))
 AND NOT EXISTS(SELECT 1 FROM public.project_notification_escalations x WHERE x.source_kind=s.source_kind AND x.source_id=s.source_id AND x.stage=st.stage)
 ORDER BY s.occurred_at,s.source_id,st.stage LIMIT p_limit LOOP
  INSERT INTO public.project_notifications(organization_id,recipient_user_id,source_kind,source_id,delivery_kind)
  SELECT e.organization_id,u.user_id,e.source_kind,e.source_id,e.stage FROM public.users u WHERE u.organization_id=e.organization_id
   AND public.epms_project_role_allowed(u.user_id,e.organization_id,'ORG_ADMIN','PROJECT_READ')
   AND public.epms_project_notification_source_scope(u.user_id,e.source_kind,e.source_id,
    e.organization_id,e.project_id,e.section_id,e.team_id,e.event_code,e.occurred_at)
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_inserted=ROW_COUNT;
  IF v_inserted>0 THEN
   INSERT INTO public.project_notification_escalations(source_kind,source_id,stage) VALUES(e.source_kind,e.source_id,e.stage);
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END $$;
ALTER FUNCTION public.epms_project_system_escalate_notifications(integer,integer,integer)
 OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_system_escalate_notifications(integer,integer,integer)
 FROM PUBLIC,epms_app,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_system_escalate_notifications(integer,integer,integer)
 TO epms_rbac_runtime;
