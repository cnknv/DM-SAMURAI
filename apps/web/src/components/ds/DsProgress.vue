<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Bootstrap progress bar: `value` of `max`, with a visible label for screen readers and sighted users alike. -->
<script setup lang="ts">
import { computed } from 'vue';

const props = defineProps<{ value: number; max: number; label: string }>();
const pct = computed(() => (props.max > 0 ? Math.round((props.value / props.max) * 100) : 0));
</script>

<template>
  <div>
    <div class="d-flex justify-content-between small mb-1"><span>{{ label }}</span><span>{{ pct }} %</span></div>
    <div class="progress" role="progressbar" :aria-label="label" :aria-valuenow="value" aria-valuemin="0" :aria-valuemax="max">
      <div class="progress-bar" :style="{ width: `${pct}%` }"></div>
    </div>
  </div>
</template>
