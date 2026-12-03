<script setup lang="ts">
import { computed, ref, watch } from "vue";
import {
  dashboard,
  sourceLabels,
  statusLabels,
  type InventoryItem,
} from "./data";
import GroupHeading from "./GroupHeading.vue";
import SortHeading from "./SortHeading.vue";
import StatusTabs from "./StatusTabs.vue";
import { useSearchGroups } from "./useSearchGroups";
import { useTable } from "./useTable";

let props = defineProps<{
  selected: "xml" | "transcript" | "tools";
  heading: string;
}>();
let common = ref(true);
let category = ref("");
let status = ref("");
let { query, searchTerm, expandedGroups, isExpanded, toggleGroup } =
  useSearchGroups();
let pageByPrefix: Record<string, "xml" | "tools"> = {
  tag: "xml",
  tool: "tools",
};
let categoryPages = new Map(
  dashboard.inventory.map((entry) => [
    entry.category,
    pageByPrefix[entry.id.split(":", 1)[0]] ?? "transcript",
  ]),
);
let categories = computed(() =>
  [...categoryPages]
    .filter(([, page]) => page === props.selected)
    .map(([item]) => item)
    .sort(),
);

watch(
  () => props.selected,
  () => {
    category.value = "";
    query.value = "";
    expandedGroups.value.clear();
  },
);

let chartStatuses = Object.keys(
  dashboard.chartColors,
) as InventoryItem["status"][];
let chart = computed(() => {
  let scope = common.value ? "Common" : "All";

  return dashboard.coverage
    .filter(
      (row) => row.scope === scope && categories.value.includes(row.category),
    )
    .map((row) => ({
      ...row,
      total: Object.values(row.counts).reduce((sum, count) => sum + count, 0),
      summary: chartStatuses
        .filter((key) => row.counts[key])
        .map((key) => `${row.counts[key]} ${statusLabels[key].toLowerCase()}`)
        .join(", "),
    }));
});
let inventory = computed(() =>
  dashboard.inventory.filter(
    (entry) =>
      categories.value.includes(entry.category) &&
      (!category.value || entry.category === category.value) &&
      (!common.value || entry.importance === "common"),
  ),
);
let searchResults = computed(() =>
  searchTerm.value
    ? inventory.value.filter((entry) =>
        entry.name.toLowerCase().includes(searchTerm.value),
      )
    : inventory.value,
);
let tabs = computed(() =>
  Object.entries(statusLabels).map(([key, label]) => ({
    status: key,
    label,
    count: searchResults.value.filter((entry) => entry.status === key).length,
  })),
);
let groupCoverage = computed(() => {
  let coverage = new Map<string, { handled: number; total: number }>();

  for (let entry of inventory.value) {
    if (!entry.group) continue;

    let counts = coverage.get(entry.group) ?? { handled: 0, total: 0 };
    counts.total += 1;

    if (entry.status === "handled") counts.handled += 1;

    coverage.set(entry.group, counts);
  }

  return coverage;
});
let matches = computed(() =>
  status.value
    ? searchResults.value.filter((entry) => entry.status === status.value)
    : searchResults.value,
);
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (entry) => entry.name,
  category: (entry) => entry.category,
  status: (entry) => statusLabels[entry.status],
  source: inventorySource,
});
let groups = computed(() => {
  let grouped = new Map<string, InventoryItem[]>();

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

function inventorySource(entry: InventoryItem) {
  return (
    entry.sources.map((source) => sourceLabels[source]).join(", ") ||
    "Wording missing"
  );
}
</script>

<template>
  <section class="view" aria-labelledby="parity-heading">
    <div class="section-head">
      <div>
        <h1 id="parity-heading">{{ heading }}</h1>
        <p class="subtle">
          Theseus classifications for items found in the Desktop and CLI
          bundles.
        </p>
      </div>
      <label class="check shared-filter"
        ><input v-model="common" type="checkbox" /> Common only</label
      >
    </div>

    <div class="panel chart-panel">
      <div class="legend">
        <span v-for="key in chartStatuses" :key="key"
          ><span
            class="dot"
            :style="{ background: dashboard.chartColors[key] }"
          ></span
          >{{ statusLabels[key] }}</span
        >
      </div>
      <div class="coverage-grid">
        <div v-for="row in chart" :key="row.category" class="chart-row">
          <div class="chart-heading">
            <strong>{{ row.category }}</strong>
            <span class="chart-numbers">{{
              row.total
                ? `${row.counts.handled ?? 0} / ${row.total} handled`
                : "0 items"
            }}</span>
          </div>
          <div
            class="chart-bar"
            role="img"
            :aria-label="`${row.category}: ${row.summary || '0 items'}`"
          >
            <template v-for="key in chartStatuses" :key="key">
              <span
                v-if="row.counts[key]"
                :data-status="key"
                :style="{
                  flexGrow: row.counts[key],
                  background: dashboard.chartColors[key],
                }"
                :title="`${row.counts[key]} ${statusLabels[key].toLowerCase()}`"
              ></span>
            </template>
          </div>
        </div>
      </div>
      <p v-if="selected === 'tools'" class="subtle chart-note">
        Live MCP availability can vary by session.
      </p>
    </div>

    <div class="filters">
      <label class="search-field"
        >Search inventory<input v-model="query" type="search"
      /></label>
      <label v-if="categories.length > 1"
        >Category<select v-model="category">
          <option value="">All categories</option>
          <option v-for="item in categories" :key="item">{{ item }}</option>
        </select></label
      >
      <div class="result-count" role="status">{{ matches.length }} items</div>
    </div>
    <StatusTabs v-model="status" label="Theseus status" :tabs="tabs" />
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
              :count="`${coverage.handled}/${coverage.total}`"
              :summary="`${coverage.handled} of ${coverage.total} handled`"
              @toggle="toggleGroup(label)"
            >
              {{ label }}
              <template #bar>
                <span
                  :style="{
                    width: `${(100 * coverage.handled) / coverage.total}%`,
                    background: dashboard.chartColors.handled,
                  }"
                ></span>
              </template>
            </GroupHeading>
            <template v-if="!label || expanded">
              <tr v-for="entry in entries" :key="entry.id">
                <th scope="row">
                  <code>{{ entry.name }}</code>
                </th>
                <td>{{ entry.category }}</td>
                <td>
                  <span class="status" :data-tone="entry.status">{{
                    statusLabels[entry.status]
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
