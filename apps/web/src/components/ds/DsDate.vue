<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Calendar date as a 'YYYY-MM-DD' string (CLAUDE.md rule 2), using the browser's date picker. -->
<script setup lang="ts">
import { useId } from 'vue';

const model = defineModel<string>({ default: '' });
defineProps<{ label: string; error?: string; hint?: string; required?: boolean; max?: string; min?: string }>();
const id = useId();
</script>

<template>
  <div class="form-field">
    <label :for="id" class="form-label">{{ label }}</label>
    <input
      :id="id"
      v-model="model"
      type="date"
      class="form-control"
      :class="{ 'is-invalid': error }"
      :required="required"
      :max="max"
      :min="min"
      :aria-invalid="error ? true : undefined"
      :aria-describedby="error || hint ? `${id}-msg` : undefined"
    />
    <div v-if="error" :id="`${id}-msg`" class="invalid-feedback d-block">{{ error }}</div>
    <div v-else-if="hint" :id="`${id}-msg`" class="form-text">{{ hint }}</div>
  </div>
</template>
