<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from "vue";
import ComparisonView from "./ComparisonView.vue";
import ParityView from "./ParityView.vue";
import ChangesView from "./ChangesView.vue";
import { dashboard, formatDate } from "./data";
import appIcon from "../../App/AppIcon.icon/Assets/labyrinth.svg?inline";

let hash = ref(window.location.hash.slice(1));
let view = computed(() => hash.value.split("/")[0]);
let selected = computed(() => hash.value.split("/")[1] ?? "");
let standalone = document.documentElement.hasAttribute("data-standalone");
let tabs = [
  { id: "comparison", label: "Features" },
  { id: "parity/xml", label: "XML tags" },
  { id: "parity/transcript", label: "Transcript" },
  { id: "parity/tools", label: "Tools" },
  { id: "progress", label: "Changes" },
];
let parityPage = computed(() =>
  selected.value === "xml" || selected.value === "tools"
    ? selected.value
    : "transcript",
);
let active = computed(() => {
  let id = view.value === "parity" ? `parity/${parityPage.value}` : view.value;
  return tabs.find((tab) => tab.id === id) ?? tabs[0];
});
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
</script>

<template>
  <a class="skip-link" href="#dashboard-content" @click.prevent="focusDashboard"
    >Skip to dashboard</a
  >
  <header class="masthead">
    <div class="frame masthead-inner">
      <a href="#comparison" class="brand">
        <img :src="appIcon" alt="" width="30" height="30" />
        <span>Theseus <span class="brand-accent">Tracker</span></span>
      </a>
      <nav class="navigation" aria-label="Dashboard">
        <a
          v-for="tab in tabs"
          :key="tab.id"
          :href="`#${tab.id}`"
          :aria-current="active.id === tab.id ? 'page' : undefined"
          >{{ tab.label }}</a
        >
      </nav>
      <a class="repo-link" :href="dashboard.repository"
        >GitHub <span aria-hidden="true">↗</span></a
      >
    </div>
  </header>

  <main class="frame" id="dashboard-content" tabindex="-1">
    <ComparisonView v-if="active.id === 'comparison'" :selected="selected" />
    <ParityView
      v-else-if="view === 'parity'"
      :selected="parityPage"
      :heading="active.label"
    />
    <ChangesView v-else :selected="selected" />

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
