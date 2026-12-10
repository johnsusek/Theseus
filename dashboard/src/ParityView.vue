<script setup lang="ts">
import { computed } from "vue";
import { coverageLabels } from "./coverage";
import { publishedItems, sourceLabels } from "./data";
import { matchesFilters } from "./filters";
import strings from "./strings.json";
import SortHeading from "./SortHeading.vue";
import { useTable } from "./useTable";

let props = defineProps<{ feature: string }>();
type InventoryRow = (typeof publishedItems)[number];

let slug = props.feature.toLowerCase().replace(/[^a-z0-9]+/g, "-");
let inventory = publishedItems
  .filter((entry) => entry.feature === props.feature)
  .sort(
    (left, right) =>
      left.category.localeCompare(right.category) ||
      left.name.localeCompare(right.name),
  );
let matches = computed(() => inventory.filter(matchesFilters));
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (entry) => entry.name,
  category: (entry) => entry.category,
  status: (entry) => coverageLabels[entry.status],
  source: inventorySource,
});

function categoryHelp(label: string) {
  let [first, ...rest] = label.split(/[^A-Za-z0-9]+/);
  let key =
    first.toLowerCase() +
    rest.map((word) => word[0].toUpperCase() + word.slice(1)).join("");
  return (strings.categoryHelp as Record<string, string>)[key];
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
    <div class="section-head">
      <h2 :id="`${slug}-heading`">{{ feature }}</h2>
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
              <td :title="categoryHelp(entry.category)">
                {{ entry.category }}
              </td>
              <td>
                <span class="status" :data-tone="entry.status">{{
                  coverageLabels[entry.status]
                }}</span>
              </td>
              <td>{{ inventorySource(entry) }}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
  </section>
</template>
