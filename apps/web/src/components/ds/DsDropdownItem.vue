<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- A DsDropdown entry: a router link when `to` is set, otherwise a button. -->
<script setup lang="ts">
import type { RouteLocationRaw } from 'vue-router';
import DsIcon from './DsIcon.vue';
import type { IconName } from './icons';

defineProps<{ to?: RouteLocationRaw; icon?: IconName }>();
</script>

<template>
  <RouterLink v-if="to" class="menu-item" :to="to"><DsIcon v-if="icon" :name="icon" class="me-2" /><slot /></RouterLink>
  <button v-else type="button" class="menu-item"><DsIcon v-if="icon" :name="icon" class="me-2" /><slot /></button>
</template>
