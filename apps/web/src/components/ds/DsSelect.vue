<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { useId } from 'vue';

const model = defineModel<string>({ default: '' });
/** options: value → label */
defineProps<{ label: string; options: Readonly<Record<string, string>>; error?: string; hint?: string; placeholder?: string; required?: boolean; hideLabel?: boolean }>();
const id = useId();
</script>

<template>
  <div class="form-field">
    <label :for="id" class="form-label" :class="{ 'visually-hidden': hideLabel }">{{ label }}</label>
    <!-- Bootstrap 6: selects use .form-control (no .form-select) -->
    <select
      :id="id"
      v-model="model"
      class="form-control"
      :class="{ 'is-invalid': error }"
      :required="required"
      :aria-invalid="error ? true : undefined"
      :aria-describedby="error || hint ? `${id}-msg` : undefined"
    >
      <option v-if="placeholder" value="" disabled>{{ placeholder }}</option>
      <option v-for="(text, value) in options" :key="value" :value="value">{{ text }}</option>
    </select>
    <div v-if="error" :id="`${id}-msg`" class="invalid-feedback d-block">{{ error }}</div>
    <div v-else-if="hint" :id="`${id}-msg`" class="form-text">{{ hint }}</div>
  </div>
</template>
