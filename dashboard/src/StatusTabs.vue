<script setup lang="ts">
defineProps<{
  label: string;
  tabs: { status: string; label: string; count: number }[];
}>();
let selected = defineModel<string>({ required: true });
</script>

<template>
  <div class="status-tabs" role="group" :aria-label="label">
    <button
      v-for="tab in tabs"
      :key="tab.status"
      class="status-tab"
      type="button"
      :aria-pressed="selected === tab.status"
      @click="selected = selected === tab.status ? '' : tab.status"
    >
      <span class="tab-label"
        ><span class="dot" :data-tone="tab.status" aria-hidden="true"></span
        >{{ tab.label }}</span
      >
      <strong class="tab-count">{{ tab.count }}</strong>
    </button>
  </div>
</template>
