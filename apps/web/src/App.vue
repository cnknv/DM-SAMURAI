<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { onMounted, ref } from 'vue';

// AGPL §13: link to the source of the version running on this server
const sourceUrl = ref<string>();
onMounted(async () => {
  const res = await fetch('/api/meta');
  if (res.ok) sourceUrl.value = ((await res.json()) as { sourceUrl: string }).sourceUrl;
});
</script>

<template>
  <div class="d-flex flex-column min-vh-100">
    <main class="flex-grow-1 container py-5">
      <h1 class="font-display">DM Samurai</h1>
      <p>Early development — nothing to see here yet.</p>
    </main>
    <footer class="container py-3 small">
      <a v-if="sourceUrl" :href="sourceUrl">Source code</a>
    </footer>
  </div>
</template>
