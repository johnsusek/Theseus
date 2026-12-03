import { computed, ref, watch } from "vue";

export function useSearchGroups() {
  let query = ref("");
  let searchTerm = computed(() => query.value.trim().toLowerCase());
  let expandedGroups = ref(new Set<string>());
  let collapsedSearchGroups = ref(new Set<string>());

  watch(searchTerm, () => collapsedSearchGroups.value.clear());

  function isExpanded(key: string) {
    return searchTerm.value
      ? !collapsedSearchGroups.value.has(key)
      : expandedGroups.value.has(key);
  }

  function toggleGroup(key: string) {
    let toggledGroups = searchTerm.value
      ? collapsedSearchGroups.value
      : expandedGroups.value;

    if (toggledGroups.delete(key)) return;

    toggledGroups.add(key);
  }

  function openGroup(key: string) {
    expandedGroups.value.add(key);
    collapsedSearchGroups.value.delete(key);
  }

  return {
    query,
    searchTerm,
    expandedGroups,
    isExpanded,
    toggleGroup,
    openGroup,
  };
}
