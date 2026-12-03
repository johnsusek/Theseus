<script setup lang="ts">
import type { SortDirection } from "./useTable";

defineProps<{ direction?: SortDirection }>();
let emit = defineEmits<{ sort: [] }>();
</script>

<template>
  <th scope="col" :aria-sort="direction">
    <button class="sort-heading" type="button" @click="emit('sort')">
      <slot /><span class="sort-arrow" aria-hidden="true">{{
        direction === "ascending" ? "▲" : direction === "descending" ? "▼" : "↕"
      }}</span>
    </button>
  </th>
</template>
