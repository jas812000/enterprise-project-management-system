-- Lifecycle requests are not lifecycle authority. Approvals use the existing protected transition writer.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_lifecycle_request_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), request_id uuid NOT NULL, organization_id uuid NOT NULL,
 project_id uuid NOT NULL, actor_user_id uuid NOT NULL, project_version bigint NOT NULL CHECK(project_version>0),
 request_type text NOT NULL CHECK(request_type IN ('HOLD','CANCEL')),
 operation_code text NOT NULL CHECK(operation_code IN ('REQUEST','APPROVE','REJECT')),
 reason_code text NOT NULL CHECK(length(reason_code) BETWEEN 1 AND 50),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,project_version),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE UNIQUE INDEX ux_lifecycle_request_open ON public.project_lifecycle_request_history(request_id) WHERE operation_code='REQUEST';
CREATE UNIQUE INDEX ux_lifecycle_request_decision ON public.project_lifecycle_request_history(request_id) WHERE operation_code<>'REQUEST';
CREATE INDEX ix_lifecycle_request_project ON public.project_lifecycle_request_history(project_id,project_version);
REVOKE ALL ON public.project_lifecycle_request_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_lifecycle_request_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_lifecycle_request_immutable BEFORE UPDATE OR DELETE OR TRUNCATE
 ON public.project_lifecycle_request_history FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_followup_team_lead(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.projects d JOIN public.project_team_participations p
  ON p.project_id=d.project_id AND p.organization_id=d.organization_id
 JOIN public.project_team_classifications c ON c.classification_id=p.classification_id AND c.team_id=p.team_id
  AND c.organization_id=p.organization_id AND c.team_function_code=p.team_function_code
 JOIN public.team_leadership_assignments l ON l.team_id=p.team_id AND l.organization_id=p.organization_id
 JOIN public.team_memberships m ON m.team_membership_id=l.team_membership_id AND m.team_id=l.team_id AND m.user_id=l.user_id
 JOIN public.security_user_roles r ON r.assignment_id=l.rbac_assignment_id AND r.user_id=l.user_id
 JOIN public.security_roles s ON s.role_id=r.role_id
 WHERE d.project_id=p_project AND NOT d.is_archived AND p.ended_at IS NULL AND p.assigned_at<=clock_timestamp()
  AND c.ended_at IS NULL AND c.classified_at<=clock_timestamp() AND l.user_id=p_actor AND l.ended_at IS NULL
  AND m.left_at IS NULL AND m.joined_at<=clock_timestamp() AND s.code='TEAM_LEAD' AND s.is_active
  AND r.revoked_at IS NULL AND r.valid_from<=clock_timestamp() AND (r.valid_until IS NULL OR r.valid_until>clock_timestamp())
  AND public.epms_project_role_allowed(p_actor,d.organization_id,'TEAM_LEAD','PROJECT_READ')
  AND public.epms_project_team_eligible(p.team_id,d.organization_id))
$$;
ALTER FUNCTION public.epms_project_followup_team_lead(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_followup_team_lead(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE FUNCTION public.epms_project_lifecycle_request(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_request uuid,p_type text,p_code text,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; r public.project_lifecycle_request_history%ROWTYPE;
 v_pm boolean; v_pad boolean; v_admin boolean; v_lead boolean; v_allowed boolean; v_id uuid;
 v_type text; v_code text; v_version bigint; v_items jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN ('READ','REQUEST','APPROVE','REJECT')
  OR (p_operation='READ' AND (p_version IS NOT NULL OR p_type IS NOT NULL OR p_code IS NOT NULL OR p_reason IS NOT NULL))
  OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
  OR (p_operation='REQUEST' AND (p_request IS NOT NULL OR p_type IS NULL OR p_type NOT IN ('HOLD','CANCEL') OR p_code IS NULL OR length(p_code)>50))
  OR (p_operation IN ('APPROVE','REJECT') AND (p_request IS NULL OR p_type IS NOT NULL OR p_code IS NOT NULL)) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid lifecycle request'; END IF;
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Read Committed required'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text,82302026));
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT * INTO r FROM public.project_lifecycle_request_history WHERE project_id=p_project AND request_id=p_request AND operation_code='REQUEST';
 v_pm:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE');
 v_pad:=public.epms_project_followup_pad(p_actor,p_project);
 v_admin:=public.epms_project_followup_admin(p_actor,p_project);
 v_lead:=public.epms_project_followup_team_lead(p_actor,p_project);
 v_type:=CASE WHEN p_operation='REQUEST' THEN p_type ELSE r.request_type END;
 v_code:=CASE WHEN p_operation='REQUEST' THEN p_code ELSE r.reason_code END;
 v_allowed:=CASE p_operation WHEN 'READ' THEN v_pm OR v_pad OR v_admin OR v_lead
  WHEN 'REQUEST' THEN CASE v_type WHEN 'HOLD' THEN v_pad OR v_lead WHEN 'CANCEL' THEN v_pm OR v_pad ELSE false END
  ELSE CASE v_type WHEN 'HOLD' THEN v_pm OR v_admin WHEN 'CANCEL' THEN v_admin ELSE false END END;
 IF d.project_id IS NULL OR NOT coalesce(v_allowed,false) OR (p_request IS NOT NULL AND r.request_id IS NULL) THEN
  PERFORM public.epms_project_record_denial(p_actor,'LIFECYCLE_REQUEST_'||p_operation); RETURN NULL; END IF;
 IF p_operation='READ' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.project_version),'[]'::jsonb) INTO v_items
   FROM public.project_lifecycle_request_history h WHERE h.project_id=p_project AND (p_request IS NULL OR h.request_id=p_request)
   AND (v_pm OR v_pad OR v_admin OR EXISTS(SELECT 1 FROM public.project_lifecycle_request_history original
    WHERE original.request_id=h.request_id AND original.operation_code='REQUEST' AND original.actor_user_id=p_actor));
  RETURN jsonb_build_object('projectId',p_project,'version',d.version,'events',v_items)::text;
 END IF;
 IF d.version<>p_version THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Project version'; END IF;
 IF d.lifecycle_status_code IN ('CANCELLED','COMPLETED') THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Terminal Project'; END IF;
 IF p_operation='REQUEST' THEN
  IF (v_type='HOLD' AND (d.lifecycle_status_code='ON_HOLD' OR NOT EXISTS(SELECT 1 FROM public.project_hold_reasons WHERE code=v_code AND is_active)))
   OR (v_type='CANCEL' AND NOT EXISTS(SELECT 1 FROM public.project_cancellation_reasons WHERE code=v_code AND is_active)) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Lifecycle request unavailable'; END IF;
  IF EXISTS(SELECT 1 FROM public.project_lifecycle_request_history h WHERE h.project_id=p_project AND h.request_type=v_type
   AND h.operation_code='REQUEST' AND NOT EXISTS(SELECT 1 FROM public.project_lifecycle_request_history x
    WHERE x.request_id=h.request_id AND x.operation_code<>'REQUEST')) THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Pending lifecycle request exists'; END IF;
  v_id:=uuidv7();
 ELSE
  IF EXISTS(SELECT 1 FROM public.project_lifecycle_request_history WHERE request_id=p_request AND operation_code<>'REQUEST') THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Lifecycle request already decided'; END IF;
  v_id:=p_request;
 END IF;
 IF p_operation='APPROVE' THEN
  v_version:=public.epms_project_write_lifecycle(p_actor,p_project,v_type,p_version,v_code,p_reason);
 ELSE
  v_version:=public.epms_project_followup_version(p_actor,p_project,p_version);
 END IF;
 INSERT INTO public.project_lifecycle_request_history(request_id,organization_id,project_id,actor_user_id,project_version,
  request_type,operation_code,reason_code,reason)
 VALUES(v_id,d.organization_id,p_project,p_actor,v_version,v_type,p_operation,v_code,btrim(p_reason));
 RETURN jsonb_build_object('requestId',v_id,'projectId',p_project,'version',v_version,'operation',p_operation)::text;
END $$;
ALTER FUNCTION public.epms_project_lifecycle_request(uuid,uuid,text,bigint,uuid,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_lifecycle_request(uuid,uuid,text,bigint,uuid,text,text,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_lifecycle_request(uuid,uuid,text,bigint,uuid,text,text,text) TO epms_rbac_runtime;

INSERT INTO public.project_notification_event_types(code,description,category)
 VALUES('LIFECYCLE_REQUEST_RECORDED','Lifecycle request or decision recorded','LIFECYCLE');
CREATE FUNCTION public.epms_project_record_workflow_v104() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO public.project_lifecycle_notification_events(organization_id,project_id,actor_user_id,project_version,event_code,severity)
 VALUES(NEW.organization_id,NEW.project_id,NEW.actor_user_id,NEW.project_version,'LIFECYCLE_REQUEST_RECORDED','NORMAL');
 RETURN NEW;
END $$;
ALTER FUNCTION public.epms_project_record_workflow_v104() OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_record_workflow_v104() FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_record_workflow_v104 AFTER INSERT ON public.project_lifecycle_request_history
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_record_workflow_v104();
