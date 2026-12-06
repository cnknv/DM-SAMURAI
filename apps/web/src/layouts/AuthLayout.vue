<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Signed-out screens: the design system's login.html split layout. -->
<script setup lang="ts">
import ThemeToggle from '../components/ThemeToggle.vue';
import { logoLockup, logoMark } from '../logos';

withDefaults(defineProps<{ width?: string }>(), { width: '380px' });
</script>

<template>
  <div class="min-vh-100 d-grid auth-grid">
    <div class="bg-split d-none lg:d-flex flex-column justify-content-between p-12" data-bs-theme="dark">
      <img :src="logoLockup" alt="DM Samurai" style="width: 320px; max-width: 100%" />
      <div>
        <div class="display-lean" style="font-size: 4rem; line-height: 0.95">Command<br />every deal.</div>
        <p class="mt-4 mb-0" style="max-width: 40ch; color: var(--dms-blush)">
          Inventory, desking, F&amp;I, service and accounting — the whole dealership, under one command.
        </p>
      </div>
    </div>
    <main class="d-flex flex-column align-items-center justify-content-center p-8 gap-6">
      <div class="w-100" :style="{ maxWidth: width }">
        <img :src="logoMark" alt="DM Samurai" class="lg:d-none mb-6" style="width: 72px" />
        <slot />
      </div>
      <ThemeToggle variant="link" class="p-0 small" />
    </main>
  </div>
</template>

<style scoped>
.auth-grid { grid-template-columns: minmax(0, 1fr); }
@media (min-width: 992px) {
  .auth-grid { grid-template-columns: minmax(0, 1.1fr) minmax(0, 1fr); }
}
</style>
