import { computed, ref, watch } from "vue";

export let query = ref("");
export let hideUncommon = ref(true);
export let hideUnplanned = ref(true);
let searchTerm = computed(() => query.value.trim().toLowerCase());

export function matchesFilters(entry: {
  name: string;
  importance: string | null;
  status: string;
}) {
  return (
    entry.name.toLowerCase().includes(searchTerm.value) &&
    (!hideUncommon.value || entry.importance === "common") &&
    (!hideUnplanned.value || entry.status !== "not-planned")
  );
}

export function useSearchGroups() {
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

  function setGroups(keys: string[], expanded: boolean) {
    for (let key of keys) {
      if (isExpanded(key) !== expanded) toggleGroup(key);
    }
  }

  return {
    isExpanded,
    toggleGroup,
    setGroups,
  };
}
