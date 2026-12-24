<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Bootstrap 6 Dialog (v5's "modal"), on a native <dialog>: focus trap, Escape and the backdrop come from Bootstrap.
     v-model opens and closes it; closing from inside (×, Escape, backdrop) sets it back to false. -->
<script setup lang="ts">
import Dialog from 'bootstrap/js/dist/dialog.js'; // importing it also registers the data-bs-dismiss="dialog" handlers
import { onBeforeUnmount, onMounted, useId, useTemplateRef, watch } from 'vue';

const open = defineModel<boolean>({ default: false });
defineProps<{ title: string; size?: 'sm' | 'lg' | 'xl' | '2xl' }>();

const el = useTemplateRef<HTMLDialogElement>('el');
const titleId = useId();
const onHidden = () => { open.value = false; };

onMounted(() => {
  el.value!.addEventListener('hidden.bs.dialog', onHidden);
  if (open.value) void Dialog.getOrCreateInstance(el.value!).show();
});
watch(open, (v) => {
  if (!el.value) return;
  const d = Dialog.getOrCreateInstance(el.value);
  void (v ? d.show() : d.hide());
});
onBeforeUnmount(() => {
  el.value?.removeEventListener('hidden.bs.dialog', onHidden);
  if (el.value) Dialog.getInstance(el.value)?.dispose();
});
</script>

<template>
  <!-- scrollable: a tall form scrolls inside; the header and footer buttons stay on screen -->
  <dialog ref="el" class="dialog dialog-scrollable" :class="size && `dialog-${size}`" :aria-labelledby="titleId">
    <div class="dialog-header">
      <h2 :id="titleId" class="dialog-title">{{ title }}</h2>
      <button type="button" class="btn-close" data-bs-dismiss="dialog" aria-label="Close"></button>
    </div>
    <div class="dialog-body"><slot /></div>
    <div v-if="$slots.footer" class="dialog-footer"><slot name="footer" /></div>
  </dialog>
</template>
