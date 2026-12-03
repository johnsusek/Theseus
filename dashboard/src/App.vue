<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from "vue";
import ComparisonView from "./ComparisonView.vue";
import ParityView from "./ParityView.vue";
import ProgressView from "./ProgressView.vue";
import { dashboard, formatDate } from "./data";
import appIcon from "../../App/AppIcon.icon/Assets/labyrinth.svg?inline";

let hash = ref(window.location.hash.slice(1));
let view = computed(() => hash.value.split("/")[0]);
let selected = computed(() => hash.value.split("/")[1] ?? "");
let standalone = document.documentElement.hasAttribute("data-standalone");
let tabs = [
  { id: "comparison", label: "Comparison" },
  { id: "parity", label: "Parity" },
  { id: "progress", label: "Progress" },
];
let active = computed(
  () => tabs.find((tab) => tab.id === view.value)?.id ?? "comparison",
);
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
      <a href="#comparison" class="brand"
        ><img :src="appIcon" alt="" width="30" height="30" /> Theseus</a
      >
      <a class="repo-link" :href="dashboard.repository"
        >GitHub <span aria-hidden="true">↗</span></a
      >
    </div>
  </header>

  <main class="frame" id="dashboard-content" tabindex="-1">
    <section class="hero" aria-labelledby="title">
      <div>
        <h1 id="title">Theseus parity</h1>
        <p>
          Feature comparison with Claude Code Desktop, transcript coverage, and
          release changes.
        </p>
      </div>
      <dl class="versions">
        <div>
          <dt>Theseus main</dt>
          <dd>
            <a :href="`${dashboard.repository}/commit/${dashboard.main.commit}`"
              ><code>{{ dashboard.main.commit.slice(0, 7) }}</code></a
            >
          </dd>
        </div>
        <div>
          <dt>Claude Desktop</dt>
          <dd>
            <code>{{ latest.desktop }}</code>
          </dd>
        </div>
        <div>
          <dt>Claude Code CLI</dt>
          <dd>
            <code>{{ latest.cli }}</code>
          </dd>
        </div>
      </dl>
    </section>

    <nav class="navigation" aria-label="Dashboard">
      <a
        v-for="tab in tabs"
        :key="tab.id"
        :href="`#${tab.id}`"
        :aria-current="active === tab.id ? 'page' : undefined"
        >{{ tab.label }}</a
      >
    </nav>

    <ComparisonView v-if="active === 'comparison'" :selected="selected" />
    <ParityView v-else-if="active === 'parity'" />
    <ProgressView v-else :selected="selected" />

    <footer class="site-footer">
      <p>
        Upstream scan
        <time :datetime="latest.scanned">{{ formatDate(latest.scanned) }}</time>
      </p>
      <div v-if="!standalone" class="download-links" aria-label="Downloads">
        <a :href="artifact" download>Standalone HTML</a>
        <a href="./comparison.md" download>Comparison Markdown</a>
        <a href="./official-app-report.md" download>Official scan Markdown</a>
        <a href="./data.json" download>JSON</a>
      </div>
    </footer>
  </main>
</template>
