import { computed, ref } from "vue";

export let query = ref("");
export let status = ref("");
let searchTerm = computed(() => query.value.trim().toLowerCase());

export function matchesSearch(entry: { name: string }) {
  return entry.name.toLowerCase().includes(searchTerm.value);
}

export function matchesFilters(entry: { name: string; status: string }) {
  return (
    matchesSearch(entry) && (!status.value || entry.status === status.value)
  );
}
