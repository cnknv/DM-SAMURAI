<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Tabs: Bootstrap 6 .nav-tabs, state kept in Vue (no Bootstrap JS). The default slot is the active tab's panel.
     Keyboard: arrow keys, Home and End move between tabs (WAI-ARIA tabs pattern). -->
<script setup lang="ts" generic="K extends string">
import { computed, nextTick, ref, useId } from 'vue';

const model = defineModel<K>({ required: true });
/** tabs: key → label */
const props = defineProps<{ tabs: Readonly<Record<K, string>>; label: string }>();
const id = useId();
const buttons = ref<HTMLButtonElement[]>([]);
const entries = computed(() => Object.entries(props.tabs) as [K, string][]);

async function onKey(e: KeyboardEvent, i: number) {
  const keys = entries.value.map(([k]) => k);
  const next = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: keys.length - 1 }[e.key];
  if (next === undefined) return;
  e.preventDefault();
  const j = (next + keys.length) % keys.length;
  model.value = keys[j]!;
  await nextTick();
  buttons.value[j]?.focus();
}
</script>

<template>
  <div>
    <ul class="nav nav-tabs" role="tablist" :aria-label="label">
      <li v-for="([key, text], i) in entries" :key="key" class="nav-item" role="presentation">
        <button
          :id="`${id}-${key}`"
          ref="buttons"
          type="button"
          class="nav-link"
          :class="{ active: model === key }"
          role="tab"
          :aria-selected="model === key"
          :aria-controls="`${id}-panel`"
          :tabindex="model === key ? 0 : -1"
          @click="model = key"
          @keydown="onKey($event, i)"
        >{{ text }}</button>
      </li>
    </ul>
    <div :id="`${id}-panel`" class="pt-4" role="tabpanel" :aria-labelledby="`${id}-${model}`" tabindex="0">
      <slot />
    </div>
  </div>
</template>
