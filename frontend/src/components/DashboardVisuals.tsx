import '../styles/dashboard.css';

export type ChartSegment = { label: string; count: number; color: string; onSelect?: () => void };
export const statusColors: Record<string,string> = {
  TO_DO:'#64748b', IN_PROGRESS:'#2563eb', IN_REVIEW:'#8b5cf6', RETURNED:'#dc2626',
  ON_HOLD:'#d97706', COMPLETED:'#16a34a', CANCELLED:'#9f527b', PLANNED:'#64748b', DELIVERED:'#0d9488',
};
export const chartColors = ['#2563eb', '#16a34a', '#d97706', '#8b5cf6', '#dc2626', '#64748b', '#9f527b'];
export function DashboardDonut({title, segments, showEmptyRing = false, centerValue, centerLabel = 'Total', percentLegend = false}: {title: string; segments: ChartSegment[]; showEmptyRing?: boolean; centerValue?:string; centerLabel?:string; percentLegend?:boolean}) {
  const total = segments.reduce((sum, segment) => sum + segment.count, 0);
  const positive = segments.filter(segment => segment.count > 0);
  const stops = positive.map((segment,index) => {
    const countBefore = positive.slice(0,index).reduce((sum,item)=>sum+item.count,0);
    return segment.color + ' ' + countBefore / total * 100 + '% ' + (countBefore + segment.count) / total * 100 + '%';
  });
  return <figure className="dashboard-chart" aria-label={title}>
    <h3>{title}</h3>
    {total > 0 ? <div className="dashboard-donut" aria-hidden="true" style={{backgroundImage:'conic-gradient('+stops.join(',')+')'}}>
      <div className="dashboard-donut-center"><strong>{centerValue??total}</strong><small>{centerLabel}</small></div>
    </div> : <>
      {showEmptyRing && <div className="dashboard-donut" data-empty="true" aria-hidden="true">
        <div className="dashboard-donut-center"><strong>{centerValue??0}</strong><small>{centerLabel}</small></div>
      </div>}
      {!showEmptyRing && <p>No data available.</p>}
    </>}
    <figcaption className="dashboard-chart-legend">{segments.map(segment => {
      const value = <><i aria-hidden="true" style={{backgroundColor:segment.color}}/><span>{segment.label}</span>
        <strong>{percentLegend ? (total>0?segment.count+'%':'—') : segment.count}{!percentLegend&&total > 0 ? ' ('+Math.round(segment.count / total * 100)+'%)' : ''}</strong></>;
      return segment.onSelect ? <button key={segment.label} type="button" onClick={segment.onSelect}>{value}</button> : <div key={segment.label}>{value}</div>;
    })}</figcaption>
  </figure>;
}
