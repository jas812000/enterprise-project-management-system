import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Link } from 'react-router';
import { messageApi, MESSAGES_CHANGED } from '../api/messages';
import type { Message, MessageAction, MessageFolder, Recipient } from '../api/messages';
import { ApiError } from '../api/client';
import { useSession } from '../auth/session';
import { Button, Field, PageHeading, Status } from '../components/ui';
import { useFeedback } from '../components/useFeedback';
import { Pagination, Result, useResource } from './ProjectSupportShared';

export type MessageAccess =
  | { owner: string; kind: 'allowed'; count: number }
  | { owner: string; kind: 'denied' | 'unavailable' };

export function useMessageAccess(owner?: string): MessageAccess | undefined {
  const [result, setResult] = useState<MessageAccess>();
  const [previousOwner, setPreviousOwner] = useState(owner);
  if (previousOwner !== owner) {
    setPreviousOwner(owner);
    setResult(undefined);
  }
  useEffect(() => {
    if (!owner) return;
    const identity = owner;
    const controller = new AbortController();
    let sequence = 0;
    function refresh() {
      const current = ++sequence;
      void messageApi.unread(controller.signal).then(value => {
        if (!controller.signal.aborted && sequence === current) {
          setResult(Number.isSafeInteger(value?.unreadCount) && value.unreadCount >= 0
            ? { owner: identity, kind: 'allowed', count: value.unreadCount } : { owner: identity, kind: 'unavailable' });
        }
      }).catch((cause: unknown) => {
        if (!controller.signal.aborted && sequence === current) {
          setResult({ owner: identity, kind: cause instanceof ApiError && cause.status === 403 ? 'denied' : 'unavailable' });
        }
      });
    }
    refresh();
    window.addEventListener(MESSAGES_CHANGED, refresh);
    window.addEventListener('focus', refresh);
    const timer = window.setInterval(refresh, 30000);
    return () => {
      controller.abort();
      window.clearInterval(timer);
      window.removeEventListener(MESSAGES_CHANGED, refresh);
      window.removeEventListener('focus', refresh);
    };
  }, [owner]);
  return result?.owner === owner ? result : undefined;
}

export function MessageIndicator({ count }: { count?: number }) {
  return <Link className="employee-notification-bell" to="/messages"
    aria-label={count === undefined ? 'Messages' : `Messages, ${count} unread ${count === 1 ? 'message' : 'messages'}`}>
    <svg aria-hidden="true" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor"
      strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
      <path d="M3 5h18v14H3zM3 6l9 7 9-7" />
    </svg>
    {count !== undefined && count > 0 && <span className="employee-notification-count">{count}</span>}
  </Link>;
}

function messageError(cause: unknown) {
  if (cause instanceof ApiError && [401, 403, 404].includes(cause.status)) {
    return 'This message or recipient is unavailable within your current authorization.';
  }
  return 'Unable to confirm the requested operation. Refresh before trying again.';
}
export function messageDate(value: string, owner: string) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return 'Date unavailable';
  return date.toLocaleString('en-US', {
    month: 'long', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit',
    hourCycle: localStorage.getItem('epms-clock-' + owner) === '24' ? 'h23' : 'h12',
  });
}

const folders: { id: MessageFolder; name: string }[] = [
  { id: 'INBOX', name: 'Inbox' }, { id: 'SENT', name: 'Sent' }, { id: 'ARCHIVED', name: 'Archived' },
];

export function Messages() {
  const { session } = useSession();
  return session.kind === 'authenticated'
    ? <MessageWorkspace key={session.user.userId} owner={session.user.userId}
      external={session.user.externalStakeholder === true} /> : null;
}

type ReplyDraft = { eventId: string; recipients: Recipient[]; body: string; largeTeamAll: boolean };

export function MessageWorkspace({ owner, external = false }: { owner: string; external?: boolean }) {
  const [folder, setFolder] = useState<MessageFolder>('INBOX');
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [selected, setSelected] = useState('');
  const [compose, setCompose] = useState(false);
  const [reply, setReply] = useState<ReplyDraft>();
  const [problem, setProblem] = useState('');
  const [feedback, report] = useFeedback();
  const [busy, setBusy] = useState(false);
  const active = useRef<AbortController | null>(null);
  useEffect(() => {
    function refreshOnFocus() {
      if (!active.current) setRevision(value => value + 1);
    }
    window.addEventListener('focus', refreshOnFocus);
    return () => {
      window.removeEventListener('focus', refreshOnFocus);
      active.current?.abort();
    };
  }, []);
  function resetView() {
    setSelected(''); setReply(undefined); setProblem('');
  }
  function refresh() {
    setProblem(''); setRevision(value => value + 1);
  }
  function openFolder(value: MessageFolder) {
    if (busy) return;
    setFolder(value); setOffset(0); setCompose(false); resetView(); refresh();
  }
  async function perform(action: (signal: AbortSignal) => Promise<unknown>, success: () => void) {
    if (active.current) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true); setProblem(''); report('');
    try {
      await action(controller.signal);
      if (!controller.signal.aborted) success();
    } catch (cause) {
      if (!controller.signal.aborted) {
        setProblem(messageError(cause));
        if (cause instanceof ApiError && [401, 403, 404].includes(cause.status)) {
          setSelected(''); setReply(undefined);
          setRevision(value => value + 1);
        }
      }
    } finally {
      if (active.current === controller) active.current = null;
      if (!controller.signal.aborted) setBusy(false);
    }
  }
  function changeState(message: Message, action: MessageAction) {
    void perform(signal => messageApi.state(message.eventId, action, signal), () => {
      if (action === 'ARCHIVE' || action === 'RESTORE') {
        setSelected(''); setReply(undefined); setOffset(0);
        report(action === 'ARCHIVE' ? 'Message archived.' : 'Message restored.');
      }
      refresh();
    });
  }
  function open(message: Message) {
    setSelected(message.eventId); setReply(undefined); setProblem('');
    if (!message.read && message.authorId !== owner) changeState(message, 'READ');
  }
  function send(recipients: string[], body: string) {
    void perform(signal => messageApi.send(recipients, body, signal), () => {
      setCompose(false); setFolder('SENT'); setOffset(0); resetView(); refresh(); report('Message sent.');
    });
  }
  function startReply(message: Message, all: boolean) {
    const recipients = all ? message.replyRecipients : message.replyRecipients.filter(person => person.id === message.authorId);
    if (!recipients.length) return;
    setReply({ eventId: message.eventId, recipients, body: '',
      largeTeamAll: all && message.scope === 'TEAM' && recipients.length > MAX_RECIPIENTS });
  }
  function sendReply(event: FormEvent) {
    event.preventDefault();
    if (!reply || !reply.body.trim() || !reply.recipients.length ||
        (!reply.largeTeamAll && reply.recipients.length > MAX_RECIPIENTS)) return;
    const ids = reply.largeTeamAll ? undefined : reply.recipients.map(person => person.id);
    void perform(signal => messageApi.reply(reply.eventId, reply.body.trim(), ids, signal), () => {
      setReply(undefined); refresh(); report('Reply sent.');
    });
  }
  return <><PageHeading>Messages</PageHeading>
    <section className="panel team-panel">
      <div className="team-section-nav">
        {folders.map(item => <Button key={item.id} intent={folder === item.id ? 'primary' : 'secondary'}
          aria-pressed={folder === item.id} disabled={busy} onClick={() => openFolder(item.id)}>{item.name}</Button>)}
        <Button disabled={busy} onClick={() => { setCompose(value => !value); resetView(); }}>{compose ? 'Close Composer' : 'Compose Message'}</Button>
        <Button intent="secondary" disabled={busy} onClick={() => { resetView(); refresh(); }}>Refresh Messages</Button>
      </div>
      {feedback && <Status success>{feedback}</Status>}
      {problem && <Status error>{problem}</Status>}
      {compose && <Composer external={external} busy={busy} send={send} />}
      <MessageList key={folder + ':' + offset + ':' + revision} folder={folder} offset={offset}
        owner={owner} selected={selected} busy={busy} open={open} changeState={changeState}
        close={() => { setSelected(''); setReply(undefined); }}
        onPage={value => { setOffset(value); resetView(); }} reply={reply}
        startReply={startReply} updateReply={setReply} sendReply={sendReply}
        cancelReply={() => { setReply(undefined); }} />
    </section></>;
}

const MAX_RECIPIENTS = 50;

function canAddRecipient(selected: Recipient[], person: Recipient, external: boolean) {
  if (selected.length >= MAX_RECIPIENTS || selected.some(item => item.id === person.id)) return false;
  return selected.length === 0 || (!external && !person.external && !selected.some(item => item.external));
}

function Composer({ external, busy, send }: { external: boolean; busy: boolean; send: (ids: string[], body: string) => void }) {
  const [recipients, setRecipients] = useState<Recipient[]>([]);
  const [body, setBody] = useState('');
  function submit(event: FormEvent) {
    event.preventDefault();
    if (recipients.length && body.trim() && !busy) send(recipients.map(person => person.id), body.trim());
  }
  return <section className="panel personnel-section"><h2>Compose Message</h2>
    {external ? <p>You can message authorized project contacts only.</p> :
      <p>Select up to {MAX_RECIPIENTS} internal recipients. External stakeholders must be messaged individually.</p>}
    <RecipientPicker recipients={recipients} external={external} busy={busy} onChange={setRecipients} />
    {recipients.length > 0 && (external || recipients.some(person => person.external)) &&
      <p>Only one recipient may be selected when messaging a stakeholder.</p>}
    <form onSubmit={submit}>
      <div className="field"><label htmlFor="message-body">Message</label>
        <textarea id="message-body" required maxLength={4000} value={body}
          onChange={event => setBody(event.target.value)} disabled={busy} rows={5} /></div>
      <div className="team-section-nav"><Button type="submit" pending={busy}
        disabled={!recipients.length || !body.trim()}>Send Message</Button></div>
    </form>
  </section>;
}

function RecipientPicker({ recipients, external, busy, replyToId, fixed = false, onChange }: {
  recipients: Recipient[]; external: boolean; busy: boolean; replyToId?: string; fixed?: boolean;
  onChange: (recipients: Recipient[]) => void;
}) {
  const [draft, setDraft] = useState('');
  const [query, setQuery] = useState('');
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const prefix = replyToId ? 'reply' : 'message';
  function search(event: FormEvent) {
    event.preventDefault();
    setQuery(draft.trim()); setOffset(0); setRevision(value => value + 1);
  }
  function choose(person: Recipient) {
    if (!busy && canAddRecipient(recipients, person, external)) onChange([...recipients, person]);
  }
  return <>
    <div className="message-recipients">
      <strong>To:</strong>
      {!recipients.length ? <span>No recipients selected</span> :
        <ul className="message-recipient-list" aria-label="Selected recipients">
          {recipients.map(person => <li key={person.id}>
            <span>{person.name}</span>
            {!fixed && <Button intent="secondary" className="message-recipient-remove" aria-label={'Remove ' + person.name}
              disabled={busy} onClick={() => onChange(recipients.filter(item => item.id !== person.id))}>
              <span aria-hidden="true">×</span>
            </Button>}
          </li>)}
        </ul>}
    </div>
    {!fixed && <>
      <form className="team-toolbar" onSubmit={search}>
        <Field id={prefix + '-recipient-search'} label="Search Recipients" maxLength={200} value={draft}
          onChange={event => setDraft(event.target.value)} disabled={busy} />
        <Button type="submit" intent="secondary" disabled={busy}>Search</Button>
      </form>
      <RecipientResults key={query + ':' + offset + ':' + revision} query={query} offset={offset}
        busy={busy} selected={recipients} external={external} choose={choose} onPage={setOffset} replyToId={replyToId} />
      {recipients.length >= MAX_RECIPIENTS && <p>Recipient limit reached.</p>}
    </>}
  </>;
}

function RecipientResults({ query, offset, busy, selected, external, choose, onPage, replyToId }: {
  query: string; offset: number; busy: boolean; selected: Recipient[]; external: boolean;
  choose: (recipient: Recipient) => void; onPage: (offset: number) => void; replyToId?: string;
}) {
  const state = useResource(signal => messageApi.recipients(query, offset, signal, replyToId));
  const inputId = replyToId ? 'reply-recipient' : 'message-recipient';
  return <Result state={state}>{items => <>
    {!items.length ? <Status>No authorized recipients found.</Status> :
      <div className="field"><label htmlFor={inputId}>Recipient</label>
        <select id={inputId} value="" disabled={busy}
          onChange={event => {
            const person = items.find(item => item.id === event.target.value);
            if (person && canAddRecipient(selected, person, external)) choose(person);
          }}>
          <option value="">Select a recipient to add</option>
          {items.map(person => <option key={person.id} value={person.id}
            disabled={!canAddRecipient(selected, person, external)}>{person.name}</option>)}
        </select>
      </div>}
    {!busy && <Pagination offset={offset} size={items.length} onPage={onPage} />}
  </>}</Result>;
}

type ListProps = {
  folder: MessageFolder; offset: number; owner: string; selected: string; busy: boolean;
  open: (message: Message) => void; close: () => void; changeState: (message: Message, action: MessageAction) => void;
  onPage: (offset: number) => void; reply?: ReplyDraft; startReply: (message: Message, all: boolean) => void;
  updateReply: (value: ReplyDraft) => void; sendReply: (event: FormEvent) => void; cancelReply: () => void;
};
function MessageList(props: ListProps) {
  const { folder, offset, owner, selected, busy, open, close, changeState, onPage, reply,
    startReply, updateReply, sendReply, cancelReply } = props;
  const state = useResource(signal => messageApi.page(folder, offset, signal));
  const label = folders.find(item => item.id === folder)?.name;
  return <><h2>{label}</h2><Result state={state}>{items => <>
    {!items.length && <Status>No messages.</Status>}
    <ul className="team-directory">{items.map(message => {
      const sent = message.authorId === owner;
      const displayName = sent ? message.recipients.map(person => person.name).join(', ') || 'Recipients' : message.authorName;
      const expanded = selected === message.eventId;
      return <li key={message.eventId}><div className="message-entry">
        <strong>{sent ? 'To: ' : 'From: '}{displayName}</strong>
        {!sent && !message.read && <p><strong>Unread</strong></p>}
        <p><time dateTime={message.occurredAt}>{messageDate(message.occurredAt, owner)}</time></p>
        <div className="team-section-nav"><Button intent="secondary" aria-expanded={expanded} disabled={busy}
          onClick={() => expanded ? close() : open(message)}>{expanded ? 'Close Message' : 'Open Message'}</Button>
          {!sent && <Button intent="secondary" disabled={busy} onClick={() => changeState(message, message.read ? 'UNREAD' : 'READ')}>
            {message.read ? 'Mark Unread' : 'Mark Read'}</Button>}
          <Button intent="secondary" disabled={busy} onClick={() => changeState(message, folder === 'ARCHIVED' ? 'RESTORE' : 'ARCHIVE')}>
            {folder === 'ARCHIVED' ? 'Restore' : 'Archive'}</Button>
        </div>
        {expanded && <><section className="message-content" aria-label="Message body">
          <p className="project-description">{message.body}</p>
        </section>
          {!sent && folder !== 'ARCHIVED' && message.scope !== 'BROADCAST' && reply?.eventId !== message.eventId &&
            <div className="team-section-nav">
              {message.replyRecipients?.some(person => person.id === message.authorId) &&
                <Button intent="secondary" disabled={busy} onClick={() => startReply(message, false)}>Reply</Button>}
              {message.replyRecipients?.length > 0 &&
                (message.replyRecipients.length > 1 || !message.replyRecipients.some(person => person.id === message.authorId)) &&
                <Button intent="secondary" disabled={busy} onClick={() => startReply(message, true)}>Reply All</Button>}
            </div>}
          {reply?.eventId === message.eventId && <section className="message-reply-form" aria-label="Reply message">
            <p>{message.contactReply ? 'Replies to stakeholders remain with the original authorized contact.' :
              'Only selected recipients receive your reply. New recipients cannot access earlier messages.'}</p>
            <RecipientPicker key={message.eventId} recipients={reply.recipients} external={message.contactReply}
              busy={busy} replyToId={message.eventId} fixed={message.contactReply}
              onChange={recipients => updateReply({ ...reply, recipients, largeTeamAll: false })} />
            {reply.largeTeamAll && <p>Reply All includes current authorized original team recipients. To edit the audience, reduce it to 50 or fewer.</p>}
            <form onSubmit={sendReply}>
              <div className="field"><label htmlFor="message-reply">Reply Text</label>
                <textarea id="message-reply" value={reply.body} maxLength={4000} required rows={4}
                  onChange={event => updateReply({ ...reply, body: event.target.value })} disabled={busy} /></div>
              <div className="team-section-nav"><Button type="submit" pending={busy}
                disabled={!reply.body.trim() || !reply.recipients.length ||
                  (!reply.largeTeamAll && reply.recipients.length > MAX_RECIPIENTS)}>Send Reply</Button>
                <Button intent="secondary" disabled={busy} onClick={cancelReply}>Cancel Reply</Button></div>
            </form>
          </section>}
        </>}
      </div></li>;
    })}</ul>
    {!busy && <Pagination offset={offset} size={items.length} onPage={onPage} />}
  </>}</Result></>;
}
