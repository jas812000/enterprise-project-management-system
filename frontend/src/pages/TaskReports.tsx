import { useEffect, useRef, useState } from 'react';
import { taskApi, TASK_REPORT_PAGE_SIZE as PAGE_SIZE } from '../api/tasks';
import { downloadFile } from '../api/projectSupport';
import { Button, Status } from '../components/ui';
import { Result, supportError, useResource } from './ProjectSupportShared';

const MAX_OFFSET = 10000;

export function TaskReports({ project }: { project: string }) {
  const [open, setOpen] = useState(false);
  return <section className="panel team-panel" aria-label="Task reports">
    <Button intent="secondary" aria-expanded={open} onClick={() => setOpen(!open)}>
      {open ? 'Close Task Reports' : 'Open Task Reports'}
    </Button>
    {open && <TaskReportWorkspace key={project} project={project} />}
  </section>;
}

function TaskReportWorkspace({ project }: { project: string }) {
  const [revision, refresh] = useState(0);
  return <>
    <h3>Task Reports</h3>
    <p>Reports include authorized tasks (including cancelled tasks), sorted by due date. Task board filters do not apply.</p>
    <TaskReportPage key={revision} project={project} refresh={() => refresh(n => n + 1)} />
  </>;
}

function TaskReportPage({ project, refresh }: { project: string; refresh: () => void }) {
  const state = useResource(signal => taskApi.reportMetrics(project, signal));
  const [offset, setOffset] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const active = useRef<AbortController | null>(null);
  useEffect(() => () => active.current?.abort(), []);

  async function save(format: 'csv' | 'xlsx' | 'pdf') {
    if (busy || active.current || error) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true);
    try {
      const blob = await taskApi.reportExport(project, format, offset, controller.signal);
      if (!controller.signal.aborted) downloadFile(blob, 'task-report.' + format);
    } catch (cause) {
      if (!controller.signal.aborted) setError(supportError(cause));
    } finally {
      active.current = null;
      if (!controller.signal.aborted) setBusy(false);
    }
  }

  return <>
    <div className="team-section-nav">
      <Button intent="secondary" disabled={busy} onClick={refresh}>Refresh Task Report</Button>
    </div>
    <Result state={state}>{data => <>
      <p>{data.total ? `Tasks ${offset + 1}–${Math.min(offset + PAGE_SIZE, data.total)} of ${data.total}` : 'No matching tasks.'}</p>
      <div className="team-pagination">
        <Button intent="secondary" disabled={busy || !!error || offset === 0}
          onClick={() => setOffset(n => Math.max(0, n - PAGE_SIZE))}>Previous Page</Button>
        <span>Page {offset / PAGE_SIZE + 1}</span>
        <Button intent="secondary" disabled={busy || !!error || offset + PAGE_SIZE >= data.total || offset >= MAX_OFFSET}
          onClick={() => setOffset(n => n + PAGE_SIZE)}>Next Page</Button>
      </div>
      {offset === MAX_OFFSET && offset + PAGE_SIZE < data.total &&
        <Status warning>The report page limit has been reached.</Status>}
      <div className="team-section-nav">
        {(['csv', 'xlsx', 'pdf'] as const).map(format =>
          <Button key={format} intent="secondary" disabled={busy || !!error}
            onClick={() => void save(format)}>Export {format.toUpperCase()}</Button>)}
      </div>
      {error && <Status error>{error}</Status>}
    </>}</Result>
  </>;
}
