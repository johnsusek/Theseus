<script setup lang="ts">
import OverviewView from "./OverviewView.vue";
import { dashboard } from "./data";
import strings from "./strings.json";
import appIcon from "../../App/AppIcon.icon/Assets/labyrinth.svg?inline";

let standalone = document.documentElement.hasAttribute("data-standalone");
let artifact = new URL("./dashboard.html", window.location.href).href;

function focusDashboard() {
  document.getElementById("dashboard-content")?.focus();
}
</script>

<template>
  <a class="skip-link" href="#dashboard-content" @click.prevent="focusDashboard">{{ strings.skipToDashboard }}</a>
  <header class="masthead">
    <div class="frame masthead-inner">
      <a href="#" class="brand">
        <img :src="appIcon" alt="" width="30" height="30" />
        <span>Theseus</span>
      </a>
      <nav class="navigation" aria-label="Dashboard">
        <a :href="dashboard.tracker">{{ strings.tracker }}</a>
      </nav>
      <a class="repo-link" :href="dashboard.repository">{{ strings.github }} <span aria-hidden="true">↗</span></a>
    </div>
  </header>

  <main class="frame" id="dashboard-content" tabindex="-1">
    <OverviewView />

    <footer v-if="!standalone" class="site-footer">
      <div class="download-links" aria-label="Downloads">
        <a :href="artifact" download>{{ strings.standaloneHtml }}</a>
        <a href="./comparison.md" download>{{ strings.featuresMarkdown }}</a>
      </div>
    </footer>
  </main>
</template>
