<script setup lang="ts">
import comparison from "../.generated/comparison.md?raw";
import { markdown } from "./markdown";

let html = markdown.render(comparison);
</script>

<template>
  <article class="view overview" v-html="html"></article>
</template>
