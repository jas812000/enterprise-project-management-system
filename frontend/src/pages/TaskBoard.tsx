import { useState } from 'react';
import { Button } from '../components/ui';
import type { Card } from '../api/tasks';
import { projectStatusLabel as label } from '../api/projects';

const columns = ['AWAITING','ASSIGNED','IN_PROGRESS','IN_REVIEW','COMPLETED'];
const accents = ['#64748b','#2563eb','#d97706','#8b5cf6','#16a34a'];
export function laneStyle(status: string) {
  const accent = accents[columns.indexOf(status)];
  return {border:'1px solid ' + accent, backgroundColor:accent + '1a'};
}
const dateFormat = new Intl.DateTimeFormat('en-US', {month:'short', day:'numeric', year:'numeric', timeZone:'UTC'});
export function taskDate(value: string) {
  return dateFormat.format(new Date(value + 'T00:00:00Z'));
}
export function taskStatus(card:Card) {
  if (card.lifecycle_status_code === 'TO_DO') return card.assignee_id ? 'Assigned' : 'Awaiting Assignment';
  return card.lifecycle_status_code === 'RETURNED' ? 'Returned for Correction' : label(card.lifecycle_status_code);
}
export function moveFor(card: Card, actor: string, status: string, eligible = false) {
  if (card.recovery_required) return;
  if (card.blocked && ['TO_DO','RETURNED'].includes(card.lifecycle_status_code)) return;
  if (eligible && actor && !card.assignee_id && card.lifecycle_status_code === 'TO_DO'
    && ['PLANNED','IN_PROGRESS'].includes(status)) {
    return { operation:'SELECT', target:'ASSIGNED', title:'Assign to Me' };
  }
  if (!actor || actor !== card.assignee_id || !['IN_PROGRESS','RETURNED'].includes(status)) return;
  switch (card.lifecycle_status_code) {
    case 'TO_DO': return { operation: 'START', target: 'IN_PROGRESS', title: 'Start Task' };
    case 'RETURNED': return { operation: 'RESTART', target: 'IN_PROGRESS', title: 'Restart Task' };
    case 'IN_PROGRESS': return { operation: 'SUBMIT', target: 'IN_REVIEW', title: 'Submit for Review' };
  }
}

type Props = { eligible?: string[]; cards: Card[]; actor: string; status: string; busy: boolean; grouped: boolean; list: boolean;
  choose: (card: Card) => void; move: (card: Card, operation: string) => void };
export function TaskBoard({ eligible = [], cards, actor, status, busy, grouped, list, choose, move }: Props) {
  const [drag, setDrag] = useState('');
  const source = cards.find(c => c.task_id === drag);
  const teams = grouped && !list && cards.length > 0 ? [...new Map(cards.map(c => [c.team_id, c.team_name] as const))] : [['','']];
  function tile(card: Card) {
    const action = moveFor(card, actor, status, eligible.includes(card.team_id));
    return <article key={card.task_id} style={{ display:'grid', gap:'0.4rem', marginBottom:'0.8rem' }}>
      <Button intent="secondary" disabled={busy} draggable={Boolean(action) && !list && !busy}
        style={{ display:'grid', height:'auto', whiteSpace:'normal', textAlign:'left', overflowWrap:'anywhere', gap:'0.3rem' }}
        onClick={() => choose(card)} onDragEnd={() => setDrag('')}
        onDragStart={event => {
          if (!action || busy || list) { event.preventDefault(); return; }
          event.dataTransfer.setData('text/plain', card.task_id);
          event.dataTransfer.effectAllowed = 'move';
          setDrag(card.task_id);
        }}>
        <strong>{card.title}</strong>
        <span>{card.team_name}</span>
        <span>{label(card.priority_code)} Priority</span>
        {card.lifecycle_status_code === 'CANCELLED' ? <strong style={{backgroundColor:'#b91c1c',color:'#fff',padding:'0.3rem 0.55rem',justifySelf:'start',borderRadius:'0.25rem'}}>Cancelled</strong>
          : <span>{taskStatus(card)}</span>}
        {card.recovery_required && !['COMPLETED','CANCELLED'].includes(card.lifecycle_status_code) && <strong style={{backgroundColor:"#92400e",color:"#fff",padding:"0.3rem 0.55rem",justifySelf:"start",borderRadius:"0.25rem"}}>Assignment recovery required</strong>}
        {card.blocked && !['COMPLETED','CANCELLED'].includes(card.lifecycle_status_code) && <strong>Blocked by prerequisites</strong>}
        {card.lifecycle_status_code === 'COMPLETED' ? <span><strong>Completed By</strong><br/>{card.completed_by || 'Unavailable'}</span>
          : card.lifecycle_status_code !== 'CANCELLED' && card.assignee_id && <span>{card.assignee_id === actor ? 'Assigned to Me' : 'Assigned to a team member'}</span>}
        <span>Start {taskDate(card.start_date)}</span>
        <span>Due {taskDate(card.due_date)}</span>
        {card.overdue && <strong>Overdue</strong>}
        {card.labels.map(tag => <span key={tag.label_id}>{tag.name}</span>)}
      </Button>
      {action && <Button style={{backgroundColor:action.operation === 'SELECT' ? '#0f766e' : '#2563eb',color:'#fff'}} disabled={busy} aria-label={action.title + ', ' + card.title}
        onClick={() => move(card, action.operation)}>{action.title}</Button>}
    </article>;
  }
  if (list) return <div>{cards.map(tile)}</div>;
  return <div style={{ overflowX:'auto' }} role="region" aria-label="Task Board" tabIndex={0}>
    {teams.map(([id,name]) => <section key={id} style={{ minWidth:'54rem' }}>
      {name && <h3>{name}</h3>}
      <div style={{ display:'grid', gridTemplateColumns:'repeat(5,minmax(0,1fr))', gap:'0.75rem' }}>
        {columns.map((column, index) => {
          const accent = accents[index];
          const items = cards.filter(c => (!id || c.team_id === id) && (c.recovery_required && !['COMPLETED','CANCELLED'].includes(c.lifecycle_status_code) ? 'AWAITING' : c.board_column || (c.assignee_id ? 'ASSIGNED' : 'AWAITING')) === column);
          const action = source && moveFor(source, actor, status, eligible.includes(source.team_id));
          const allowed = !busy && source && (!id || source.team_id === id) && action?.target === column;
          return <section key={column} aria-label={label(column)} style={{ minHeight:'12rem', minWidth:0, padding:'0.4rem',
            alignSelf:'stretch', ...laneStyle(column), borderTopWidth:'0.25rem',
            borderRadius:'0.45rem',
            outline: allowed ? '2px dashed currentColor' : undefined, outlineOffset:'-3px' }}
            onDragOver={e => { if (allowed) e.preventDefault(); }}
            onDrop={e => {
              e.preventDefault();
              setDrag('');
              if (allowed && source && action && e.dataTransfer.getData('text/plain') === source.task_id) move(source, action.operation);
            }}>
            <h4 style={{margin:'0.3rem 0 0.85rem', paddingBottom:'0.6rem', borderBottom:'1px solid ' + accent}}>{label(column)} ({items.length})</h4>
            {items.map(tile)}
          </section>;
        })}
      </div>
    </section>)}
  </div>;
}
