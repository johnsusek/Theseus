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
