<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { coverageLabels, summarizeCoverage } from "./coverage";
import { publishedItems, sourceLabels } from "./data";
import GroupHeading from "./GroupHeading.vue";
import strings from "./strings.json";
import SortHeading from "./SortHeading.vue";
import StatusTabs from "./StatusTabs.vue";
import {
  hideUnplanned,
  matchesFilters,
  useSearchGroups,
} from "./useSearchGroups";
import { useTable } from "./useTable";

let props = defineProps<{
  selected: "xml" | "transcript" | "tools" | "integrations";
  heading: string;
}>();
let category = ref("");
let status = ref("");
let { isExpanded, toggleGroup, setGroups } = useSearchGroups();
type InventoryRow = (typeof publishedItems)[number];
let pageByCategory: Record<string, typeof props.selected> = {
  "XML tags": "xml",
  "Built-in tools": "tools",
  "MCP tools": "tools",
  Integrations: "integrations",
};
let categoryPages = new Map(
  publishedItems.map((entry) => [
    entry.category,
    pageByCategory[entry.category] ?? "transcript",
  ]),
);
let categories = computed(() =>
  [...categoryPages]
    .filter(([, page]) => page === props.selected)
    .map(([item]) => item)
    .sort(),
);

let inventory = computed(() =>
  publishedItems.filter(
    (entry) =>
      categories.value.includes(entry.category) &&
      (!category.value || entry.category === category.value),
  ),
);
let hasMatches = computed(() =>
  publishedItems.some(
    (entry) =>
      categories.value.includes(entry.category) && matchesFilters(entry),
  ),
);
let searchResults = computed(() => inventory.value.filter(matchesFilters));
let tabs = computed(() =>
  Object.entries(coverageLabels)
    .map(([key, label]) => ({
      status: key,
      label,
      count: searchResults.value.filter((entry) => entry.status === key).length,
    }))
    .filter((tab) => tab.status !== "unclassified" || tab.count > 0)
    .filter((tab) => tab.status !== "not-planned" || !hideUnplanned.value),
);
watch(tabs, (visible) => {
  if (status.value && !visible.some((tab) => tab.status === status.value))
    status.value = "";
});
let groupCoverage = computed(() => {
  let coverage = new Map<string, InventoryRow["status"][]>();

  for (let entry of inventory.value) {
    if (!entry.group) continue;

    let statuses = coverage.get(entry.group);
    if (statuses) statuses.push(entry.status);
    else coverage.set(entry.group, [entry.status]);
  }

  return new Map(
    [...coverage].map(([label, statuses]) => [
      label,
      summarizeCoverage(statuses),
    ]),
  );
});
let matches = computed(() =>
  status.value
    ? searchResults.value.filter((entry) => entry.status === status.value)
    : searchResults.value,
);
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (entry) => entry.name,
  category: (entry) => entry.category,
  status: (entry) => coverageLabels[entry.status],
  source: inventorySource,
});
let groups = computed(() => {
  let grouped = new Map<string, InventoryRow[]>();

  for (let entry of rows.value) {
    let label = entry.group ?? "";
    let entries = grouped.get(label);

    if (entries) entries.push(entry);
    else grouped.set(label, [entry]);
  }

  return [...grouped]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([label, entries]) => ({
      label,
      entries,
      coverage: groupCoverage.value.get(label),
      expanded: isExpanded(label),
    }));
});

let groupLabels = computed(() =>
  groups.value.filter((group) => group.coverage).map((group) => group.label),
);
let allExpanded = computed(() => groupLabels.value.every(isExpanded));

function groupHelp(label: string) {
  let [first, ...rest] = label.split(/[^A-Za-z0-9]+/);
  let key =
    first.toLowerCase() +
    rest.map((word) => word[0].toUpperCase() + word.slice(1)).join("");
  return (strings.groupHelp as Record<string, string>)[key];
}

function inventorySource(entry: InventoryRow) {
  return (
    entry.sources.map((source) => sourceLabels[source]).join(", ") ||
    "Wording missing"
  );
}
</script>

<template>
  <section
    v-if="hasMatches"
    class="view"
    :aria-labelledby="`${selected}-heading`"
  >
    <div class="section-head">
      <h2 :id="`${selected}-heading`">{{ heading }}</h2>
    </div>

    <div
      v-if="selected === 'transcript' && categories.length > 1"
      class="filters"
    >
      <label
        >Category<select v-model="category">
          <option value="">All categories</option>
          <option v-for="item in categories" :key="item">{{ item }}</option>
        </select></label
      >
    </div>
    <div class="tabs-row">
      <StatusTabs v-model="status" label="Theseus status" :tabs="tabs" />
      <button
        v-if="groupLabels.length"
        class="expand-all"
        type="button"
        :aria-label="allExpanded ? 'Collapse all' : 'Expand all'"
        :title="allExpanded ? 'Collapse all' : 'Expand all'"
        @click="setGroups(groupLabels, !allExpanded)"
      >
        <svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true">
          <path
            v-if="allExpanded"
            d="M4.5 2.5 8 6l3.5-3.5M4.5 13.5 8 10l3.5 3.5"
          />
          <path v-else d="M4.5 6 8 2.5 11.5 6M4.5 10 8 13.5l3.5-3.5" />
        </svg>
      </button>
    </div>
    <div class="panel">
      <div v-if="rows.length" class="table-scroll">
        <table class="inventory-table">
          <thead>
            <tr>
              <SortHeading
                :direction="directionFor('name')"
                @sort="sortBy('name')"
                >Item</SortHeading
              >
              <SortHeading
                :direction="directionFor('category')"
                @sort="sortBy('category')"
                >Category</SortHeading
              >
              <SortHeading
                :direction="directionFor('status')"
                @sort="sortBy('status')"
                >Theseus</SortHeading
              >
              <SortHeading
                :direction="directionFor('source')"
                @sort="sortBy('source')"
                >Source</SortHeading
              >
            </tr>
          </thead>
          <tbody
            v-for="{ label, entries, coverage, expanded } in groups"
            :key="label"
          >
            <GroupHeading
              v-if="coverage"
              :expanded="expanded"
              v-bind="coverage"
              :help="groupHelp(label)"
              @toggle="toggleGroup(label)"
            >
              {{ label }}
            </GroupHeading>
            <template v-if="!label || expanded">
              <tr v-for="entry in entries" :key="entry.id">
                <th scope="row">
                  <code>{{ entry.name }}</code>
                </th>
                <td>{{ entry.category }}</td>
                <td>
                  <span class="status" :data-tone="entry.status">{{
                    coverageLabels[entry.status]
                  }}</span>
                </td>
                <td>{{ inventorySource(entry) }}</td>
              </tr>
            </template>
          </tbody>
        </table>
      </div>
      <p v-else class="empty">No inventory items match these filters.</p>
    </div>
  </section>
</template>
