<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { dashboard, sourceLabels, statusLabels } from "./data";

let common = ref(false);
let category = ref("XML tags");
let query = ref("");
let status = ref("");
let page = ref(1);
let pageSize = 40;
let categories = [
  ...new Set(dashboard.inventory.map((entry) => entry.category)),
].sort();
let chart = computed(() =>
  dashboard.coverage.filter((row) => !common.value || row.scope === "Common"),
);
let matches = computed(() => {
  let term = query.value.trim().toLowerCase();

  return dashboard.inventory.filter(
    (entry) =>
      (!category.value || entry.category === category.value) &&
      (!common.value || entry.importance === "common") &&
      (!status.value || entry.status === status.value) &&
      (!term || entry.name.toLowerCase().includes(term)),
  );
});
let pageCount = computed(() => Math.ceil(matches.value.length / pageSize));
let rows = computed(() =>
  matches.value.slice((page.value - 1) * pageSize, page.value * pageSize),
);

watch([common, category, query, status], () => {
  page.value = 1;
});
</script>

<template>
  <section class="view" aria-labelledby="parity-heading">
    <div class="section-head">
      <div>
        <h2 id="parity-heading">Transcript and tool coverage</h2>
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
        <span><span class="dot" data-tone="handled"></span>Handled</span
        ><span><span class="dot" data-tone="ignored"></span>Ignored</span>
      </div>
      <div
        v-for="row in chart"
        :key="`${row.category}/${row.scope}`"
        class="chart-row"
      >
        <strong
          >{{ row.category }} <small>{{ row.scope }}</small></strong
        >
        <div class="chart-bar" aria-hidden="true">
          <span :style="{ flexGrow: row.counts.handled ?? 0 }"></span
          ><span :style="{ flexGrow: row.counts.ignored ?? 0 }"></span>
        </div>
        <span class="chart-numbers"
          ><b>{{ row.counts.handled ?? 0 }}</b> handled
          <span class="subtle">/</span>
          {{ row.counts.ignored ?? 0 }} ignored</span
        >
      </div>
      <p class="subtle chart-note">
        Tools include built-in and MCP tools. The scan records bundle presence.
        Live MCP availability can vary by session.
      </p>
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
      <div class="result-count" role="status">
        {{ matches.length }} items<span v-if="pageCount > 1">
          · Page {{ page }} of {{ pageCount }}</span
        >
      </div>

      <div v-if="rows.length" class="table-scroll">
        <table class="inventory-table">
          <thead>
            <tr>
              <th scope="col">Item</th>
              <th scope="col">Category</th>
              <th scope="col">Theseus</th>
              <th scope="col">Source</th>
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
              <td>
                {{
                  entry.sources
                    .map((source) => sourceLabels[source])
                    .join(", ") || "Wording missing"
                }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p v-else class="empty">No inventory items match these filters.</p>

      <div v-if="pageCount > 1" class="pagination" aria-label="Inventory pages">
        <button type="button" :disabled="page === 1" @click="page--">
          Previous
        </button>
        <button type="button" :disabled="page === pageCount" @click="page++">
          Next
        </button>
      </div>
    </div>
  </section>
</template>
