<script setup lang="ts">
defineProps<{
  expanded: boolean;
  count: string;
  summary: string;
  detail?: string;
  segments: { status: string; label: string; count: number }[];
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
        <span class="table-group-label"><slot /></span>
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
        <span v-if="detail" class="table-group-detail" aria-hidden="true">{{
          detail
        }}</span>
      </button>
    </th>
  </tr>
</template>
