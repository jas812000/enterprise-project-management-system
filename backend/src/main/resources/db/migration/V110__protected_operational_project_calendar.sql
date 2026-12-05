-- Protected operational calendar, retaining immutable schedule revisions and setup milestones.
SELECT pg_advisory_xact_lock(1832,12);
CREATE TABLE public.project_operational_calendar_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), item_id uuid NOT NULL, organization_id uuid NOT NULL, project_id uuid NOT NULL,
 project_version bigint NOT NULL CHECK(project_version>0), actor_user_id uuid NOT NULL,
 operation_code text NOT NULL CHECK(operation_code IN ('SCHEDULE','CANCEL')),
 kind text NOT NULL CHECK(kind IN ('MILESTONE','INTERIM_REVIEW','FINAL_REVIEW','TRAINING','DELIVERY','ACCEPTANCE','AAR')),
 title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 200), scheduled_on date NOT NULL,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(), UNIQUE(project_id,project_version),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id)
);
CREATE INDEX ix_project_calendar_scope ON public.project_operational_calendar_history(project_id,item_id,project_version DESC);
REVOKE ALL ON public.project_operational_calendar_history FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT SELECT,INSERT ON public.project_operational_calendar_history TO epms_rbac_function_owner;
CREATE TRIGGER trg_project_calendar_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON public.project_operational_calendar_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_project_history_immutable();
CREATE FUNCTION public.epms_project_operational_calendar(p_actor uuid,p_project uuid,p_operation text,p_version bigint,
 p_item uuid,p_kind text,p_title text,p_date date,p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; prior public.project_operational_calendar_history%ROWTYPE;
 v_pm boolean; v_pad boolean; v_recipient boolean; v_delivery boolean; v_review boolean; v_returned boolean;
 v_item uuid; v_kind text; v_title text; v_date date; v_items jsonb; v_milestones jsonb;
BEGIN
 IF p_actor IS NULL OR p_project IS NULL OR p_operation IS NULL OR p_operation NOT IN ('READ','SCHEDULE','CANCEL')
 OR (p_operation='READ' AND (p_version IS NOT NULL OR p_item IS NOT NULL OR p_kind IS NOT NULL OR p_title IS NOT NULL
  OR p_date IS NOT NULL OR p_reason IS NOT NULL))
 OR (p_operation<>'READ' AND (p_version IS NULL OR p_version<0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500))
 OR (p_operation='SCHEDULE' AND (p_kind IS NULL OR p_kind NOT IN ('MILESTONE','INTERIM_REVIEW','FINAL_REVIEW','TRAINING','DELIVERY','ACCEPTANCE','AAR')
  OR p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 200 OR p_date IS NULL))
 OR (p_operation='CANCEL' AND (p_item IS NULL OR p_kind IS NOT NULL OR p_title IS NOT NULL OR p_date IS NOT NULL)) THEN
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
 INSERT INTO public.project_operational_calendar_history(item_id,organization_id,project_id,project_version,actor_user_id,
  operation_code,kind,title,scheduled_on,reason)
 VALUES(v_item,d.organization_id,p_project,d.version+1,p_actor,p_operation,v_kind,v_title,v_date,btrim(p_reason));
 UPDATE public.projects SET version=version+1,updated_by_user_id=p_actor,updated_at=clock_timestamp() WHERE project_id=p_project RETURNING * INTO d;
 INSERT INTO public.project_draft_history(organization_id,project_id,actor_user_id,operation,version,snapshot)
 VALUES(d.organization_id,p_project,p_actor,'SAVE',d.version,to_jsonb(d));
 RETURN jsonb_build_object('projectId',p_project,'version',d.version,'itemId',v_item)::text;
END $$;
ALTER FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_operational_calendar(uuid,uuid,text,bigint,uuid,text,text,date,text) TO epms_rbac_runtime;
