<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Initials avatar. Decorative: the name is always shown or labelled next to it. -->
<script setup lang="ts">
import { computed } from 'vue';

const props = defineProps<{ name: string; size?: 'xs' | 'sm' | 'lg' }>();
const initials = computed(() =>
  props.name.split(/\s+/).filter(Boolean).slice(0, 2).map((w) => w[0]).join('') || '?',
);
</script>

<template>
  <span :class="['avatar', 'theme-primary', size && `avatar-${size}`]" aria-hidden="true">{{ initials }}</span>
</template>
