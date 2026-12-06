<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Filter chip (one of a group). -->
<script setup lang="ts">
defineProps<{ active?: boolean }>();
</script>

<template>
  <button type="button" class="chip" :class="{ active }" :aria-pressed="active ? 'true' : 'false'"><slot /></button>
</template>
