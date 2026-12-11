import { useState } from 'react';
import { useSession } from '../auth/session';
import { auth, ApiError } from '../api/client';
import { Button, PageHeading, Status } from '../components/ui';
export function Home() {
  const { clear } = useSession();
  const [status, setStatus] = useState('Not checked');
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  async function check() {
    setBusy(true); setFailed(false); setStatus('Checking connection…');
    try { const csrf = await auth.csrf(); if (!csrf?.token || !csrf.headerName) throw new Error('Unexpected response');
      try { await auth.currentUser(); setStatus('Backend reachable; authenticated session active.'); }
      catch (error) { if (error instanceof ApiError && error.status === 401) clear(); else throw error; }
    } catch { setFailed(true); setStatus('Unable to verify backend connectivity.'); }
    finally { setBusy(false); }
  }
  return <><PageHeading>Welcome to EPMS</PageHeading><p>Enterprise project management workspace.</p><section className="panel" aria-labelledby="connection"><h2 id="connection">Backend connectivity</h2><Status error={failed}>{status}</Status><Button disabled={busy} onClick={() => void check()}>Check connection</Button></section><section className="panel"><h2>Application workspace</h2><p>Business modules are not yet available in this interface.</p></section></>;
}
