import { computed, shallowRef, type ComputedRef } from "vue";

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
  let rows = computed(() => {
    let order = sort.value;
    if (!order) return items.value;

    let value = columns[order.column];
    let direction = order.direction === "ascending" ? 1 : -1;
    return [...items.value].sort(
      (left, right) => direction * collator.compare(value(left), value(right)),
    );
  });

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

  return { sort, sortBy, directionFor, rows };
}
