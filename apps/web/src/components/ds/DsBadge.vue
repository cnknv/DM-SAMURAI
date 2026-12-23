<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
withDefaults(
  defineProps<{
    theme?: 'primary' | 'secondary' | 'success' | 'warning' | 'danger' | 'info';
    variant?: 'subtle' | 'outline' | 'solid';
  }>(),
  { theme: 'secondary', variant: 'subtle' },
);
</script>

<template>
  <span class="badge" :class="[variant !== 'solid' && `badge-${variant}`, `theme-${theme}`]"><slot /></span>
</template>
