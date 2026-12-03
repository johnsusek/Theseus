<script setup lang="ts">
defineProps<{ expanded: boolean; count: string; summary: string }>();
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
        <span class="chart-bar table-group-bar" aria-hidden="true"
          ><slot name="bar"
        /></span>
      </button>
    </th>
  </tr>
</template>
