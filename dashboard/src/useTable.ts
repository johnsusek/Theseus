import { computed, ref, shallowRef, watch, type ComputedRef } from "vue";

export type SortDirection = "ascending" | "descending";

let collator = new Intl.Collator(undefined, {
  numeric: true,
  sensitivity: "base",
});

export function useTable<Row, Column extends string>(
  items: ComputedRef<Row[]>,
  columns: Record<Column, (row: Row) => string>,
) {
  let sort = shallowRef<{ column: Column; direction: SortDirection }>();
  let pageSize = ref(200);
  let page = ref(1);
  let ordered = computed(() => {
    let order = sort.value;
    if (!order) return items.value;

    let value = columns[order.column];
    let direction = order.direction === "ascending" ? 1 : -1;
    return [...items.value].sort(
      (left, right) => direction * collator.compare(value(left), value(right)),
    );
  });
  let pageCount = computed(() =>
    pageSize.value
      ? Math.max(1, Math.ceil(ordered.value.length / pageSize.value))
      : 1,
  );
  let rows = computed(() => {
    if (!pageSize.value) return ordered.value;

    let start = (page.value - 1) * pageSize.value;
    return ordered.value.slice(start, start + pageSize.value);
  });

  watch(
    [items, sort, pageSize],
    () => {
      page.value = 1;
    },
    { flush: "sync" },
  );

  function sortBy(column: Column) {
    if (sort.value?.column !== column) {
      sort.value = { column, direction: "ascending" };
    } else if (sort.value.direction === "ascending") {
      sort.value = { column, direction: "descending" };
    } else {
      sort.value = undefined;
    }
  }

  function directionFor(column: Column) {
    return sort.value?.column === column ? sort.value.direction : undefined;
  }

  function showRow(test: (row: Row) => boolean) {
    let index = ordered.value.findIndex(test);
    if (index >= 0 && pageSize.value)
      page.value = Math.floor(index / pageSize.value) + 1;
  }

  return {
    sort,
    sortBy,
    directionFor,
    pageSize,
    page,
    pageCount,
    rows,
    showRow,
  };
}
