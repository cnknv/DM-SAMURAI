<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
const model = defineModel<string>({ default: '' });
defineProps<{ label: string; placeholder?: string }>();
</script>

<template>
  <input v-model="model" class="form-control" type="search" :placeholder="placeholder" :aria-label="label" />
</template>
