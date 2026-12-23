<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Plain table for short lists. Long, server-paged lists get DsDataTable (TanStack Table) later.
     Cells render row[key]; override one with a `#cell-<key>="{ row }"` slot, a header cell with `#head-<key>`. -->
<script setup lang="ts" generic="Row extends Record<string, unknown>">
defineProps<{
  columns: { key: string; label: string; align?: 'end' }[];
  rows: Row[];
  rowKey: keyof Row;
  empty?: string;
  /** the rowKey value of the row to highlight (the one open beside the table) */
  selected?: unknown;
}>();
</script>

<template>
  <div class="table-responsive border">
    <table class="table table-hover mb-0">
      <thead>
        <tr>
          <th v-for="c in columns" :key="c.key" scope="col" :class="c.align && `text-${c.align}`"><slot :name="`head-${c.key}`">{{ c.label }}</slot></th>
        </tr>
      </thead>
      <tbody>
        <tr v-for="row in rows" :key="String(row[rowKey])" :class="{ selected: selected !== undefined && row[rowKey] === selected }"
          :aria-current="selected !== undefined && row[rowKey] === selected ? 'true' : undefined">
          <td v-for="c in columns" :key="c.key" :class="c.align && `text-${c.align}`">
            <slot :name="`cell-${c.key}`" :row="row">{{ row[c.key] }}</slot>
          </td>
        </tr>
        <tr v-if="!rows.length">
          <td :colspan="columns.length" class="fg-3">{{ empty ?? 'Nothing here yet.' }}</td>
        </tr>
      </tbody>
    </table>
  </div>
</template>
