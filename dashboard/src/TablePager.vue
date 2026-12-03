<script setup lang="ts">
defineProps<{ pageCount: number }>();
let page = defineModel<number>("page", { required: true });
let pageSize = defineModel<number>("pageSize", { required: true });
let sizes = [200, 500, 1000, 2000, 5000];
</script>

<template>
  <div class="table-toolbar">
    <slot name="controls" />
    <div class="result-count" role="status"><slot /></div>
    <div class="pagination">
      <label
        >Items per page
        <select v-model="pageSize">
          <option v-for="size in sizes" :key="size" :value="size">
            {{ size }}
          </option>
          <option :value="0">Unlimited</option>
        </select></label
      >
      <template v-if="pageCount > 1">
        <button type="button" :disabled="page === 1" @click="page--">
          Previous
        </button>
        <span role="status">{{ page }} / {{ pageCount }}</span>
        <button type="button" :disabled="page === pageCount" @click="page++">
          Next
        </button>
      </template>
    </div>
  </div>
</template>
