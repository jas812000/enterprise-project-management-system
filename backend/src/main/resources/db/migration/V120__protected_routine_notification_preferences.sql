-- V120: routine communication notification preferences; default opt-in, mandatory alerts unchanged.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_notification_preference_history (
 organization_id uuid NOT NULL, user_id uuid NOT NULL, revision bigint NOT NULL CHECK(revision>0),
 communication_enabled boolean NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(user_id,revision),
 FOREIGN KEY(organization_id,user_id) REFERENCES public.users(organization_id,user_id)
);
REVOKE ALL ON public.project_notification_preference_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_notification_preference_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_notification_preferences_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_notification_preference_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_notification_preferences(p_actor uuid,p_enabled boolean,p_write boolean) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_revision bigint; v_enabled boolean;
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 v_org:=public.epms_project_notification_actor(p_actor,false);
 IF p_write IS NULL OR (p_write AND p_enabled IS NULL) OR (NOT p_write AND p_enabled IS NOT NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid notification preference command'; END IF;
 SELECT h.revision,h.communication_enabled INTO v_revision,v_enabled
 FROM public.project_notification_preference_history h WHERE h.user_id=p_actor AND h.organization_id=v_org
 ORDER BY h.revision DESC LIMIT 1;
 v_revision:=coalesce(v_revision,0); v_enabled:=coalesce(v_enabled,true);
 IF p_write AND v_enabled IS DISTINCT FROM p_enabled THEN
  v_revision:=v_revision+1; v_enabled:=p_enabled;
  INSERT INTO public.project_notification_preference_history(organization_id,user_id,revision,communication_enabled)
  VALUES(v_org,p_actor,v_revision,v_enabled);
 END IF;
 RETURN jsonb_build_object('communicationEnabled',v_enabled,'revision',v_revision)::text;
END $$;
ALTER FUNCTION public.epms_project_notification_preferences(uuid,boolean,boolean) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_notification_preferences(uuid,boolean,boolean)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_notification_preferences(uuid,boolean,boolean) TO epms_rbac_runtime;
CREATE FUNCTION public.epms_project_notification_preference_allows(p_actor uuid,p_org uuid,p_kind text,p_severity text)
RETURNS boolean LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE WHEN p_kind='COMMUNICATION' AND p_severity='NORMAL' THEN coalesce((
 SELECT h.communication_enabled FROM public.project_notification_preference_history h
 WHERE h.user_id=p_actor AND h.organization_id=p_org ORDER BY h.revision DESC LIMIT 1),true) ELSE true END
$$;
ALTER FUNCTION public.epms_project_notification_preference_allows(uuid,uuid,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_notification_preference_allows(uuid,uuid,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
-- Distinguish all eligible recipients opting out from failures or absence of eligible recipients.
ALTER TABLE public.project_notification_attempts DROP CONSTRAINT project_notification_attempts_outcome_check;
ALTER TABLE public.project_notification_attempts ADD CONSTRAINT project_notification_attempts_outcome_check
 CHECK(outcome IN ('DELIVERED','NO_RECIPIENTS','FAILED','SUPPRESSED'));
ALTER TABLE public.project_notification_attempts ADD CONSTRAINT project_notification_suppressed_terminal
 CHECK(outcome<>'SUPPRESSED' OR next_retry_at IS NULL);
CREATE OR REPLACE FUNCTION public.epms_project_notification_attempt(p_kind text,p_source uuid,p_actor uuid,
 p_max_attempts integer,p_base_seconds integer,p_max_seconds integer) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE e record; v_attempt integer; v_count integer; v_eligible integer; v_preferred integer; v_outcome text; v_state text; v_retry timestamptz;
BEGIN
 SELECT * INTO e FROM public.project_notification_sources WHERE source_kind=p_kind AND source_id=p_source;
 IF NOT FOUND THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM public.project_notification_attempts a WHERE a.source_kind=p_kind
  AND a.source_id=p_source AND a.outcome IN ('DELIVERED','SUPPRESSED')) THEN RETURN false; END IF;
 SELECT coalesce(max(a.attempt_no),0)+1 INTO v_attempt FROM public.project_notification_attempts a
  WHERE a.source_kind=p_kind AND a.source_id=p_source;
 BEGIN
  WITH eligible AS MATERIALIZED (SELECT u.user_id,
   public.epms_project_notification_preference_allows(u.user_id,e.organization_id,e.source_kind,e.severity) AS allowed
   FROM public.users u WHERE u.organization_id=e.organization_id
   AND public.epms_project_notification_source_scope(u.user_id,e.source_kind,e.source_id,e.organization_id,
    e.project_id,e.section_id,e.team_id,e.event_code,e.occurred_at)), inserted AS (
   INSERT INTO public.project_notifications(organization_id,recipient_user_id,source_kind,source_id,delivery_kind)
   SELECT e.organization_id,user_id,e.source_kind,e.source_id,'INITIAL' FROM eligible WHERE allowed
   ON CONFLICT DO NOTHING RETURNING 1)
  SELECT (SELECT count(*) FROM inserted),(SELECT count(*) FROM eligible),
   (SELECT count(*) FROM eligible WHERE allowed) INTO v_count,v_eligible,v_preferred;
  v_outcome:=CASE WHEN v_count>0 THEN 'DELIVERED' WHEN v_eligible>0 AND v_preferred=0 THEN 'SUPPRESSED'
   ELSE 'NO_RECIPIENTS' END;
 EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state=RETURNED_SQLSTATE;
  v_outcome:='FAILED';
 END;
 IF v_outcome NOT IN ('DELIVERED','SUPPRESSED') AND v_attempt<p_max_attempts THEN
  v_retry:=clock_timestamp()+make_interval(secs=>least(p_max_seconds::numeric,
   p_base_seconds::numeric*power(2::numeric,least(v_attempt-1,20)))::double precision);
 END IF;
 INSERT INTO public.project_notification_attempts(source_kind,source_id,organization_id,attempt_no,actor_user_id,
  outcome,failure_sqlstate,next_retry_at,automatic_limit)
 VALUES(e.source_kind,e.source_id,e.organization_id,v_attempt,p_actor,v_outcome,v_state,v_retry,p_max_attempts);
 RETURN v_outcome='DELIVERED';
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_system_dispatch_notifications(p_limit integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE e record; v_count integer:=0;
BEGIN
 PERFORM public.epms_project_notification_page(p_limit,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 FOR e IN SELECT s.source_kind,s.source_id FROM public.project_notification_sources s
 LEFT JOIN LATERAL (SELECT a.outcome,a.attempt_no,a.next_retry_at FROM public.project_notification_attempts a
  WHERE a.source_kind=s.source_kind AND a.source_id=s.source_id ORDER BY a.attempt_no DESC LIMIT 1) last ON true
 WHERE (last.attempt_no IS NULL OR (last.outcome NOT IN ('DELIVERED','SUPPRESSED') AND last.attempt_no<5 AND last.next_retry_at<=clock_timestamp()))
 ORDER BY CASE s.severity WHEN 'CRITICAL' THEN 0 WHEN 'HIGH' THEN 1 ELSE 2 END,s.occurred_at,s.source_id LIMIT p_limit
 LOOP
  PERFORM public.epms_project_notification_attempt(e.source_kind,e.source_id,NULL,5,30,900);
  v_count:=v_count+1;
 END LOOP;
 RETURN v_count;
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
 WHERE a.organization_id=v_org AND a.outcome NOT IN ('DELIVERED','SUPPRESSED')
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
  AND a.source_kind=p_kind AND a.source_id=p_source AND a.outcome NOT IN ('DELIVERED','SUPPRESSED')
  AND NOT EXISTS(SELECT 1 FROM public.project_notification_attempts terminal
   WHERE terminal.source_kind=a.source_kind AND terminal.source_id=a.source_id AND terminal.outcome='SUPPRESSED')
  AND (p_kind<>'COMMUNICATION' OR public.epms_project_communication_visible(p_actor,p_source))) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Retry unavailable'; END IF;
 RETURN public.epms_project_notification_attempt(p_kind,p_source,p_actor,5,30,900);
END $$;
