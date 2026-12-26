<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Pages for the dealership's customers (booking, their appointment link): the rooftop's name, not DM Samurai's. -->
<script setup lang="ts">
defineProps<{ name?: string; phone?: string | null; address?: string | null }>();
</script>

<template>
  <div class="min-vh-100 d-flex flex-column">
    <header class="border-bottom px-4 py-3">
      <div class="mx-auto" style="max-width: 40rem">
        <div class="h4 mb-0">{{ name || '\u00a0' }}</div>
        <div v-if="phone || address" class="small fg-3">{{ [address, phone].filter(Boolean).join(' · ') }}</div>
      </div>
    </header>
    <main class="flex-grow-1 px-4 py-6">
      <div class="mx-auto" style="max-width: 40rem"><slot /></div>
    </main>
  </div>
</template>
