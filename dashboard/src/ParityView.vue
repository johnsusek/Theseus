<script setup lang="ts">
import { computed } from "vue";
import { coverageLabels, summarizeCoverage } from "./coverage";
import { publishedItems, sourceLabels } from "./data";
import GroupHeading from "./GroupHeading.vue";
import strings from "./strings.json";
import SortHeading from "./SortHeading.vue";
import { matchesFilters, useSearchGroups } from "./useSearchGroups";
import { useTable } from "./useTable";

let props = defineProps<{ feature: string }>();
let { isExpanded, toggleGroup, setGroups } = useSearchGroups();
type InventoryRow = (typeof publishedItems)[number];

let inventory = publishedItems.filter(
  (entry) => entry.feature === props.feature,
);
let slug = props.feature.toLowerCase().replace(/[^a-z0-9]+/g, "-");
let matches = computed(() => inventory.filter(matchesFilters));
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (entry) => entry.name,
  status: (entry) => coverageLabels[entry.status],
  source: inventorySource,
});
let groups = computed(() => {
  let grouped = new Map<string, InventoryRow[]>();

  for (let entry of rows.value) {
    let entries = grouped.get(entry.category);

    if (entries) entries.push(entry);
    else grouped.set(entry.category, [entry]);
  }

  return [...grouped]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([label, entries]) => ({
      label,
      entries,
      coverage: summarizeCoverage(
        inventory
          .filter((entry) => entry.category === label)
          .map((entry) => entry.status),
      ),
      expanded: isExpanded(`${slug}/${label}`),
    }));
});
let allExpanded = computed(() => groups.value.every((group) => group.expanded));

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
  <section v-if="rows.length" class="view" :aria-labelledby="`${slug}-heading`">
    <div class="section-head feature-head">
      <h2 :id="`${slug}-heading`">{{ feature }}</h2>
      <button
        class="expand-all"
        type="button"
        :aria-label="allExpanded ? 'Collapse all' : 'Expand all'"
        :title="allExpanded ? 'Collapse all' : 'Expand all'"
        @click="
          setGroups(
            groups.map(({ label }) => `${slug}/${label}`),
            !allExpanded,
          )
        "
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
      <div class="table-scroll">
        <table class="inventory-table">
          <thead>
            <tr>
              <SortHeading
                :direction="directionFor('name')"
                @sort="sortBy('name')"
                >Item</SortHeading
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
              :expanded="expanded"
              v-bind="coverage"
              :help="groupHelp(label)"
              @toggle="toggleGroup(`${slug}/${label}`)"
            >
              {{ label }}
            </GroupHeading>
            <template v-if="expanded">
              <tr v-for="entry in entries" :key="entry.id">
                <th scope="row">
                  <code>{{ entry.name }}</code>
                </th>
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
    </div>
  </section>
</template>
