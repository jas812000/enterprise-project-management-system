-- B5.7: temporal integrity of Project management and Team participation periods.
-- Preserve V79/V81 immutable closure; never rewrite previously recorded periods.
SELECT pg_advisory_xact_lock(1832,12);
LOCK TABLE public.project_management_assignments, public.project_team_participations IN SHARE ROW EXCLUSIVE MODE;

ALTER TABLE public.project_management_assignments ADD CONSTRAINT ck_project_management_temporal_integrity
 CHECK (isfinite(appointed_at) AND (ended_at IS NULL OR
  (isfinite(ended_at) AND ended_by_user_id IS NOT NULL AND length(btrim(end_reason)) BETWEEN 1 AND 500)));
ALTER TABLE public.project_team_participations ADD CONSTRAINT ck_project_participation_temporal_integrity
 CHECK (isfinite(assigned_at) AND (ended_at IS NULL OR
  (isfinite(ended_at) AND ended_by_user_id IS NOT NULL AND length(btrim(end_comment)) BETWEEN 1 AND 500)));

-- Half-open [start,end) periods: equal handover boundaries are valid.
-- A dormant alternate may coexist with an incumbent or another priority slot.
-- The same person, same alternate slot, or two effective incumbents cannot overlap in one scope.
DO $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.project_management_assignments a
  JOIN public.project_management_assignments b ON a.assignment_id<b.assignment_id
   AND a.organization_id=b.organization_id
   AND ((a.project_id IS NOT NULL AND a.project_id=b.project_id)
     OR (a.section_id IS NOT NULL AND a.section_id=b.section_id))
   AND (a.user_id=b.user_id
     OR (a.assignment_type IN ('PERMANENT','ACTING') AND b.assignment_type IN ('PERMANENT','ACTING'))
     OR (a.assignment_type='ALTERNATE' AND b.assignment_type='ALTERNATE' AND a.alternate_priority=b.alternate_priority))
  WHERE tstzrange(a.appointed_at,a.ended_at,'[)') && tstzrange(b.appointed_at,b.ended_at,'[)')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Existing Project management periods overlap; review history before migration';
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_team_participations a
  JOIN public.project_team_participations b ON a.participation_id<b.participation_id
   AND a.organization_id=b.organization_id AND a.project_id=b.project_id AND a.team_id=b.team_id
  WHERE tstzrange(a.assigned_at,a.ended_at,'[)') && tstzrange(b.assigned_at,b.ended_at,'[)')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Existing Project Team periods overlap; review history before migration';
 END IF;
END $$;

CREATE INDEX ix_project_management_project_period ON public.project_management_assignments(project_id,appointed_at)
 WHERE project_id IS NOT NULL;
CREATE INDEX ix_project_management_section_period ON public.project_management_assignments(section_id,appointed_at)
 WHERE section_id IS NOT NULL;

-- Serialize relationship mutations using the existing security lock before any row locks.
CREATE OR REPLACE FUNCTION public.epms_project_relationships_closed() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 IF current_user='epms_rbac_function_owner' AND TG_OP IN ('INSERT','UPDATE')
  AND TG_TABLE_NAME IN ('project_management_assignments','project_team_participations') THEN
  PERFORM pg_advisory_xact_lock(1832,12);
  RETURN NULL;
 END IF;
 RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Project relationship mutation requires protected operation';
END $$;

-- Volatile trigger reads the committed periods after acquiring the shared lock.
-- Reject snapshot-isolated insert transactions: a stale snapshot must not bypass history checks.
-- Read Committed is the existing application default. Closure only shortens an existing period.
CREATE FUNCTION public.epms_project_management_temporal_insert() RETURNS trigger
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project management insert requires Read Committed isolation';
 END IF;
 IF NOT isfinite(NEW.appointed_at) OR NEW.ended_at IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='New management period must have a finite start and be open';
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_management_assignments m
  WHERE m.organization_id=NEW.organization_id
   AND ((NEW.project_id IS NOT NULL AND m.project_id=NEW.project_id)
     OR (NEW.section_id IS NOT NULL AND m.section_id=NEW.section_id))
   AND (m.user_id=NEW.user_id
     OR (m.assignment_type IN ('PERMANENT','ACTING') AND NEW.assignment_type IN ('PERMANENT','ACTING'))
     OR (m.assignment_type='ALTERNATE' AND NEW.assignment_type='ALTERNATE' AND m.alternate_priority=NEW.alternate_priority))
   AND tstzrange(m.appointed_at,m.ended_at,'[)') && tstzrange(NEW.appointed_at,NULL,'[)')) THEN
  -- Check violation preserves V80 security-succession fallback to vacancy.
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Overlapping Project management period';
 END IF;
 RETURN NEW;
END $$;
CREATE FUNCTION public.epms_project_participation_temporal_insert() RETURNS trigger
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(1832,12);
 IF current_setting('transaction_isolation') NOT IN ('read committed','read uncommitted') THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Project participation insert requires Read Committed isolation';
 END IF;
 IF NOT isfinite(NEW.assigned_at) OR NEW.ended_at IS NOT NULL THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='New participation period must have a finite start and be open';
 END IF;
 IF EXISTS (SELECT 1 FROM public.project_team_participations p
  WHERE p.organization_id=NEW.organization_id AND p.project_id=NEW.project_id AND p.team_id=NEW.team_id
   AND tstzrange(p.assigned_at,p.ended_at,'[)') && tstzrange(NEW.assigned_at,NULL,'[)')) THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Overlapping Project Team participation period';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.epms_project_management_temporal_insert(), public.epms_project_participation_temporal_insert()
 FROM PUBLIC,epms_app,epms_rbac_runtime,epms_bootstrap_runtime;
CREATE TRIGGER trg_project_management_temporal_insert BEFORE INSERT ON public.project_management_assignments
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_management_temporal_insert();
CREATE TRIGGER trg_project_participation_temporal_insert BEFORE INSERT ON public.project_team_participations
 FOR EACH ROW EXECUTE FUNCTION public.epms_project_participation_temporal_insert();
