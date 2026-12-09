<script setup lang="ts">
defineProps<{
  expanded: boolean;
  count: string;
  summary: string;
  segments: { status: string; label: string; count: number }[];
  help?: string;
}>();
defineEmits<{ toggle: [] }>();
</script>

<template>
  <tr class="table-group">
    <th scope="rowgroup" colspan="4">
      <button
        class="table-group-toggle"
        type="button"
        :aria-expanded="expanded"
        @click="$emit('toggle')"
      >
        <span class="table-group-label"
          ><slot /><svg
            v-if="help"
            class="group-help"
            viewBox="0 0 16 16"
            role="img"
            :aria-label="help"
          >
            <title>{{ help }}</title>
            <circle
              cx="8"
              cy="8"
              r="6.5"
              fill="none"
              stroke="currentColor"
              stroke-width="1.3"
            />
            <circle cx="8" cy="5" r="0.9" fill="currentColor" />
            <path
              d="M8 7.2v4.3"
              stroke="currentColor"
              stroke-width="1.4"
              stroke-linecap="round"
            /></svg
        ></span>
        <span class="visually-hidden">{{ summary }}</span>
        <span class="table-group-count" aria-hidden="true">{{ count }}</span>
        <span class="table-group-bar" aria-hidden="true">
          <span
            v-for="segment in segments"
            :key="segment.status"
            :data-tone="segment.status"
            :style="{ flex: segment.count }"
            :title="`${segment.count} ${segment.label.toLowerCase()}`"
          ></span>
        </span>
      </button>
    </th>
  </tr>
</template>
