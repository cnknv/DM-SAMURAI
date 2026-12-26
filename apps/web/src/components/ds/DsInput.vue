<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { useId } from 'vue';

const model = defineModel<string>({ default: '' });
defineProps<{
  label: string;
  type?: 'text' | 'email' | 'password' | 'datetime-local' | 'time';
  error?: string;
  hint?: string;
  autocomplete?: string;
  inputmode?: 'text' | 'numeric' | 'decimal' | 'email' | 'tel';
  placeholder?: string;
  required?: boolean;
  readonly?: boolean;
  maxlength?: number;
  rows?: number; // a multi-line textarea when set
  hideLabel?: boolean; // the label is for screen readers only (an input in a table row)
}>();
const id = useId();
</script>

<template>
  <div class="form-field">
    <label :for="id" class="form-label" :class="{ 'visually-hidden': hideLabel }">{{ label }}</label>
    <textarea
      v-if="rows"
      :id="id"
      v-model="model"
      class="form-control"
      :class="{ 'is-invalid': error }"
      :rows="rows"
      :required="required"
      :readonly="readonly"
      :maxlength="maxlength"
      :placeholder="placeholder"
      :aria-invalid="error ? true : undefined"
      :aria-describedby="error || hint ? `${id}-msg` : undefined"
    ></textarea>
    <input
      v-else
      :id="id"
      v-model="model"
      class="form-control"
      :class="{ 'is-invalid': error }"
      :type="type ?? 'text'"
      :autocomplete="autocomplete"
      :inputmode="inputmode"
      :required="required"
      :readonly="readonly"
      :maxlength="maxlength"
      :placeholder="placeholder"
      :aria-invalid="error ? true : undefined"
      :aria-describedby="error || hint ? `${id}-msg` : undefined"
    />
    <div v-if="error" :id="`${id}-msg`" class="invalid-feedback d-block">{{ error }}</div>
    <div v-else-if="hint" :id="`${id}-msg`" class="form-text">{{ hint }}</div>
  </div>
</template>
