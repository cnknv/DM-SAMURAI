<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
withDefaults(defineProps<{ theme?: 'danger' | 'success' | 'info' | 'warning' }>(), { theme: 'danger' });
</script>

<template>
  <div class="alert" :class="`theme-${theme}`" :role="theme === 'danger' ? 'alert' : 'status'"><slot /></div>
</template>
