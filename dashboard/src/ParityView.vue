<script setup lang="ts">
import { computed, ref, watch } from "vue";
import {
  dashboard,
  sourceLabels,
  statusLabels,
  type InventoryItem,
} from "./data";
import SortHeading from "./SortHeading.vue";
import StatusTabs from "./StatusTabs.vue";
import { useTable } from "./useTable";

let props = defineProps<{
  selected: "xml" | "transcript" | "tools";
  heading: string;
}>();
let common = ref(true);
let category = ref("");
let status = ref("");
let transcript = dashboard.inventory.filter(
  (entry) => entry.capability === null,
);
let categories = [...new Set(transcript.map((entry) => entry.category))].sort();

watch(
  () => props.selected,
  () => {
    category.value = "";
  },
);

let chartStatuses = Object.keys(
  dashboard.chartColors,
) as InventoryItem["status"][];
let chart = computed(() => {
  let scope = common.value ? "Common" : "All";
  let selected = props.selected;
  let coverage =
    selected === "transcript"
      ? dashboard.coverage.filter((row) => categories.includes(row.category))
      : dashboard.capabilityCoverage[selected];

  return coverage
    .filter((row) => row.scope === scope)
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
  transcript.filter(
    (entry) =>
      (!category.value || entry.category === category.value) &&
      (!common.value || entry.importance === "common"),
  ),
);
let tabs = computed(() =>
  Object.entries(statusLabels).map(([key, label]) => ({
    status: key,
    label,
    count: inventory.value.filter((entry) => entry.status === key).length,
  })),
);
let matches = computed(() =>
  status.value
    ? inventory.value.filter((entry) => entry.status === status.value)
    : inventory.value,
);
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (entry) => entry.name,
  category: (entry) => entry.category,
  status: (entry) => statusLabels[entry.status],
  source: inventorySource,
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
        Handled includes tools with their own label in the transcript. Live MCP
        availability can vary by session.
      </p>
    </div>

    <template v-if="selected === 'transcript'">
      <div class="filters">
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
            <tbody>
              <tr v-for="entry in rows" :key="entry.id">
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
            </tbody>
          </table>
        </div>
        <p v-else class="empty">No inventory items match these filters.</p>
      </div>
    </template>
  </section>
</template>
