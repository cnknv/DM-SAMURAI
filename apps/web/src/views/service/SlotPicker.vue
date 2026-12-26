<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Free start times for one day as chips: morning, then afternoon. v-model = the picked 'YYYY-MM-DDTHH:MM'. -->
<script setup lang="ts">
import { computed } from 'vue';
import DsChip from '../../components/ds/DsChip.vue';
import { clock, type Slot } from './appointments';

const model = defineModel<string>({ default: '' });
const props = defineProps<{ slots: Slot[]; loading?: boolean; closed?: boolean; showTechs?: boolean }>();
const groups = computed(() => [
  { label: 'Morning', slots: props.slots.filter((s) => s.time < '12:00') },
  { label: 'Afternoon', slots: props.slots.filter((s) => s.time >= '12:00') },
].filter((g) => g.slots.length));
</script>

<template>
  <div>
    <p v-if="loading" class="small fg-3 mb-0">Looking for free times…</p>
    <p v-else-if="closed" class="small fg-3 mb-0">The shop is closed that day.</p>
    <p v-else-if="!slots.length" class="small fg-3 mb-0">No free times that day. Try another day.</p>
    <div v-else class="vstack gap-3">
      <div v-for="g in groups" :key="g.label">
        <div class="small fg-3 mb-1">{{ g.label }}</div>
        <div class="d-flex flex-wrap gap-2" role="group" :aria-label="`${g.label} times`">
          <DsChip v-for="s in g.slots" :key="s.startsAt" :active="model === s.startsAt" @click="model = s.startsAt">
            {{ clock(s.time) }}<template v-if="showTechs && s.technicians"> · {{ s.technicians.length }} free</template>
          </DsChip>
        </div>
      </div>
    </div>
  </div>
</template>
