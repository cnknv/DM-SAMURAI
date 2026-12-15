<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- A PDF from our API in a dialog. The server sends X-Frame-Options: DENY, so the PDF is fetched and shown from a blob: URL.
     Call open(url, title) through a template ref. -->
<script setup lang="ts">
import { reactive, watch } from 'vue';
import DsAlert from './ds/DsAlert.vue';
import DsButton from './ds/DsButton.vue';
import DsModal from './ds/DsModal.vue';

const preview = reactive({ open: false, title: '', src: '', url: '', error: '' });

async function open(src: string, title: string) {
  Object.assign(preview, { open: true, title, src, url: '', error: '' });
  try {
    const res = await fetch(src);
    if (!res.ok) throw new Error(String(res.status));
    const url = URL.createObjectURL(await res.blob());
    if (preview.src === src && preview.open) preview.url = url;
    else URL.revokeObjectURL(url); // closed or switched while it loaded
  } catch {
    if (preview.src === src) preview.error = "The document couldn't be made. Try again.";
  }
}
watch(() => preview.open, (o) => {
  if (o || !preview.url) return;
  URL.revokeObjectURL(preview.url);
  preview.url = '';
});
defineExpose({ open });
</script>

<template>
  <DsModal v-model="preview.open" :title="preview.title" size="xl">
    <DsAlert v-if="preview.error">{{ preview.error }}</DsAlert>
    <iframe v-else-if="preview.url" :src="preview.url" :title="preview.title" class="pdf-frame"></iframe>
    <p v-else class="fg-3 mb-0">Making the PDF…</p>
    <template #footer>
      <DsButton variant="outline" :href="preview.src">Open in a new tab</DsButton>
      <DsButton variant="outline" @click="preview.open = false">Close</DsButton>
    </template>
  </DsModal>
</template>

<style scoped>
.pdf-frame {
  display: block;
  width: 100%;
  height: 75vh;
  border: 0;
}
</style>
