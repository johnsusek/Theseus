import compiledData from "../.generated/data.json";

type SupportStatus =
  "full" | "partial" | "planned" | "undecided" | "not-planned";

export interface Feature {
  id: string;
  group: string;
  section: string;
  name: string;
  support: "full" | "partial" | "none";
  supportStatus: SupportStatus;
  desktop: string | null;
  scope: string | null;
  notes?: string[];
  highlight?: string;
}

export interface InventoryItem {
  id: string;
  name: string;
  category: string;
  capability: string | null;
  sources: string[];
  status: "handled" | "ignored" | "pinned" | "unclassified";
  importance: string | null;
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

interface CoverageRow {
  category: string;
  scope: string;
  counts: Partial<Record<InventoryItem["status"], number>>;
}

interface Dashboard {
  repository: string;
  officialDocs: string;
  main: { commit: string; date: string };
  review: { commit: string; date: string };
  features: Feature[];
  supportLabels: Record<SupportStatus, string>;
  inventory: InventoryItem[];
  chartColors: Record<InventoryItem["status"], string>;
  coverage: CoverageRow[];
  capabilityCoverage: Record<"xml" | "tools", CoverageRow[]>;
  scans: Scan[];
  releases: {
    tag: string;
    date: string;
    url: string;
    highlights: string[];
  }[];
}

export let dashboard = compiledData as Dashboard;
export let statusLabels = {
  handled: "Handled",
  ignored: "Ignored",
  pinned: "Pinned",
  unclassified: "Unclassified",
};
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
