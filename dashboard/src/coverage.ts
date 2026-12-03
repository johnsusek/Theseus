import { dashboard, type SupportStatus } from "./data";

export let coverageLabels = {
  ...dashboard.supportLabels,
  unclassified: "Unclassified",
};

type CoverageStatus = SupportStatus | "unclassified";

let coverageOrder: CoverageStatus[] = [
  "full",
  "partial",
  "undecided",
  "planned",
  "unclassified",
  "not-planned",
];

export function summarizeCoverage(statuses: CoverageStatus[]) {
  let counts = coverageOrder
    .map((status) => ({
      status,
      label: coverageLabels[status],
      count: statuses.filter((entry) => entry === status).length,
    }))
    .filter(({ count }) => count > 0);
  let notPlanned =
    counts.find(({ status }) => status === "not-planned")?.count ?? 0;
  let full = counts.find(({ status }) => status === "full")?.count ?? 0;

  return {
    count: `${full}/${statuses.length - notPlanned}`,
    detail: notPlanned
      ? `${notPlanned} ${coverageLabels["not-planned"].toLowerCase()}`
      : "",
    summary: counts
      .map(({ label, count }) => `${count} ${label.toLowerCase()}`)
      .join(", "),
    segments: counts.filter(({ status }) => status !== "not-planned"),
  };
}
