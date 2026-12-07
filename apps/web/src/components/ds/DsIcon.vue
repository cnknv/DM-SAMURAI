<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- An icon from ./icons.ts. Decorative only: always next to text, so screen readers skip it. -->
<script setup lang="ts">
import { ICONS, type IconName } from './icons';

defineProps<{ name: IconName }>();
</script>

<template>
  <!-- v-html is safe here: the SVG comes from our own bundle, never from user input -->
  <span class="ds-icon" aria-hidden="true" v-html="ICONS[name]" />
</template>

<style>
.ds-icon { display: inline-flex; flex-shrink: 0; width: 1em; height: 1em; vertical-align: -0.125em; }
.ds-icon > svg { width: 100%; height: 100%; }
</style>
