<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- A DsDropdown entry: a router link when `to` is set, otherwise a button. -->
<script setup lang="ts">
import type { RouteLocationRaw } from 'vue-router';

defineProps<{ to?: RouteLocationRaw }>();
</script>

<template>
  <RouterLink v-if="to" class="menu-item" :to="to"><slot /></RouterLink>
  <button v-else type="button" class="menu-item"><slot /></button>
</template>
