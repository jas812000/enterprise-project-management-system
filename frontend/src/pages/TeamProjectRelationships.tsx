import { useEffect, useState } from 'react';
import { PROJECT_RELATIONSHIP_PAGE_SIZE, teamProjects } from '../api/teams';
import type { TeamProject } from '../api/teams';
import { ApiError } from '../api/client';
import { Button, Status } from '../components/ui';
import { teamFailure } from './TeamProfileForm';

function ProjectPage({ teamId, offset, changeOffset }: { teamId: string; offset: number; changeOffset: (offset: number) => void }) {
  const [records, setRecords] = useState<TeamProject[] | null>(null);
  const [error, setError] = useState('');
  const [unavailable, setUnavailable] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    void teamProjects(teamId, offset, controller.signal).then(result => {
      if (!controller.signal.aborted) setRecords(result);
    }).catch(cause => {
      if (!controller.signal.aborted) {
        if (cause instanceof ApiError && (cause.status === 403 || cause.status === 404)) setUnavailable(true);
        else setError(teamFailure(cause));
      }
    });
    return () => controller.abort();
  }, [teamId, offset]);
  if (unavailable) return <Status>Project reporting is not available within your current authorization.</Status>;
  if (error) return <Status error>{error}</Status>;
  if (!records) return <Status>Loading authorized Projects…</Status>;
  return <>{records.length ? <ul className="team-directory">{records.slice(0, PROJECT_RELATIONSHIP_PAGE_SIZE).map(project =>
    <li key={project.projectId}><strong>{project.name}</strong><span>{project.status.toLowerCase().split('_').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ')}</span></li>)}</ul>
    : <Status>No authorized current Project participations on this page.</Status>}
    <div className="team-pagination" role="group" aria-label="Project participation pagination">
      <Button intent="secondary" disabled={offset === 0} onClick={() => changeOffset(Math.max(0, offset - PROJECT_RELATIONSHIP_PAGE_SIZE))}>Previous Projects</Button>
      <span>Page {Math.floor(offset / PROJECT_RELATIONSHIP_PAGE_SIZE) + 1}</span>
      <Button intent="secondary" disabled={records.length <= PROJECT_RELATIONSHIP_PAGE_SIZE} onClick={() => changeOffset(offset + PROJECT_RELATIONSHIP_PAGE_SIZE)}>Next Projects</Button>
    </div></>;
}
export function TeamProjectRelationships({ teamId }: { teamId: string }) {
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  return <section className="panel team-panel"><h2>Authorized Project Participations</h2>
    <p>A Team may serve several Projects. This list shows only finalized Projects within your independent reporting authority; it is not an archival eligibility check. Draft or otherwise undisclosed Project participations may also exist.</p>
    <p>Project allocations are managed through the protected Project workflow. Ending one participation does not end any other participation or delete the Team.</p>
    <Button intent="secondary" onClick={() => { setOffset(0); setRevision(value => value + 1); }}>Reload Projects</Button>
    <ProjectPage key={`${teamId}-${offset}-${revision}`} teamId={teamId} offset={offset} changeOffset={setOffset} />
  </section>;
}
