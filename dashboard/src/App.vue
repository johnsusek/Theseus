<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from "vue";
import ParityView from "./ParityView.vue";
import OverviewView from "./OverviewView.vue";
import ChangesView from "./ChangesView.vue";
import StatusTabs from "./StatusTabs.vue";
import { coverageLabels, coverageOrder } from "./coverage";
import { dashboard, formatDate, publishedItems } from "./data";
import {
  hideUncommon,
  matchesFilters,
  matchesSearch,
  query,
  status,
} from "./useSearchGroups";
import appIcon from "../../App/AppIcon.icon/Assets/labyrinth.svg?inline";

let hash = ref(window.location.hash.slice(1));
let view = computed(() => hash.value.split("/")[0]);
let selected = computed(() => hash.value.split("/")[1] ?? "");
let standalone = document.documentElement.hasAttribute("data-standalone");
let features = dashboard.trackerFeatures.map((label) => ({
  label,
  slug: label.toLowerCase().replace(/[^a-z0-9]+/g, "-"),
}));
let statusTabs = computed(() => {
  let matches = publishedItems.filter(matchesSearch);

  return coverageOrder
    .map((key) => ({
      status: key,
      label: coverageLabels[key],
      count: matches.filter((entry) => entry.status === key).length,
    }))
    .filter((tab) => tab.count > 0 || tab.status === status.value);
});
let tab = computed(() => {
  if (view.value === "" || view.value === "overview") return "overview";

  return view.value === "progress" ? "progress" : "tracker";
});
let hasMatches = computed(() => publishedItems.some(matchesFilters));
let latest = dashboard.scans[0];
let artifact = new URL("./dashboard.html", window.location.href).href;

function syncHash() {
  hash.value = window.location.hash.slice(1);
}

function focusDashboard() {
  document.getElementById("dashboard-content")?.focus();
}

onMounted(() => window.addEventListener("hashchange", syncHash));
onUnmounted(() => window.removeEventListener("hashchange", syncHash));

watch(
  hash,
  async (id) => {
    await nextTick();
    document.getElementById(id)?.scrollIntoView();
  },
  { immediate: true },
);
</script>

<template>
  <a class="skip-link" href="#dashboard-content" @click.prevent="focusDashboard"
    >Skip to dashboard</a
  >
  <header class="masthead">
    <div class="frame masthead-inner">
      <a href="#overview" class="brand">
        <img :src="appIcon" alt="" width="30" height="30" />
        <span>Theseus</span>
      </a>
      <nav class="navigation" aria-label="Dashboard">
        <a
          href="#overview"
          :aria-current="tab === 'overview' ? 'page' : undefined"
          >Overview</a
        >
        <a
          href="#tracker"
          :aria-current="tab === 'tracker' ? 'page' : undefined"
          >Tracker</a
        >
        <a
          href="#progress"
          :aria-current="tab === 'progress' ? 'page' : undefined"
          >Changes</a
        >
      </nav>
      <a class="repo-link" :href="dashboard.repository"
        >GitHub <span aria-hidden="true">↗</span></a
      >
    </div>
  </header>

  <main class="frame" id="dashboard-content" tabindex="-1">
    <OverviewView v-if="tab === 'overview'" id="overview" />
    <ChangesView
      v-else-if="tab === 'progress'"
      id="progress"
      :selected="selected"
    />
    <template v-else>
      <h1 class="visually-hidden">Theseus Tracker</h1>
      <div class="filters tracker-search">
        <label class="search-field"
          >Search<input v-model="query" type="search"
        /></label>
        <div class="tracker-toggles">
          <label class="check"
            ><input v-model="hideUncommon" type="checkbox" /> Hide
            uncommon</label
          >
        </div>
      </div>
      <StatusTabs
        v-model="status"
        class="summary-tabs"
        label="Theseus status"
        :tabs="statusTabs"
      />
      <div v-if="!hasMatches" class="view">
        <p class="panel empty">No matches.</p>
      </div>
      <ParityView
        v-for="{ label, slug } in features"
        :id="`tracker/${slug}`"
        :key="slug"
        :feature="label"
      />
    </template>

    <footer class="site-footer">
      <p>
        Upstream scan
        <time :datetime="latest.scanned">{{ formatDate(latest.scanned) }}</time>
      </p>
      <div v-if="!standalone" class="download-links" aria-label="Downloads">
        <a :href="artifact" download>Standalone HTML</a>
        <a href="./comparison.md" download>Features Markdown</a>
        <a href="./official-app-report.md" download>Official scan Markdown</a>
        <a href="./data.json" download>JSON</a>
      </div>
    </footer>
  </main>
</template>
