import { fireEvent, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { expect, it, vi } from 'vitest';
import { TaskBoard, moveFor } from './TaskBoard';
import type { Card } from '../api/tasks';

const card: Card = { task_id:'a', title:'Prepare release', priority_code:'HIGH', start_date:'2027-01-01',
  due_date:'2027-01-03', lifecycle_status_code:'TO_DO', team_id:'dev', team_name:'Development', version:4,
  assignee_id:'worker', overdue:true, board_column:'ASSIGNED', labels:[] };
const props = { cards:[card], actor:'worker', status:'IN_PROGRESS', busy:false, grouped:false, list:false, choose:vi.fn(), move:vi.fn() };
it('preserves tasks when grouping teams and switching to list', () => {
  const view = render(<TaskBoard {...props} />);
  expect(screen.getAllByRole('heading')).toHaveLength(5);
  view.rerender(<TaskBoard {...props} grouped cards={[card,{ ...card, task_id:'b', team_id:'qa', team_name:'Beta' }]} />);
  expect(screen.getAllByRole('heading',{level:4})).toHaveLength(10);
  expect(screen.getAllByText('Overdue')).toHaveLength(2);
  view.rerender(<TaskBoard {...props} list />);
  expect(screen.getByText(card.title)).toBeVisible();
});
it('rejects incorrect actors, held work and inactive projects', () => {
  expect(moveFor(card,'other','IN_PROGRESS')).toBeUndefined();
  expect(moveFor(card,'worker','PLANNED')).toBeUndefined();
  expect(moveFor({...card,lifecycle_status_code:'ON_HOLD'},'worker','IN_PROGRESS')).toBeUndefined();
});
it('supports keyboard actions and independent card navigation', async () => {
  const user = userEvent.setup();
  const move = vi.fn();
  render(<TaskBoard {...props} move={move} />);
  screen.getByRole('button',{name:/Start Task/}).focus();
  await user.keyboard('{Enter}');
  expect(move).toHaveBeenCalledWith(card,'START');
  await user.click(screen.getByText(card.title));
  expect(props.choose).toHaveBeenCalledWith(card);
});
it('accepts only a matching destination and never changes the card locally', () => {
  const move = vi.fn();
  render(<TaskBoard {...props} move={move} />);
  const dataTransfer = { setData:vi.fn(), getData:() => 'a' };
  for (const name of ['Completed','In Progress']) {
    fireEvent.dragStart(screen.getByText(card.title),{dataTransfer});
    fireEvent.drop(screen.getByRole('region',{name}),{dataTransfer});
  }
  expect(move).toHaveBeenCalledTimes(1);
  expect(move).toHaveBeenCalledWith(card,'START');
  expect(screen.getByText('Assigned (1)')).toBeVisible();
});

it('retains five headings for an empty grouped search', () => {
  render(<TaskBoard {...props} grouped cards={[]} />);
  expect(screen.getAllByRole('heading',{level:4})).toHaveLength(5);
});
it('allows only eligible claims within the original swimlane', () => {
  const move = vi.fn();
  const task = {...card, assignee_id:null, board_column:'AWAITING'};
  expect(moveFor(task,'worker','IN_PROGRESS')).toBeUndefined();
  render(<TaskBoard {...props} grouped eligible={['dev']} move={move}
    cards={[task,{...task,task_id:'b',title:'Separate work',team_id:'beta',team_name:'Beta'}]} />);
  expect(screen.getAllByRole('button',{name:/Assign to Me/})).toHaveLength(1);
  const dataTransfer = {setData:vi.fn(), getData:() => 'a'};
  for (const destination of [screen.getAllByRole('region',{name:'Assigned'})[1],
    screen.getAllByRole('region',{name:'In Progress'})[0], screen.getAllByRole('region',{name:'Assigned'})[0]]) {
    fireEvent.dragStart(screen.getByText(task.title),{dataTransfer});
    fireEvent.drop(destination!,{dataTransfer});
  }
  expect(move).toHaveBeenCalledTimes(1);
  expect(move).toHaveBeenCalledWith(task,'SELECT');
});

it('uses title case for card priority and personal assignment', () => {
  render(<TaskBoard {...props} />);
  expect(screen.getByText('High Priority')).toBeVisible();
  expect(screen.getByText('Assigned to Me')).toBeVisible();
  expect(screen.getByText('Assigned')).toBeVisible();
});

it('extends distinct status colors and borders through empty team columns', () => {
  render(<TaskBoard {...props} grouped cards={[card, {...card, task_id:'b', team_id:'b', team_name:'Bravo'}]} />);
  const lanes = screen.getAllByRole('heading', {level:4}).map(heading => heading.parentElement!);
  expect(lanes).toHaveLength(10);
  const colors = lanes.map(lane => lane.style.backgroundColor);
  expect(new Set(colors).size).toBe(5);
  expect(colors.slice(0,5)).toEqual(colors.slice(5));
  for (const lane of lanes) {
    expect(lane.style.borderStyle).toBe('solid');
    expect(lane.style.alignSelf).toBe('stretch');
    expect(lane.style.backgroundColor).toBeTruthy();
  }
});

it('keeps blocked and cancelled cards stationary and attributes completed work', () => {
  expect(moveFor({...card,blocked:true},'worker','IN_PROGRESS')).toBeUndefined();
  expect(moveFor({...card,lifecycle_status_code:'CANCELLED'},'worker','IN_PROGRESS')).toBeUndefined();
  render(<TaskBoard {...props} list cards={[{...card,lifecycle_status_code:'COMPLETED',completed_by:'Jamie Member'}]}/>);
  expect(screen.getByText('Completed By').tagName).toBe('STRONG');
  expect(screen.getByText('Jamie Member')).toBeVisible();
  expect(screen.queryByText('Assigned to Me')).toBeNull();
});

it('shows an active task with a lost assignment under Awaiting without changing its status', () => {
  render(<TaskBoard {...props} cards={[{...card,lifecycle_status_code:'IN_REVIEW',board_column:'IN_REVIEW',
    assignee_id:null,recovery_required:true}]} />);
  expect(screen.getByText('Awaiting (1)')).toBeVisible();
  expect(screen.getByText('In Review (0)')).toBeVisible();
  expect(screen.getByText('Assignment recovery required')).toBeVisible();
  expect(screen.getByText('In Review')).toBeVisible();
  expect(screen.queryByRole('button',{name:/Start Task/})).toBeNull();
});
