<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Bootstrap 6 Menu (v5's "dropdown"). Keyboard navigation, Escape and click-outside come from Bootstrap. -->
<script setup lang="ts">
import Menu from 'bootstrap/js/dist/menu.js'; // importing it also registers the data-bs-toggle="menu" handlers
import { onBeforeUnmount, useTemplateRef } from 'vue';

withDefaults(defineProps<{ label: string; placement?: string }>(), { placement: 'bottom-start' });

const toggle = useTemplateRef<HTMLButtonElement>('toggle');
onBeforeUnmount(() => toggle.value && Menu.getInstance(toggle.value)?.dispose());
</script>

<template>
  <div class="d-inline-block">
    <button
      ref="toggle"
      type="button"
      class="btn-text theme-secondary d-inline-flex align-items-center gap-2"
      data-bs-toggle="menu"
      :data-bs-placement="placement"
      aria-expanded="false"
      :aria-label="label"
    >
      <slot name="toggle">{{ label }}</slot>
    </button>
    <div class="menu">
      <template v-if="$slots.header">
        <div class="menu-header"><slot name="header" /></div>
        <hr class="menu-divider" />
      </template>
      <slot />
    </div>
  </div>
</template>
