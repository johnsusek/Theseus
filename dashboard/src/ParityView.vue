<script setup lang="ts">
import { computed, ref, watch } from "vue";
import {
  dashboard,
  sourceLabels,
  statusLabels,
  type InventoryItem,
} from "./data";
import SortHeading from "./SortHeading.vue";
import { useTable } from "./useTable";

let props = defineProps<{ selected: string }>();
let isTools = computed(() => props.selected === "tools");
let common = ref(false);
let category = ref("");
let query = ref("");
let status = ref("");
let allCategories = [
  ...new Set(dashboard.inventory.map((entry) => entry.category)),
].sort();
let toolCategories = new Set(
  dashboard.inventory
    .filter((entry) => entry.id.startsWith("tool:"))
    .map((entry) => entry.category),
);
let categories = computed(() =>
  allCategories.filter((item) => toolCategories.has(item) === isTools.value),
);

watch(isTools, () => {
  category.value = "";
});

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
let matches = computed(() => {
  let term = query.value.trim().toLowerCase();

  return dashboard.inventory.filter(
    (entry) =>
      categories.value.includes(entry.category) &&
      (!category.value || entry.category === category.value) &&
      (!common.value || entry.importance === "common") &&
      (!status.value || entry.status === status.value) &&
      (!term || entry.name.toLowerCase().includes(term)),
  );
});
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
        <h1 id="parity-heading">Parity</h1>
        <p class="subtle">
          Theseus classifications for items found in the Desktop and CLI
          bundles.
        </p>
      </div>
      <label class="check shared-filter"
        ><input v-model="common" type="checkbox" /> Common only</label
      >
    </div>

    <div class="panel parity-coverage">
      <nav class="status-tabs" aria-label="Parity views">
        <a
          class="status-tab"
          href="#parity/transcript"
          :aria-current="!isTools ? 'page' : undefined"
          >Transcript</a
        >
        <a
          class="status-tab"
          href="#parity/tools"
          :aria-current="isTools ? 'page' : undefined"
          >Tools</a
        >
      </nav>
      <div class="chart-panel">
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
        <p v-if="isTools" class="subtle chart-note">
          Live MCP availability can vary by session.
        </p>
      </div>
    </div>

    <div class="panel">
      <div class="filters">
        <label class="search-field"
          >Search inventory<input
            v-model="query"
            type="search"
            placeholder="e.g. tool_result"
        /></label>
        <label
          >Category<select v-model="category">
            <option value="">All categories</option>
            <option v-for="item in categories" :key="item">{{ item }}</option>
          </select></label
        >
        <label
          >Theseus status<select v-model="status">
            <option value="">All statuses</option>
            <option
              v-for="(label, value) in statusLabels"
              :key="value"
              :value="value"
            >
              {{ label }}
            </option>
          </select></label
        >
      </div>
      <div class="result-count" role="status">{{ matches.length }} items</div>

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
  </section>
</template>
