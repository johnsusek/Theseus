<script setup lang="ts">
import { computed } from "vue";
import { dashboard, formatDate, sourceLabels } from "./data";

let props = defineProps<{ selected: string }>();
let scan = computed(
  () =>
    dashboard.scans.find((entry) => entry.id === props.selected) ??
    dashboard.scans[0],
);
let previous = computed(() =>
  dashboard.scans.find((entry) => entry.id === scan.value.previous),
);

function chooseScan(event: Event) {
  let select = event.target as HTMLSelectElement;
  window.location.hash = `progress/${select.value}`;
}
</script>

<template>
  <section class="view" aria-labelledby="progress-heading">
    <div class="section-head">
      <div>
        <h2 id="progress-heading">Progress</h2>
        <p class="subtle">
          Theseus releases and changes in the official bundles.
        </p>
      </div>
    </div>
    <div class="progress-grid">
      <section class="panel scan-panel" aria-labelledby="scan-heading">
        <div class="panel-heading">
          <div>
            <h3 id="scan-heading">Official app report</h3>
            <p class="subtle">
              Scanned
              <time :datetime="scan.scanned">{{
                formatDate(scan.scanned)
              }}</time>
            </p>
          </div>
          <label
            >Version pair<select :value="scan.id" @change="chooseScan">
              <option
                v-for="entry in dashboard.scans"
                :key="entry.id"
                :value="entry.id"
              >
                Desktop {{ entry.desktop }} / CLI {{ entry.cli }}
              </option>
            </select></label
          >
        </div>
        <div class="scan-content">
          <h4>Bundle changes</h4>
          <p v-if="previous" class="subtle">
            Compared with Desktop {{ previous.desktop }} and CLI
            {{ previous.cli }}.
          </p>
          <p v-else class="subtle">This is the first reviewed scan.</p>
          <div v-if="scan.changes.length" class="table-scroll scan-changes">
            <table>
              <thead>
                <tr>
                  <th scope="col">Change</th>
                  <th scope="col">Item</th>
                  <th scope="col">Before</th>
                  <th scope="col">After</th>
                </tr>
              </thead>
              <tbody>
                <tr
                  v-for="change in scan.changes"
                  :key="`${change.change}/${change.id}`"
                >
                  <td class="capitalize">{{ change.change }}</td>
                  <th scope="row">
                    <code>{{ change.id }}</code>
                  </th>
                  <td>
                    {{
                      change.before
                        .map((source) => sourceLabels[source])
                        .join(", ") || "–"
                    }}
                  </td>
                  <td>
                    {{
                      change.after
                        .map((source) => sourceLabels[source])
                        .join(", ") || "–"
                    }}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <p v-else-if="previous" class="subtle">
            The scan found no inventory changes.
          </p>

          <dl class="scan-metrics">
            <div>
              <dt>XML tags</dt>
              <dd>{{ scan.counts.tag ?? 0 }}</dd>
            </div>
            <div>
              <dt>Tools</dt>
              <dd>{{ scan.counts.tool ?? 0 }}</dd>
            </div>
            <div>
              <dt>Wording checks</dt>
              <dd>{{ scan.counts.sentence ?? 0 }}</dd>
            </div>
          </dl>
          <details class="wording">
            <summary>Tracked wording</summary>
            <ul>
              <li v-for="(present, marker) in scan.wording" :key="marker">
                <code>{{ marker }}</code
                ><span
                  class="status"
                  :data-tone="present ? 'handled' : 'partial'"
                  >{{ present ? "Found" : "Missing" }}</span
                >
              </li>
            </ul>
          </details>
          <a class="text-link" href="#parity">Browse the latest inventory</a>
        </div>
      </section>

      <section class="panel release-panel" aria-labelledby="release-heading">
        <div class="panel-heading">
          <h3 id="release-heading">Theseus releases</h3>
        </div>
        <ol class="releases">
          <li v-for="release in dashboard.releases" :key="release.tag">
            <div class="release-title">
              <a :href="release.url"
                >{{ release.tag }} <span aria-hidden="true">↗</span></a
              ><time :datetime="release.date">{{
                formatDate(release.date)
              }}</time>
            </div>
            <ul>
              <li v-for="highlight in release.highlights" :key="highlight">
                {{ highlight }}
              </li>
            </ul>
          </li>
        </ol>
      </section>
    </div>
  </section>
</template>
