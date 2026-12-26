<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Money input. The value stays a string ('16995.00'), never a JS number (CLAUDE.md rule 1).
     Accepts "$16,995" as typed and hands back "16995"; anything else shows an error. -->
<script setup lang="ts">
import { computed, useId } from 'vue';

const model = defineModel<string>({ default: '' });
const props = defineProps<{ label: string; error?: string; hint?: string; required?: boolean; hideLabel?: boolean }>();
const id = useId();

const clean = (v: string) => v.replace(/[$,\s]/g, '');
const valid = computed(() => model.value === '' || /^\d{1,9}(\.\d{1,2})?$/.test(clean(model.value)));
const message = computed(() => props.error || (valid.value ? '' : 'Enter an amount like 16995 or 16995.50'));
function tidy() {
  if (valid.value) model.value = clean(model.value);
}
</script>

<template>
  <div class="form-field">
    <label :for="id" class="form-label" :class="{ 'visually-hidden': hideLabel }">{{ label }}</label>
    <input
      :id="id"
      v-model="model"
      class="form-control"
      :class="{ 'is-invalid': message }"
      inputmode="decimal"
      autocomplete="off"
      placeholder="$0.00"
      :required="required"
      :aria-invalid="message ? true : undefined"
      :aria-describedby="message || hint ? `${id}-msg` : undefined"
      @blur="tidy"
    />
    <div v-if="message" :id="`${id}-msg`" class="invalid-feedback d-block">{{ message }}</div>
    <div v-else-if="hint" :id="`${id}-msg`" class="form-text">{{ hint }}</div>
  </div>
</template>
