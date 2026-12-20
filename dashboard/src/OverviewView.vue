<script setup lang="ts">
import { computed, ref, watch } from "vue";
import comparison from "../.generated/comparison.md?raw";
import { markdown } from "./markdown";
import StatusTabs from "./StatusTabs.vue";

// Cells hold escaped pipes (`\|`), so a cell boundary is a pipe without a backslash before it.
let supportPattern = /^\|(?:[^|\\]|\\.)*\|\s*!\[[^\]]*\]\[(\w+)\]/;
let legendPattern = /^!\[.*$/m;
let legend = comparison.match(legendPattern)?.[0] ?? "";
let [intro, body] = comparison.split(legend);
let references = body.match(/^\[\w+\]: .*$/gm)?.join("\n") ?? "";
let introHtml = markdown.render(intro);
let status = ref("");

// The legend names each support level in order, so the tabs take their labels from it.
let tabs = legend.split(" · ").map((part) => {
  let [, key, label] = part.match(/\]\[(\w+)\]\s*(.*)/) ?? [];
  let count = body
    .split("\n")
    .filter((line) => line.match(supportPattern)?.[1] === key).length;
  return { status: key, label, count };
});

let sections = body.split(/^(?=## )/m);
let featureRows = body.split("\n").filter((line) => supportPattern.test(line));
let plan = ref("");
let planOf = (line: string) => line.split(/(?<!\\)\|/)[4]?.trim() ?? "";
let planTabs = ["Yes", "No", "Undecided"].map((label) => ({
  status: label,
  label,
  count: featureRows.filter(
    (line) =>
      line.match(supportPattern)?.[1] === "none" && planOf(line) === label,
  ).length,
}));

watch(status, () => (plan.value = ""));

let html = computed(() => {
  if (!status.value) return markdown.render(body);

  let kept = sections.flatMap((section) => {
    let lines = section.split("\n").filter((line) => {
      let support = line.match(supportPattern)?.[1];

      if (!support) return true;

      return (
        support === status.value && (!plan.value || planOf(line) === plan.value)
      );
    });
    let rows = lines.filter((line) => supportPattern.test(line));

    if (!rows.length) return [];

    return lines
      .filter((line) => {
        let marker = line.match(/^- (\[\d+\])/)?.[1];
        return !marker || rows.some((row) => row.includes(marker));
      })
      .join("\n");
  });
  return markdown.render(kept.join("\n") + "\n" + references);
});
</script>

<template>
  <article class="view overview">
    <div v-html="introHtml"></div>
    <StatusTabs v-model="status" label="Theseus support" :tabs="tabs" />
    <div v-if="status === 'none'" class="plan-row">
      <span class="plan-label" aria-hidden="true">Planned</span>
      <StatusTabs
        v-model="plan"
        class="plan-tabs"
        label="Planned"
        :tabs="planTabs"
      />
    </div>
    <div v-html="html"></div>
  </article>
</template>
