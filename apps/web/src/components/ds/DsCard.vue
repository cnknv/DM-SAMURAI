<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
/** cut: the design system's cut bottom-right corner */
defineProps<{ title?: string; cut?: boolean }>();
</script>

<template>
  <section class="card" :class="{ 'card-cut': cut }">
    <h2 v-if="title" class="card-header h5 mb-0">{{ title }}</h2>
    <div class="card-body"><slot /></div>
  </section>
</template>
