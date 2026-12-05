-- V119: coordinated B8-B11 notification/communication/reporting security acceptance.
-- Preserve historical audiences, existing policy assignments, and the V118 escalation thresholds.
SELECT pg_advisory_xact_lock(1832,12);
CREATE FUNCTION public.epms_project_collaboration_actor_eligible(p_actor uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.users u JOIN public.account_types a USING(account_type_id)
 WHERE u.user_id=p_actor AND u.is_active AND NOT u.is_archived AND a.code='HUMAN'
 AND EXISTS(SELECT 1 FROM public.security_user_roles ur JOIN public.security_roles sr USING(role_id)
  WHERE ur.user_id=u.user_id AND sr.is_active AND ur.revoked_at IS NULL
  AND ur.valid_from<=clock_timestamp() AND (ur.valid_until IS NULL OR ur.valid_until>clock_timestamp())))
$$;
ALTER FUNCTION public.epms_project_collaboration_actor_eligible(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_collaboration_actor_eligible(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_collaboration_scope(p_actor uuid,p_project uuid) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND EXISTS(SELECT 1 FROM public.projects d WHERE d.project_id=p_project AND NOT d.is_archived
  AND d.setup_status_code='FINALIZED' AND (
   public.epms_project_effective_pm(p_actor,p_project,'PROJECT_READ')
   OR public.epms_project_role_allowed(p_actor,d.organization_id,'ORG_ADMIN','PROJECT_READ')
   OR public.epms_project_stage_pad(p_actor,p_project,'REVIEW')
   OR public.epms_project_stage_pad(p_actor,p_project,'RETURN_ASSESSMENT')
   OR public.epms_project_delivery_pad(p_actor,p_project,false)
   OR public.epms_project_delivery_pad(p_actor,p_project,true)
   OR public.epms_project_delivery_verifier(p_actor,p_project)
   OR EXISTS(SELECT 1 FROM public.project_team_participations p WHERE p.project_id=p_project
      AND public.epms_project_stage_member(p_actor,p_project,p.participation_id,p.team_function_code))
   OR (public.epms_project_recipient_eligible(p_actor,p_project) AND p_actor=(SELECT recipient_user_id
      FROM public.project_acceptance_recipient_history WHERE project_id=p_project ORDER BY project_version DESC LIMIT 1))))
$$;
CREATE OR REPLACE FUNCTION public.epms_project_notification_source_scope(p_actor uuid,p_kind text,p_source uuid,
 p_org uuid,p_project uuid,p_section uuid,p_team uuid,p_code text,p_when timestamptz) RETURNS boolean
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT public.epms_project_collaboration_actor_eligible(p_actor) AND CASE WHEN p_kind='COMMUNICATION' THEN EXISTS(SELECT 1 FROM public.project_communications e
  WHERE e.event_id=p_source AND e.organization_id=p_org AND e.project_id=p_project AND e.author_user_id<>p_actor
  AND public.epms_project_communication_visible(p_actor,e.event_id))
 ELSE public.epms_project_notification_scope(p_actor,p_org,p_project,p_section,p_team,p_code,p_when) END
$$;
-- INFECTED is permanent for a quarantined blob. A later scan cannot hide it.
-- Missing or inconsistent bytes/attestations fail closed rather than being reported as CLEAN.
CREATE FUNCTION public.epms_project_attachment_effective_status(p_attachment uuid) RETURNS text
LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT CASE
  WHEN EXISTS(SELECT 1 FROM public.project_attachment_scan_history bad
    WHERE bad.attachment_id=a.attachment_id AND bad.outcome='INFECTED') THEN 'INFECTED'
  WHEN q.attachment_id IS NULL OR a.content_size<>octet_length(q.content) THEN 'ERROR'
  WHEN latest.outcome='CLEAN' AND (latest.scanned_sha256<>a.content_sha256
    OR encode(sha256(q.content),'hex')<>a.content_sha256) THEN 'ERROR'
  ELSE coalesce(latest.outcome,'QUARANTINED') END
 FROM public.project_attachments a LEFT JOIN public.project_attachment_quarantine q USING(attachment_id)
 LEFT JOIN LATERAL (SELECT s.outcome,s.scanned_sha256 FROM public.project_attachment_scan_history s
  WHERE s.attachment_id=a.attachment_id ORDER BY s.occurred_at DESC,s.scan_id DESC LIMIT 1) latest ON true
 WHERE a.attachment_id=p_attachment
$$;
ALTER FUNCTION public.epms_project_attachment_effective_status(uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_attachment_effective_status(uuid)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE OR REPLACE FUNCTION public.epms_project_attachment_list(p_actor uuid,p_event uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_result jsonb;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_communication_visible(p_actor,p_event) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x."attachmentId"),'[]'::jsonb) INTO v_result FROM
 (SELECT a.attachment_id AS "attachmentId",a.filename,a.media_type AS "mediaType",a.content_size AS "size",
 public.epms_project_attachment_effective_status(a.attachment_id) AS status
 FROM public.project_attachments a WHERE a.event_id=p_event) x;
 RETURN v_result::text;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_attachment_download(p_actor uuid,p_attachment uuid) RETURNS bytea
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v_content bytea;
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 SELECT q.content INTO v_content FROM public.project_attachments a JOIN public.project_attachment_quarantine q USING(attachment_id)
 WHERE a.attachment_id=p_attachment AND public.epms_project_communication_visible(p_actor,a.event_id)
 AND public.epms_project_attachment_effective_status(a.attachment_id)='CLEAN';
 IF v_content IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Attachment unavailable'; END IF;
 INSERT INTO public.project_attachment_access_history(attachment_id,actor_user_id) VALUES(p_attachment,p_actor);
 RETURN v_content;
END $$;
CREATE OR REPLACE FUNCTION public.epms_project_assurance_report(p_actor uuid,p_project uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM public.epms_project_notification_page(1,0);
 PERFORM pg_advisory_xact_lock(1832,12);
 PERFORM public.epms_project_notification_actor(p_actor,false);
 IF NOT public.epms_project_reporting_scope(p_actor,p_project) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project report unavailable'; END IF;
 RETURN jsonb_build_object('projectId',p_project,
 'finalReviews',(SELECT count(*) FROM public.project_final_review_history WHERE project_id=p_project AND operation_code='REQUEST'),
 'finalApprovals',(SELECT count(*) FROM public.project_final_review_history WHERE project_id=p_project AND operation_code='APPROVE'),
 'deficiencies',(SELECT count(*) FROM public.project_returned_history WHERE project_id=p_project AND operation_code='DEFICIENCY'),
 'verifiedDeficiencies',(SELECT count(*) FROM (SELECT DISTINCT ON (deficiency_id) operation_code FROM public.project_returned_history
  WHERE project_id=p_project AND deficiency_id IS NOT NULL ORDER BY deficiency_id,project_version DESC) r WHERE operation_code='VERIFY'),
 'deliveryEvents',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='DELIVER'),
 'aarRecords',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='AAR_RECORD'),
 'aarVerifications',(SELECT count(*) FROM public.project_delivery_history WHERE project_id=p_project AND operation_code='AAR_VERIFY'),
 'interimReviewsCompleted',(SELECT count(*) FROM public.project_interim_review_history WHERE project_id=p_project AND operation_code='COMPLETE'),
 'correctionSubmissions',(SELECT count(*) FROM public.project_returned_history WHERE project_id=p_project AND operation_code='SUBMIT'),
 'returnedRestarts',(SELECT count(*) FROM public.project_returned_history WHERE project_id=p_project AND operation_code='RESTART'),
 'deliveryHistory',(SELECT jsonb_build_object(
  'trainingRecords',count(*) FILTER(WHERE operation_code='TRAIN'),
  'trainingAcknowledgments',count(*) FILTER(WHERE operation_code='TRAIN_ACK'),
  'handoverRecords',count(*) FILTER(WHERE operation_code='HANDOVER'),
  'handoverAcknowledgments',count(*) FILTER(WHERE operation_code='HANDOVER_ACK'),
  'criterionAcceptanceRecords',count(*) FILTER(WHERE operation_code='ACCEPT_CRITERION'),
  'criterionRejectionRecords',count(*) FILTER(WHERE operation_code='REJECT_CRITERION'),
  'externalAcceptanceApprovals',count(*) FILTER(WHERE operation_code='APPROVE_EXTERNAL'))
  FROM public.project_delivery_history WHERE project_id=p_project))::text;
END $$;
-- Support existing bounded communication reads and project attachment quota checks.
CREATE INDEX ix_project_communication_page_v119 ON public.project_communications
 (organization_id,project_id,kind,occurred_at,event_id);
CREATE INDEX ix_project_attachment_quota_v119 ON public.project_attachments(project_id) INCLUDE(content_size);
ALTER FUNCTION public.epms_project_collaboration_scope(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_notification_source_scope(uuid,text,uuid,uuid,uuid,uuid,uuid,text,timestamptz) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_attachment_list(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_attachment_download(uuid,uuid) OWNER TO epms_rbac_function_owner;
ALTER FUNCTION public.epms_project_assurance_report(uuid,uuid) OWNER TO epms_rbac_function_owner;
REVOKE ALL ON FUNCTION public.epms_project_collaboration_scope(uuid,uuid),
 public.epms_project_notification_source_scope(uuid,text,uuid,uuid,uuid,uuid,uuid,text,timestamptz)
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
REVOKE ALL ON FUNCTION public.epms_project_attachment_list(uuid,uuid),public.epms_project_attachment_download(uuid,uuid),
 public.epms_project_assurance_report(uuid,uuid) FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
GRANT EXECUTE ON FUNCTION public.epms_project_attachment_list(uuid,uuid),public.epms_project_attachment_download(uuid,uuid),
 public.epms_project_assurance_report(uuid,uuid) TO epms_rbac_runtime;
