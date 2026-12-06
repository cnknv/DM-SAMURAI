<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Design system: `btn-solid theme-primary` once per screen; `btn-outline theme-danger` for destructive actions. -->
<script setup lang="ts">
withDefaults(
  defineProps<{
    variant?: 'solid' | 'outline' | 'subtle' | 'text' | 'link';
    theme?: 'primary' | 'accent' | 'steel' | 'secondary' | 'danger';
    size?: 'sm' | 'lg';
    type?: 'button' | 'submit';
    loading?: boolean;
    disabled?: boolean;
  }>(),
  { variant: 'solid', theme: 'primary', type: 'button' },
);
</script>

<template>
  <button
    :type="type"
    :class="[variant === 'link' ? 'btn-link' : [`btn-${variant}`, `theme-${theme}`], size && `btn-${size}`]"
    :disabled="disabled || loading"
    :aria-busy="loading || undefined"
  >
    <span v-if="loading" class="spinner-border spinner-sm me-2" aria-hidden="true"></span>
    <slot />
  </button>
</template>
