<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
/** cut: the design system's cut bottom-right corner. #actions: small controls at the right of the title. */
defineProps<{ title?: string; cut?: boolean }>();
</script>

<template>
  <section class="card" :class="{ 'card-cut': cut }">
    <div v-if="title && $slots.actions" class="card-header d-flex align-items-center justify-content-between gap-2">
      <h2 class="h5 mb-0">{{ title }}</h2>
      <slot name="actions" />
    </div>
    <h2 v-else-if="title" class="card-header h5 mb-0">{{ title }}</h2>
    <div class="card-body"><slot /></div>
  </section>
</template>
