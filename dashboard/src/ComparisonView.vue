<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import { dashboard, formatDate, type Feature } from "./data";

let props = defineProps<{ selected: string }>();
let query = ref("");
let category = ref("");
let support = ref("");
let strengthsOnly = ref(false);
let supportLabels = dashboard.supportLabels;
let categories = [
  ...new Set(dashboard.features.map((feature) => feature.group)),
];
let totals = Object.keys(supportLabels).map((status) => ({
  status: status as Feature["supportStatus"],
  count: dashboard.features.filter(
    (feature) => feature.supportStatus === status,
  ).length,
}));
let matches = computed(() => {
  let term = query.value.trim().toLowerCase();

  return dashboard.features.filter(
    (feature) =>
      (!category.value || feature.group === category.value) &&
      (!support.value || feature.supportStatus === support.value) &&
      (!strengthsOnly.value || feature.highlight) &&
      (!term ||
        [
          feature.name,
          feature.section,
          feature.desktop,
          ...(feature.notes ?? []),
        ]
          .join(" ")
          .toLowerCase()
          .includes(term)),
  );
});
let sections = computed(() => {
  let groups = new Map<
    string,
    { group: string; title: string; rows: Feature[] }
  >();

  for (let feature of matches.value) {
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
      category.value = "";
      support.value = "";
      strengthsOnly.value = false;
    }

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
      <div>
        <h2 id="comparison-heading">Feature comparison</h2>
        <p class="subtle">
          Audited
          <time :datetime="dashboard.review.date">{{
            formatDate(dashboard.review.date)
          }}</time>
          on
          <a :href="`${dashboard.repository}/tree/${dashboard.review.commit}`"
            ><code>{{ dashboard.review.commit.slice(0, 7) }}</code></a
          >. Newer checks link to the commit in their row.
        </p>
      </div>
      <a class="quiet-link" :href="dashboard.officialDocs"
        >Claude Code Desktop docs <span aria-hidden="true">↗</span></a
      >
    </div>

    <div class="metrics" aria-label="Theseus support totals">
      <button
        v-for="metric in totals"
        :key="metric.status"
        class="metric"
        type="button"
        :aria-pressed="support === metric.status"
        @click="support = support === metric.status ? '' : metric.status"
      >
        <span class="metric-label"
          ><span class="dot" :data-tone="metric.status"></span
          >{{ supportLabels[metric.status] }}</span
        >
        <strong>{{ metric.count }}</strong>
      </button>
    </div>

    <div class="panel">
      <div class="filters">
        <label class="search-field"
          >Search features<input
            v-model="query"
            type="search"
            placeholder="e.g. worktree"
        /></label>
        <label
          >Category<select v-model="category">
            <option value="">All categories</option>
            <option v-for="item in categories" :key="item">{{ item }}</option>
          </select></label
        >
        <label
          >Theseus support<select v-model="support">
            <option value="">All statuses</option>
            <option
              v-for="(label, value) in supportLabels"
              :key="value"
              :value="value"
            >
              {{ label }}
            </option>
          </select></label
        >
        <label class="check"
          ><input v-model="strengthsOnly" type="checkbox" /> Theseus
          strengths</label
        >
      </div>
      <div class="result-count" role="status">
        {{ matches.length }} of {{ dashboard.features.length }} features
      </div>

      <div v-if="sections.length" class="table-scroll">
        <table class="comparison-table">
          <thead>
            <tr>
              <th scope="col">Feature</th>
              <th scope="col">Theseus</th>
              <th scope="col">Claude Code Desktop</th>
              <th scope="col">Scope</th>
            </tr>
          </thead>
          <tbody
            v-for="section in sections"
            :key="`${section.group}/${section.title}`"
          >
            <tr class="group-row">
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
                <p
                  v-if="strengthsOnly && feature.highlight"
                  class="feature-note"
                >
                  {{ feature.highlight }}
                </p>
                <details
                  v-if="feature.notes?.length || feature.reviewed"
                  :open="selected === feature.id"
                >
                  <summary>Details</summary>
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
                {{
                  feature.supportStatus === "not-planned"
                    ? ""
                    : (feature.scope ?? "–")
                }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p v-else class="empty">No features match these filters.</p>
    </div>
  </section>
</template>
