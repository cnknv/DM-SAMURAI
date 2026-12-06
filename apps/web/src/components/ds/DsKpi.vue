<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
defineProps<{ label: string; value: string | number | null | undefined }>();
</script>

<template>
  <div class="kpi">
    <div class="kpi-label">{{ label }}</div>
    <div class="kpi-value">{{ value ?? '—' }}</div>
    <div v-if="$slots.default" class="kpi-delta"><slot /></div>
  </div>
</template>
