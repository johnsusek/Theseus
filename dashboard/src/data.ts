import compiledData from "../.generated/data.json";

export type SupportStatus =
  "full" | "partial" | "planned" | "undecided" | "not-planned";

export interface InventoryItem {
  id: string;
  name: string;
  category: string;
  group: string | null;
  sources: string[];
  status: "handled" | "ignored" | "pinned" | "unclassified";
  importance: string | null;
  partial: boolean;
  planned: boolean;
  notPlanned: boolean;
}

export interface Scan {
  id: string;
  desktop: string;
  cli: string;
  scanned: string;
  previous: string | null;
  changes: { change: string; id: string; before: string[]; after: string[] }[];
  wording: Record<string, boolean>;
  counts: Record<string, number>;
}

interface Dashboard {
  repository: string;
  officialDocs: string;
  main: { commit: string; date: string };
  review: { commit: string; date: string };
  supportLabels: Record<SupportStatus, string>;
  inventory: InventoryItem[];
  chartColors: Record<InventoryItem["status"], string>;
  coverage: {
    category: string;
    scope: string;
    counts: Partial<Record<InventoryItem["status"], number>>;
  }[];
  scans: Scan[];
  releases: {
    tag: string;
    date: string;
    url: string;
    highlights: string[];
  }[];
}

export let dashboard = compiledData as Dashboard;
let statusMap = {
  handled: "full",
  ignored: "undecided",
  unclassified: "unclassified",
} as const;
export let publishedItems = dashboard.inventory.flatMap((entry) => {
  if (entry.status === "pinned") return [];

  let status: SupportStatus | "unclassified" = statusMap[entry.status];

  if (entry.partial) status = "partial";

  if (entry.planned) status = "planned";

  if (
    entry.status === "ignored" &&
    (entry.category === "Integrations" || entry.notPlanned)
  )
    status = "not-planned";

  return [{ ...entry, status }];
});
export let sourceLabels: Record<string, string> = {
  desktop: "Desktop",
  cli: "CLI",
};

export function formatDate(value: string) {
  return new Intl.DateTimeFormat("en-US", {
    dateStyle: "medium",
    timeZone: "UTC",
  }).format(new Date(value));
}
