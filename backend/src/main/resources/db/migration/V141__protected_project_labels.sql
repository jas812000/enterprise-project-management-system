-- Project-scoped label catalog, historical Task-label assignments and scoped Board filters.
SELECT pg_advisory_xact_lock(1832,12);
ALTER TABLE public.project_governance_denial_history
 DROP CONSTRAINT project_governance_denial_history_operation_check;
ALTER TABLE public.project_governance_denial_history
 ADD CONSTRAINT project_governance_denial_history_operation_check
 CHECK (operation IN ('TERMINOLOGY','CLASSIFICATION','SECTIONS','SECTION_HISTORY','CLASSIFICATION_READ',
 'CLASSIFICATION_HISTORY','DENIAL_HISTORY','DRAFT_CREATE','DRAFT_READ','DRAFT_SAVE','DRAFT_ARCHIVE',
 'SCHEDULE_READ','SCHEDULE_SAVE','CRITERIA_READ','CRITERIA_SAVE','APPOINT_PM','APPOINT_PAD','ALLOCATE_TEAM',
 'RECIPIENT_DESIGNATE','CRITERIA_AGREEMENT','CRITERIA_VERIFICATION','SCHEDULE_REMOVE','READINESS_READ','FINALIZE',
 'EXTERNAL_EVIDENCE_RECORD','EXTERNAL_EVIDENCE_READ','EXTERNAL_EVIDENCE_REVIEW','EXTERNAL_EVIDENCE_SUPERSEDE',
 'FINALIZED_PROJECT_READ','REPLACE_PM','PAD_APPOINTMENT_READ','REPLACE_PAD','ALTERNATE_READ','ALTERNATE_CHANGE','EMERGENCY_SUCCESSION','REMOVE_TEAM','REPLACE_TEAM','TEAM_JOIN_PROJECT_CONFLICT','LIFECYCLE_START','LIFECYCLE_HOLD','LIFECYCLE_RESUME','LIFECYCLE_CANCEL',
 'INTERIM_REQUEST','INTERIM_ASSIGN','INTERIM_COMPLETE','INTERIM_READ',
 'INTERIM_FOLLOWUP_READ',
 'INTERIM_FOLLOWUP_CLARIFY',
 'INTERIM_FOLLOWUP_RESPOND',
 'INTERIM_FOLLOWUP_REVISE',
 'INTERIM_FOLLOWUP_PROPOSE_AMENDMENT',
 'INTERIM_FOLLOWUP_APPROVE_AMENDMENT',
 'INTERIM_FOLLOWUP_REJECT_AMENDMENT',
 'INTERIM_FOLLOWUP_ESCALATE',
 'INTERIM_FOLLOWUP_ACKNOWLEDGE_ESCALATION',
 'LIFECYCLE_REQUEST_READ',
 'LIFECYCLE_REQUEST_REQUEST',
 'LIFECYCLE_REQUEST_APPROVE',
 'LIFECYCLE_REQUEST_REJECT',
 'OPERATIONAL_BLOCKER_READ',
 'OPERATIONAL_BLOCKER_REPORT',
 'OPERATIONAL_BLOCKER_BEGIN_RESOLUTION',
 'OPERATIONAL_BLOCKER_SUBMIT_EVIDENCE',
 'OPERATIONAL_BLOCKER_VERIFY',
 'OPERATIONAL_BLOCKER_REJECT_EVIDENCE',
 'OPERATIONAL_BLOCKER_REASSIGN',
 'FINAL_REVIEW_READ',
 'FINAL_REVIEW_REQUEST',
 'FINAL_REVIEW_ASSIGN',
 'FINAL_REVIEW_FINDINGS',
 'FINAL_REVIEW_APPROVE',
 'FINAL_REVIEW_RETURN',
 'RETURNED_READ',
 'RETURNED_ASSIGN',
 'RETURNED_DEFICIENCY',
 'RETURNED_SUBMIT',
 'RETURNED_VERIFY',
 'RETURNED_REJECT',
 'RETURNED_RESTART',
 'DELIVERY_READ',
 'DELIVERY_ASSIGN',
 'DELIVERY_TRAIN',
 'DELIVERY_TRAIN_ACK',
 'DELIVERY_HANDOVER',
 'DELIVERY_HANDOVER_ACK',
 'DELIVERY_VERIFY_CRITERION',
 'DELIVERY_ACCEPT_CRITERION',
 'DELIVERY_REJECT_CRITERION',
 'DELIVERY_RECORD_EXTERNAL',
 'DELIVERY_APPROVE_EXTERNAL',
 'DELIVERY_REJECT_EXTERNAL',
 'DELIVERY_DELIVER',
 'DELIVERY_AAR_RECORD',
 'DELIVERY_AAR_VERIFY',
 'DELIVERY_COMPLETE',
 'PROJECT_CALENDAR_READ','PROJECT_CALENDAR_SCHEDULE','PROJECT_CALENDAR_CANCEL','TASK_CREATE','TASK_UPDATE','TASK_READ','TASK_ASSIGN','TASK_SELECT','TASK_REASSIGN','TASK_DEPENDENCY_ADD','TASK_START','TASK_SUBMIT','TASK_RETURN','TASK_APPROVE','TASK_RESTART',
 'TASK_HOLD','TASK_RESUME','TASK_CANCEL','TASK_DEPENDENCY_REMOVE','TASK_HISTORY_READ','LABEL_LIST','LABEL_CREATE','LABEL_UPDATE','LABEL_ARCHIVE',
 'TASK_LABEL_LIST','TASK_LABEL_ASSIGN','TASK_LABEL_REMOVE'));
CREATE TABLE public.labels (
 label_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 name varchar(100) NOT NULL CHECK (name<>'' AND name=btrim(regexp_replace(name,'[[:space:]]+',' ','g'))),
 description text CHECK(length(description)<=10000), color_hex varchar(7) CHECK(color_hex ~ '^#[0-9A-Fa-f]{6}$'),
 created_by_user_id uuid NOT NULL, updated_by_user_id uuid NOT NULL, archived_by_user_id uuid,
 is_archived boolean NOT NULL DEFAULT false, archived_at timestamptz, archive_reason text,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 version bigint NOT NULL DEFAULT 0 CHECK(version>=0),
 UNIQUE(organization_id,project_id,label_id),
 FOREIGN KEY(organization_id,project_id) REFERENCES public.projects(organization_id,project_id),
 FOREIGN KEY(organization_id,created_by_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,updated_by_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,archived_by_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK(CASE WHEN is_archived THEN archived_at IS NOT NULL AND archived_by_user_id IS NOT NULL
  AND archive_reason IS NOT NULL AND length(btrim(archive_reason)) BETWEEN 1 AND 2000
  ELSE archived_at IS NULL AND archived_by_user_id IS NULL AND archive_reason IS NULL END));
CREATE UNIQUE INDEX ux_labels_project_name ON public.labels(project_id,lower(name));
CREATE TABLE public.task_labels (
 task_label_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 task_id uuid NOT NULL, label_id uuid NOT NULL, created_by_user_id uuid NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), removed_at timestamptz, removed_by_user_id uuid,
 FOREIGN KEY(organization_id,project_id,task_id) REFERENCES public.tasks(organization_id,project_id,task_id),
 FOREIGN KEY(organization_id,project_id,label_id) REFERENCES public.labels(organization_id,project_id,label_id),
 FOREIGN KEY(organization_id,created_by_user_id) REFERENCES public.users(organization_id,user_id),
 FOREIGN KEY(organization_id,removed_by_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK(CASE WHEN removed_at IS NULL THEN removed_by_user_id IS NULL
  ELSE removed_by_user_id IS NOT NULL AND removed_at>=created_at END));
CREATE UNIQUE INDEX ux_task_labels_current ON public.task_labels(task_id,label_id) WHERE removed_at IS NULL;
CREATE INDEX ix_task_labels_label ON public.task_labels(label_id,task_id) WHERE removed_at IS NULL;
CREATE TABLE public.label_history (
 event_id uuid PRIMARY KEY DEFAULT uuidv7(), organization_id uuid NOT NULL, project_id uuid NOT NULL,
 label_id uuid NOT NULL, task_id uuid, actor_user_id uuid NOT NULL,
 operation text NOT NULL CHECK(operation IN ('CREATE','UPDATE','ARCHIVE','ASSIGN','REMOVE')),
 old_snapshot jsonb, new_snapshot jsonb NOT NULL, override_reason text,
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(organization_id,project_id,label_id) REFERENCES public.labels(organization_id,project_id,label_id),
 FOREIGN KEY(organization_id,project_id,task_id) REFERENCES public.tasks(organization_id,project_id,task_id),
 FOREIGN KEY(organization_id,actor_user_id) REFERENCES public.users(organization_id,user_id),
 CHECK((operation IN ('ASSIGN','REMOVE'))=(task_id IS NOT NULL)));
CREATE INDEX ix_label_history_label ON public.label_history(label_id,occurred_at,event_id);
REVOKE ALL ON public.labels,public.task_labels,public.label_history FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner,epms_rbac_function_owner;
GRANT SELECT,INSERT,UPDATE ON public.labels,public.task_labels TO epms_rbac_function_owner;
GRANT SELECT,INSERT ON public.label_history TO epms_rbac_function_owner;
CREATE FUNCTION public.epms_label_write_guard() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user<>'epms_rbac_function_owner' OR TG_OP NOT IN ('INSERT','UPDATE') THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Label mutation requires protected authority'; END IF;
 IF TG_TABLE_NAME='label_history' AND TG_OP<>'INSERT' THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Label history is immutable'; END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.epms_label_write_guard() FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
CREATE TRIGGER trg_labels_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.labels
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_label_write_guard();
CREATE TRIGGER trg_task_labels_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.task_labels
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_label_write_guard();
CREATE TRIGGER trg_label_history_protected BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.label_history
 FOR EACH STATEMENT EXECUTE FUNCTION public.epms_label_write_guard();

CREATE FUNCTION public.epms_label_catalog(p_actor uuid,p_project uuid,p_operation text,p_label uuid,
 p_version bigint,p_name text,p_description text,p_color text,p_override_reason text,p_archive_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; l public.labels%ROWTYPE; v_old jsonb; v_name text; v_reason text;
 v_similar boolean; v_result jsonb;
BEGIN
 IF p_operation IS NULL OR p_operation NOT IN ('LIST','CREATE','UPDATE','ARCHIVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Label operation'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Label operation requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED' FOR UPDATE;
 IF NOT FOUND THEN PERFORM public.epms_project_record_denial(p_actor,'LABEL_'||p_operation); RETURN NULL; END IF;
 IF p_operation='LIST' THEN
  IF NOT coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
      OR public.epms_project_development_actor(p_actor,p_project),false) THEN
   PERFORM public.epms_project_record_denial(p_actor,'LABEL_LIST'); RETURN NULL; END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY lower(x.name),x.label_id),'[]'::jsonb) INTO v_result
   FROM public.labels x WHERE x.project_id=p_project;
  RETURN v_result::text;
 END IF;
 IF NOT coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE'),false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'LABEL_'||p_operation); RETURN NULL; END IF;
 IF d.lifecycle_status_code NOT IN ('PLANNED','IN_PROGRESS','RETURNED') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Label catalog is read-only in current Project state'; END IF;
 IF p_operation='CREATE' THEN
  IF p_label IS NOT NULL OR p_version IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Label creation identifiers'; END IF;
 ELSE
  SELECT * INTO l FROM public.labels WHERE project_id=p_project AND label_id=p_label FOR UPDATE;
  IF NOT FOUND THEN PERFORM public.epms_project_record_denial(p_actor,'LABEL_'||p_operation); RETURN NULL; END IF;
  IF p_version IS NULL OR p_version<>l.version THEN
   RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Label version'; END IF;
  IF l.is_archived THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Archived Label is read-only'; END IF;
  v_old:=to_jsonb(l);
 END IF;
 IF p_operation='ARCHIVE' THEN
  IF p_archive_reason IS NULL OR length(btrim(p_archive_reason)) NOT BETWEEN 1 AND 2000
   OR p_name IS NOT NULL OR p_description IS NOT NULL OR p_color IS NOT NULL OR p_override_reason IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Label archive request'; END IF;
  UPDATE public.labels SET is_archived=true,archived_at=clock_timestamp(),archived_by_user_id=p_actor,
   archive_reason=btrim(p_archive_reason),updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
   WHERE label_id=p_label RETURNING * INTO l;
 ELSE
  v_name:=btrim(regexp_replace(p_name,'[[:space:]]+',' ','g'));
  v_reason:=nullif(btrim(regexp_replace(p_override_reason,'[[:space:]]+',' ','g')),'');
  IF v_name IS NULL OR length(v_name) NOT BETWEEN 1 AND 100 OR public.epms_team_name_key(v_name)=''
   OR length(p_description)>10000 OR (p_color IS NOT NULL AND p_color !~ '^#[0-9A-Fa-f]{6}$')
   OR p_archive_reason IS NOT NULL OR (p_override_reason IS NOT NULL AND (v_reason IS NULL OR length(v_reason)>500)) THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Label fields'; END IF;
  IF EXISTS(SELECT 1 FROM public.labels x WHERE x.project_id=p_project AND x.label_id IS DISTINCT FROM p_label
     AND lower(x.name)=lower(v_name)) THEN
   RAISE EXCEPTION USING ERRCODE='23505',MESSAGE='Duplicate Label name'; END IF;
  v_similar:= (p_operation='CREATE' OR lower(l.name) IS DISTINCT FROM lower(v_name)) AND EXISTS(
   SELECT 1 FROM public.labels x WHERE x.project_id=p_project AND x.label_id IS DISTINCT FROM p_label
    AND public.epms_team_names_similar(x.name,v_name));
  IF v_similar AND v_reason IS NULL THEN
   RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Similar Label name requires authorized override'; END IF;
  IF NOT v_similar AND v_reason IS NOT NULL THEN
   RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='No similarity conflict to override'; END IF;
  IF p_operation='CREATE' THEN
   INSERT INTO public.labels(organization_id,project_id,name,description,color_hex,created_by_user_id,updated_by_user_id)
    VALUES(d.organization_id,p_project,v_name,p_description,upper(p_color),p_actor,p_actor) RETURNING * INTO l;
  ELSE
   UPDATE public.labels SET name=v_name,description=p_description,color_hex=upper(p_color),version=version+1,
    updated_by_user_id=p_actor,updated_at=clock_timestamp() WHERE label_id=p_label RETURNING * INTO l;
  END IF;
 END IF;
 INSERT INTO public.label_history(organization_id,project_id,label_id,actor_user_id,operation,
  old_snapshot,new_snapshot,override_reason) VALUES(d.organization_id,p_project,l.label_id,p_actor,p_operation,
   v_old,to_jsonb(l),v_reason);
 RETURN to_jsonb(l)::text;
END $$;

CREATE FUNCTION public.epms_task_label_command(p_actor uuid,p_project uuid,p_task uuid,p_operation text,
 p_label uuid,p_version bigint) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE d public.projects%ROWTYPE; t public.tasks%ROWTYPE; l public.labels%ROWTYPE;
 a public.task_labels%ROWTYPE; v_old jsonb; v_allowed boolean; v_result jsonb;
BEGIN
 IF p_operation IS NULL OR p_operation NOT IN ('LIST','ASSIGN','REMOVE') THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task Label operation'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task Label operation requires Read Committed isolation'; END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT * INTO d FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED' FOR UPDATE;
 SELECT * INTO t FROM public.tasks WHERE project_id=p_project AND task_id=p_task AND NOT is_archived FOR UPDATE;
 IF d.project_id IS NULL OR t.task_id IS NULL THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_LABEL_'||p_operation); RETURN NULL; END IF;
 IF p_operation='LIST' THEN
  v_allowed:=public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT');
 ELSE
  v_allowed:=public.epms_project_stage_team_ready(p_project,t.participation_id,'DEVELOPMENT') AND (
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_UPDATE') OR
   (public.epms_project_stage_lead(p_actor,p_project,t.participation_id,'DEVELOPMENT') AND
    public.epms_project_role_allowed(p_actor,d.organization_id,'TEAM_LEAD','TASK_ASSIGN')))
   AND ((d.lifecycle_status_code IN ('PLANNED','IN_PROGRESS') AND t.deficiency_event_id IS NULL) OR
    (d.lifecycle_status_code='RETURNED' AND public.epms_task_corrective_available(p_project,t.deficiency_event_id)));
 END IF;
 IF NOT coalesce(v_allowed,false) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_LABEL_'||p_operation); RETURN NULL; END IF;
 IF p_operation='LIST' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY lower(x.name),x.label_id),'[]'::jsonb) INTO v_result
   FROM public.task_labels j JOIN public.labels x USING(label_id) WHERE j.task_id=p_task AND j.removed_at IS NULL;
  RETURN v_result::text;
 END IF;
 SELECT * INTO l FROM public.labels WHERE project_id=p_project AND label_id=p_label FOR UPDATE;
 IF NOT FOUND THEN PERFORM public.epms_project_record_denial(p_actor,'TASK_LABEL_'||p_operation); RETURN NULL; END IF;
 IF p_version IS NULL OR p_version<>t.version THEN
  RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='Stale Task version'; END IF;
 IF t.lifecycle_status_code IN ('COMPLETED','CANCELLED','IN_REVIEW','ON_HOLD') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task Label change conflicts with current state'; END IF;
 IF p_operation='ASSIGN' THEN
  IF l.is_archived THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Archived Label cannot be assigned'; END IF;
  INSERT INTO public.task_labels(organization_id,project_id,task_id,label_id,created_by_user_id)
   VALUES(t.organization_id,p_project,p_task,p_label,p_actor) RETURNING * INTO a;
 ELSE
  SELECT * INTO a FROM public.task_labels WHERE task_id=p_task AND label_id=p_label AND removed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Task Label is not assigned'; END IF;
  v_old:=to_jsonb(a)||jsonb_build_object('label',to_jsonb(l));
  UPDATE public.task_labels SET removed_at=clock_timestamp(),removed_by_user_id=p_actor
   WHERE task_label_id=a.task_label_id RETURNING * INTO a;
 END IF;
 UPDATE public.tasks SET updated_by_user_id=p_actor,updated_at=clock_timestamp(),version=version+1
  WHERE task_id=p_task RETURNING * INTO t;
 INSERT INTO public.label_history(organization_id,project_id,label_id,task_id,actor_user_id,operation,
  old_snapshot,new_snapshot) VALUES(t.organization_id,p_project,p_label,p_task,p_actor,p_operation,v_old,
  to_jsonb(a)||jsonb_build_object('label',to_jsonb(l),'task_version',t.version));
 RETURN (to_jsonb(a)||jsonb_build_object('task_version',t.version))::text;
END $$;

CREATE FUNCTION public.epms_task_board_sorted(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer,p_sort text,p_label uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_org uuid; v_pm boolean; v_zone text; v_result jsonb;
BEGIN
 IF p_sort IS NULL OR p_sort NOT IN ('DUE','START','PRIORITY','TITLE','UPDATED') OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 OR p_offset IS NULL OR p_offset<0
  OR length(p_search)>200 OR (p_column IS NOT NULL AND p_column NOT IN
  ('AWAITING','ASSIGNED','IN_PROGRESS','IN_REVIEW','COMPLETED','CANCELLED')) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid Task Board filter';
 END IF;
 PERFORM pg_advisory_xact_lock(1832,12);
 SELECT organization_id INTO v_org FROM public.projects WHERE project_id=p_project AND NOT is_archived
  AND setup_status_code='FINALIZED';
 v_pm:=coalesce(public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ'),false);
 IF v_org IS NULL OR NOT (v_pm OR public.epms_project_development_actor(p_actor,p_project)) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL;
 END IF;
 IF p_label IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.labels WHERE project_id=p_project AND label_id=p_label) THEN
  PERFORM public.epms_project_record_denial(p_actor,'TASK_READ'); RETURN NULL; END IF;
 SELECT zone_name INTO v_zone FROM public.project_calendar_timezone_history WHERE organization_id=v_org
  ORDER BY revision DESC LIMIT 1;
 WITH visible AS (
  SELECT t.task_id,t.title,t.priority_code,t.start_date,t.due_date,t.version,t.lifecycle_status_code,
    t.resume_status_code,t.updated_at,
    (SELECT coalesce(jsonb_agg(jsonb_build_object('label_id',l.label_id,'name',l.name,
      'color_hex',l.color_hex,'is_archived',l.is_archived) ORDER BY lower(l.name),l.label_id),'[]'::jsonb)
     FROM public.task_labels j JOIN public.labels l USING(label_id)
     WHERE j.task_id=t.task_id AND j.removed_at IS NULL) AS labels,p.team_id,tm.name AS team_name,a.user_id AS assignee_id,
    CASE WHEN t.lifecycle_status_code='ON_HOLD' THEN t.resume_status_code ELSE t.lifecycle_status_code END AS effective_status,
    (t.lifecycle_status_code NOT IN ('COMPLETED','CANCELLED') AND
     t.due_date < (clock_timestamp() AT TIME ZONE coalesce(v_zone,'UTC'))::date) AS overdue
  FROM public.tasks t JOIN public.project_team_participations p ON p.participation_id=t.participation_id
   JOIN public.teams tm ON tm.team_id=p.team_id
   LEFT JOIN public.task_assignments a ON a.task_id=t.task_id AND a.unassigned_at IS NULL
   AND public.epms_project_stage_member(a.user_id,p_project,t.participation_id,'DEVELOPMENT')
   AND (public.epms_project_role_allowed(a.user_id,t.organization_id,'MEMBER','TASK_UPDATE_ASSIGNED')
    OR public.epms_project_role_allowed(a.user_id,t.organization_id,'TEAM_LEAD','TASK_UPDATE_ASSIGNED'))
  WHERE t.project_id=p_project AND NOT t.is_archived AND (v_pm OR
   public.epms_project_stage_member(p_actor,p_project,t.participation_id,'DEVELOPMENT'))
   AND (p_team IS NULL OR p.team_id=p_team)
   AND (p_label IS NULL OR EXISTS(SELECT 1 FROM public.task_labels j WHERE j.task_id=t.task_id
     AND j.label_id=p_label AND j.removed_at IS NULL))
   AND (coalesce(p_include_cancelled,false) OR t.lifecycle_status_code<>'CANCELLED')
   AND (p_search IS NULL OR strpos(lower(t.title),lower(p_search))>0)
 ), classified AS (
  SELECT *, CASE WHEN effective_status='TO_DO' THEN CASE WHEN assignee_id IS NULL THEN 'AWAITING' ELSE 'ASSIGNED' END
    WHEN effective_status='RETURNED' THEN 'IN_PROGRESS' ELSE effective_status END AS board_column FROM visible
 ), filtered AS (SELECT * FROM classified WHERE p_column IS NULL OR board_column=p_column),
 ranked AS (SELECT *,row_number() OVER (ORDER BY
  CASE WHEN p_sort='DUE' THEN due_date END,CASE WHEN p_sort='START' THEN start_date END,
  CASE WHEN p_sort='PRIORITY' THEN CASE priority_code WHEN 'CRITICAL' THEN 4 WHEN 'HIGH' THEN 3
    WHEN 'MEDIUM' THEN 2 ELSE 1 END END DESC,
  CASE WHEN p_sort='TITLE' THEN lower(title) END,CASE WHEN p_sort='UPDATED' THEN updated_at END DESC,task_id) AS row_no
  FROM filtered), page AS (SELECT * FROM ranked ORDER BY row_no LIMIT p_limit OFFSET p_offset)
 SELECT jsonb_build_object('total',(SELECT count(*) FROM filtered),
  'cards',(SELECT coalesce(jsonb_agg(to_jsonb(page)-'row_no' ORDER BY row_no),'[]'::jsonb) FROM page),
  'statusCounts',(SELECT coalesce(jsonb_object_agg(board_column,n),'{}'::jsonb)
    FROM (SELECT board_column,count(*) n FROM filtered GROUP BY board_column) q),
  'teamCounts',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY team_id,board_column),'[]'::jsonb)
    FROM (SELECT team_id,team_name,board_column,count(*) AS count FROM filtered GROUP BY team_id,team_name,board_column) q))
 INTO v_result;
 RETURN v_result::text;
END $$;

ALTER FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text,uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime,epms_attachment_scanner,
 epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_board_sorted(uuid,uuid,uuid,text,text,boolean,integer,integer,text,uuid) TO epms_rbac_runtime;

CREATE OR REPLACE FUNCTION public.epms_task_board_sorted(p_actor uuid,p_project uuid,p_team uuid,p_column text,p_search text,
 p_include_cancelled boolean,p_limit integer,p_offset integer,p_sort text) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT public.epms_task_board_sorted(p_actor,p_project,p_team,p_column,p_search,p_include_cancelled,p_limit,p_offset,p_sort,NULL::uuid)
$$;
ALTER FUNCTION public.epms_label_catalog(uuid,uuid,text,uuid,bigint,text,text,text,text,text) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_label_catalog(uuid,uuid,text,uuid,bigint,text,text,text,text,text) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_label_catalog(uuid,uuid,text,uuid,bigint,text,text,text,text,text) TO epms_rbac_runtime;
ALTER FUNCTION public.epms_task_label_command(uuid,uuid,uuid,text,uuid,bigint) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_task_label_command(uuid,uuid,uuid,text,uuid,bigint) FROM PUBLIC,epms_app,epms_rbac_runtime,
 epms_bootstrap_runtime,epms_attachment_scanner,epms_bootstrap_owner,epms_auth_function_owner;
GRANT EXECUTE ON FUNCTION public.epms_task_label_command(uuid,uuid,uuid,text,uuid,bigint) TO epms_rbac_runtime;
