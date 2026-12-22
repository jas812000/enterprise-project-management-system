import {act,fireEvent,render,screen} from '@testing-library/react';
import {expect,it,vi} from 'vitest';
import {IdleSettings,remaining,SessionClock} from '../components/SessionClock';
import {request} from '../api/client';
vi.mock('../api/client',()=>({request:vi.fn()}));

it('uses server timestamps, bounded by the absolute deadline',()=>{
  const p={minutes:2,started:0,last:60000,now:90000,administrator:false};
  expect(remaining(p)).toBe(90000);
  expect(remaining({...p,now:180000})).toBe(0);
  expect(remaining({...p,last:604799999,now:604800000})).toBe(0);
});

it('warns before the idle deadline and expires without treating a passive check as activity',async()=>{
  vi.useFakeTimers();
  const expired=vi.fn();
  window.addEventListener('epms:session-expired',expired);
  try {
    const start=Date.now();
    vi.mocked(request).mockImplementation(async()=>({
      minutes:2,started:start,last:start,now:Date.now(),administrator:false
    }));
    await act(async()=>{render(<SessionClock owner="member"/>);});
    await act(async()=>{await vi.advanceTimersByTimeAsync(60000);});
    expect(screen.getByRole('alert')).toHaveTextContent('60 seconds');
    expect(expired).not.toHaveBeenCalled();
    await act(async()=>{await vi.advanceTimersByTimeAsync(30000);});
    expect(screen.getByRole('alert')).toHaveAttribute('data-urgency','warning');
    await act(async()=>{await vi.advanceTimersByTimeAsync(20000);});
    expect(screen.getByRole('alert')).toHaveAttribute('data-urgency','critical');
    await act(async()=>{await vi.advanceTimersByTimeAsync(10000);});
    expect(expired).toHaveBeenCalledOnce();
    expect(vi.mocked(request).mock.calls.every(([,opt])=>opt?.method==='GET')).toBe(true);
  } finally {
    window.removeEventListener('epms:session-expired',expired);
    vi.useRealTimers();
  }
});

it.each([false,true])('uses the server administrator flag (%s) to expose policy controls',async administrator=>{
  vi.mocked(request).mockResolvedValue({minutes:30,administrator});
  await act(async()=>{render(<IdleSettings/>);});
  expect(!!screen.queryByRole('spinbutton')).toBe(administrator);
});

it('rejects out-of-range inactivity settings and dismisses feedback after five seconds',async()=>{
  vi.useFakeTimers();
  try {
    vi.mocked(request).mockClear().mockResolvedValue({minutes:30,administrator:true});
    await act(async()=>{render(<IdleSettings/>);});
    fireEvent.change(screen.getByRole('spinbutton'),{target:{value:'1'}});
    fireEvent.click(screen.getByRole('button',{name:'Save inactivity limit'}));
    expect(screen.getByRole('alert')).toHaveTextContent('between 2 and 30');
    expect(vi.mocked(request)).toHaveBeenCalledTimes(1);
    await act(async()=>{await vi.advanceTimersByTimeAsync(5000);});
    expect(screen.queryByRole('alert')).toBeNull();
  } finally {vi.useRealTimers();}
});
