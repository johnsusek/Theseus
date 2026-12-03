<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import { dashboard, type Feature } from "./data";
import SortHeading from "./SortHeading.vue";
import TablePager from "./TablePager.vue";
import { useTable } from "./useTable";

let props = defineProps<{ selected: string }>();
let query = ref("");
let support = ref("");
let supportLabels = dashboard.supportLabels;
let tabs = [
  { status: "", label: "All", count: dashboard.features.length },
  ...Object.entries(supportLabels).map(([status, label]) => ({
    status,
    label,
    count: dashboard.features.filter(
      (feature) => feature.supportStatus === status,
    ).length,
  })),
];
let matches = computed(() => {
  let term = query.value.trim().toLowerCase();

  return dashboard.features.filter(
    (feature) =>
      (!support.value || feature.supportStatus === support.value) &&
      (!term ||
        [
          feature.name,
          feature.group,
          feature.section,
          feature.desktop,
          feature.highlight,
          ...(feature.notes ?? []),
        ]
          .join(" ")
          .toLowerCase()
          .includes(term)),
  );
});
let { sort, sortBy, directionFor, rows, page, pageSize, pageCount, showRow } =
  useTable(matches, {
    name: (feature) => feature.name,
    support: (feature) => supportLabels[feature.supportStatus],
    desktop: (feature) => feature.desktop ?? "Unverified",
    scope: (feature) =>
      feature.support === "none" ? "" : (feature.scope ?? ""),
  });
let sections = computed(() => {
  if (sort.value) return [{ group: "", title: "", rows: rows.value }];

  let groups = new Map<
    string,
    { group: string; title: string; rows: Feature[] }
  >();

  for (let feature of rows.value) {
    let key = `${feature.group}/${feature.section}`;
    if (!groups.has(key))
      groups.set(key, {
        group: feature.group,
        title: feature.section,
        rows: [],
      });
    groups.get(key)?.rows.push(feature);
  }

  return [...groups.values()];
});

watch(
  () => props.selected,
  async (id) => {
    if (!id) return;

    if (!matches.value.some((feature) => feature.id === id)) {
      query.value = "";
      support.value = "";
    }

    showRow((feature) => feature.id === id);
    await nextTick();
    document
      .getElementById(`feature-${id}`)
      ?.scrollIntoView({ block: "center" });
  },
  { immediate: true },
);
</script>

<template>
  <section class="view" aria-labelledby="comparison-heading">
    <h1 id="comparison-heading" class="visually-hidden">Feature comparison</h1>
    <div class="panel comparison-panel">
      <TablePager
        v-model:page="page"
        v-model:page-size="pageSize"
        :page-count="pageCount"
      >
        <template #controls>
          <label class="search-field comparison-search"
            ><span class="visually-hidden">Search features</span
            ><input v-model="query" type="search" placeholder="Search features"
          /></label>
        </template>
        {{ matches.length }} of {{ dashboard.features.length }} features
      </TablePager>
      <div class="status-tabs" role="group" aria-label="Theseus support">
        <button
          v-for="tab in tabs"
          :key="tab.status"
          class="status-tab"
          type="button"
          :aria-pressed="support === tab.status"
          @click="support = tab.status"
        >
          <span
            v-if="tab.status"
            class="dot"
            :data-tone="tab.status"
            aria-hidden="true"
          ></span
          >{{ tab.label }} <span class="tab-count">{{ tab.count }}</span>
        </button>
      </div>

      <div v-if="rows.length" class="table-scroll">
        <table class="comparison-table">
          <thead>
            <tr>
              <SortHeading
                :direction="directionFor('name')"
                @sort="sortBy('name')"
                >Feature</SortHeading
              >
              <SortHeading
                :direction="directionFor('support')"
                @sort="sortBy('support')"
                >Theseus</SortHeading
              >
              <SortHeading
                :direction="directionFor('desktop')"
                @sort="sortBy('desktop')"
                >Claude Code Desktop</SortHeading
              >
              <SortHeading
                :direction="directionFor('scope')"
                @sort="sortBy('scope')"
                >Scope</SortHeading
              >
            </tr>
          </thead>
          <tbody
            v-for="section in sections"
            :key="`${section.group}/${section.title}`"
          >
            <tr v-if="section.title" class="group-row">
              <th scope="rowgroup" colspan="4">
                <span>{{ section.group }}</span> / {{ section.title }}
              </th>
            </tr>
            <tr
              v-for="feature in section.rows"
              :id="`feature-${feature.id}`"
              :key="feature.id"
              :class="{ selected: selected === feature.id }"
            >
              <th scope="row">
                <a class="feature-name" :href="`#comparison/${feature.id}`">{{
                  feature.name
                }}</a>
                <details
                  v-if="
                    feature.notes?.length ||
                    feature.reviewed ||
                    feature.highlight
                  "
                  :open="selected === feature.id"
                >
                  <summary>Details</summary>
                  <p v-if="feature.highlight" class="feature-note">
                    {{ feature.highlight }}
                  </p>
                  <p
                    v-for="note in feature.notes"
                    :key="note"
                    class="feature-note"
                  >
                    {{ note }}
                  </p>
                  <a
                    v-if="feature.reviewed"
                    class="text-link"
                    :href="`${dashboard.repository}/commit/${feature.reviewed}`"
                    >Checked {{ feature.reviewed.slice(0, 7) }}</a
                  >
                  <a
                    v-for="(url, index) in feature.links"
                    :key="url"
                    class="text-link"
                    :href="url"
                    >{{
                      feature.links?.length === 1
                        ? "Source"
                        : `Source ${index + 1}`
                    }}</a
                  >
                </details>
              </th>
              <td>
                <span class="status" :data-tone="feature.supportStatus"
                  ><span class="dot" :data-tone="feature.supportStatus"></span
                  >{{ supportLabels[feature.supportStatus] }}</span
                >
              </td>
              <td :class="{ subtle: !feature.desktop }">
                {{ feature.desktop ?? "Unverified" }}
              </td>
              <td class="subtle">
                {{ feature.support === "none" ? "" : (feature.scope ?? "–") }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p v-else class="empty">No features match these filters.</p>
    </div>
  </section>
</template>
