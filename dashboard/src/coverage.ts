import { dashboard, type SupportStatus } from "./data";

export let coverageLabels = {
  ...dashboard.supportLabels,
  unclassified: "Unclassified",
};

type CoverageStatus = SupportStatus | "unclassified";

export let coverageOrder: CoverageStatus[] = [
  "full",
  "partial",
  "undecided",
  "planned",
  "unclassified",
];

export function summarizeCoverage(statuses: CoverageStatus[]) {
  let counts = coverageOrder
    .map((status) => ({
      status,
      label: coverageLabels[status],
      count: statuses.filter((entry) => entry === status).length,
    }))
    .filter(({ count }) => count > 0);
  let full = counts.find(({ status }) => status === "full")?.count ?? 0;

  return {
    count: `${full}/${statuses.length}`,
    summary: counts
      .map(({ label, count }) => `${count} ${label.toLowerCase()}`)
      .join(", "),
    segments: counts,
  };
}
