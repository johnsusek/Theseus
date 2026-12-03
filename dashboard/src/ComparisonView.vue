<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import { dashboard, type Feature } from "./data";
import GroupHeading from "./GroupHeading.vue";
import SortHeading from "./SortHeading.vue";
import StatusTabs from "./StatusTabs.vue";
import { useSearchGroups } from "./useSearchGroups";
import { useTable } from "./useTable";

let props = defineProps<{ selected: string }>();
let support = ref("");
let { query, searchTerm, isExpanded, toggleGroup, openGroup } =
  useSearchGroups();
let supportLabels = dashboard.supportLabels;
let statuses = Object.entries(supportLabels);
let coverageStatusOrder: Feature["supportStatus"][] = [
  "full",
  "partial",
  "undecided",
  "planned",
  "not-planned",
];
let searchResults = computed(() =>
  searchTerm.value
    ? dashboard.features.filter((feature) =>
        feature.name.toLowerCase().includes(searchTerm.value),
      )
    : dashboard.features,
);
let tabs = computed(() =>
  statuses.map(([status, label]) => ({
    status,
    label,
    count: searchResults.value.filter(
      (feature) => feature.supportStatus === status,
    ).length,
  })),
);
let matches = computed(() =>
  support.value
    ? searchResults.value.filter(
        (feature) => feature.supportStatus === support.value,
      )
    : searchResults.value,
);
let { sortBy, directionFor, rows } = useTable(matches, {
  name: (feature) => feature.name,
  support: (feature) => supportLabels[feature.supportStatus],
  desktop: (feature) => feature.desktop ?? "Unverified",
  scope: (feature) => (feature.support === "none" ? "" : (feature.scope ?? "")),
});
let sectionFeatures = new Map<string, Feature[]>();

for (let feature of dashboard.features) {
  let key = sectionKey(feature);
  let features = sectionFeatures.get(key);

  if (features) features.push(feature);
  else sectionFeatures.set(key, [feature]);
}

let sectionCoverage = [...sectionFeatures].map(([key, features]) => {
  let counts = coverageStatusOrder
    .map((status) => ({
      status,
      label: supportLabels[status],
      count: features.filter((feature) => feature.supportStatus === status)
        .length,
    }))
    .filter(({ count }) => count > 0);
  let notPlanned =
    counts.find(({ status }) => status === "not-planned")?.count ?? 0;
  let full = counts.find(({ status }) => status === "full")?.count ?? 0;

  return {
    key,
    label: `${features[0].group} / ${features[0].section}`,
    count: `${full}/${features.length - notPlanned}`,
    detail: notPlanned
      ? `${notPlanned} ${supportLabels["not-planned"].toLowerCase()}`
      : "",
    summary: counts
      .map(({ label, count }) => `${count} ${label.toLowerCase()}`)
      .join(", "),
    segments: counts.filter(({ status }) => status !== "not-planned"),
  };
});

let sections = computed(() => {
  let visible = new Map<string, Feature[]>();

  for (let feature of rows.value) {
    let key = sectionKey(feature);
    let features = visible.get(key);

    if (features) features.push(feature);
    else visible.set(key, [feature]);
  }

  return sectionCoverage.flatMap((section) => {
    let features = visible.get(section.key);
    return features
      ? [{ ...section, features, expanded: isExpanded(section.key) }]
      : [];
  });
});

function sectionKey(feature: Feature) {
  return `${feature.group}/${feature.section}`;
}

watch(
  () => props.selected,
  async (id) => {
    let feature = dashboard.features.find((entry) => entry.id === id);
    if (!feature) return;

    if (!searchResults.value.includes(feature)) query.value = "";
    if (support.value && support.value !== feature.supportStatus)
      support.value = "";

    openGroup(sectionKey(feature));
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
    <div class="section-head">
      <h2 id="comparison-heading">Features</h2>
    </div>
    <div class="filters">
      <label class="search-field"
        >Search features<input v-model="query" type="search"
      /></label>
      <div class="result-count" role="status">
        {{ matches.length }} features
      </div>
    </div>
    <StatusTabs v-model="support" label="Theseus support" :tabs="tabs" />
    <div class="panel">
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
          <tbody v-for="section in sections" :key="section.key">
            <GroupHeading
              :expanded="section.expanded"
              :count="section.count"
              :summary="section.summary"
              :detail="section.detail"
              @toggle="toggleGroup(section.key)"
            >
              {{ section.label }}
              <template #bar>
                <span
                  v-for="segment in section.segments"
                  :key="segment.status"
                  :data-tone="segment.status"
                  :style="{ flex: segment.count }"
                  :title="`${segment.count} ${segment.label.toLowerCase()}`"
                ></span>
              </template>
            </GroupHeading>
            <template v-if="section.expanded">
              <tr
                v-for="feature in section.features"
                :id="`feature-${feature.id}`"
                :key="feature.id"
                :class="{ selected: selected === feature.id }"
              >
                <th scope="row">
                  <a class="feature-name" :href="`#comparison/${feature.id}`">{{
                    feature.name
                  }}</a>
                  <div
                    class="feature-details"
                    v-if="feature.notes?.length || feature.highlight"
                  >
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
                  </div>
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
            </template>
          </tbody>
        </table>
      </div>
      <p v-else class="empty">No features match these filters.</p>
    </div>
  </section>
</template>
