const paths: Record<string, string> = {
  search: "M17 10A7 7 0 1 1 3 10a7 7 0 1 1 14 0M15 15l6 6",
  verifications: "M12 2l8 4v6q0 6-8 10-8-4-8-10V6zM8 12l3 3 5-6",
  disputes: "M12 3l10 18H2zM12 9v5m0 3v.1",
  withdrawals: "M3 9l9-6 9 6zM3 21h18M6 12v6m6-6v6m6-6v6",
  concierge: "M4 15v-4a8 8 0 1 1 16 0v7q0 3-7 3M4 12h4v5H4zM16 12h4v5h-4z",
  providers: "M10 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0M2 21a5 6 0 0 1 10 0M18 8v8m-4-4h8",
  overview: "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
  calendar: "M3 5h18v16H3zM3 10h18M7 3v4m10-4v4M7 14h2m3 0h2m3 0h.2M7 17h2m3 0h2",
  ops: "M3 6h6m4 0h8M3 12h11m4 0h3M3 18h4m4 0h10M9 4h4v4H9zM14 10h4v4h-4zM7 16h4v4H7z",
  stats: "M3 3v18h18M7 17v-5m6 5V5m6 12V9",
  ads: "M3 9h5l12-5v16L8 15H3zM8 9v6m-3 0 2 6h4l-2-5",
  groups: "M3 9l2-6h14l2 6a3 3 0 0 1-6 0 3 3 0 0 1-6 0 3 3 0 0 1-6 0M5 12v9h14v-9M10 21v-6h4v6",
  users: "M12 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0M2 21v-2a6 5 0 0 1 12 0v2M16 5a4 4 0 0 1 0 7m1 3q5 0 5 6",
  reservations: "M5 4h14v17H5zM9 3h6v4H9zM8 14l3 3 5-6",
  media: "M3 4h18v16H3zM3 17l5-5 4 4 4-5 5 5M15 8h.1",
  map: "M3 6l6-3 6 3 6-3v15l-6 3-6-3-6 3zM9 3v15m6-12v15",
  talents: "M12 2l3 7 7 .6-5.5 5 1.6 7L12 18l-6.1 3.6 1.6-7-5.5-5L9 9z",
  reports: "M5 3h10l4 4v14H5zM14 3v5h5M9 12h6m-6 4h6",
  finances: "M4 5h15v4H4a2 2 0 0 1 0-4M2 7v12h19V9h-2m2 4h-6v3h6",
};

export default function SectionIcon({ name }: { name: string }) {
  return <svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" fill="none"
    stroke="currentColor" strokeWidth="1.75" strokeLinecap="round" strokeLinejoin="round">
    <path d={paths[name] ?? paths.overview} />
  </svg>;
}
