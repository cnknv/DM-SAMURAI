<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Bootstrap 6: the `check` class sits on the <input> itself, no wrapper element. -->
<script setup lang="ts">
const model = defineModel<boolean>({ default: false });
defineProps<{ label: string; hint?: string; disabled?: boolean }>();
</script>

<template>
  <label class="d-flex gap-2 align-items-start">
    <input v-model="model" type="checkbox" class="check" :disabled="disabled" />
    <span>
      {{ label }}
      <span v-if="hint" class="d-block small fg-3">{{ hint }}</span>
    </span>
  </label>
</template>
