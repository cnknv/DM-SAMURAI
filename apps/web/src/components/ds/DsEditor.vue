<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Rich text for the rooftop's paperwork wording. The toolbar offers only what the server keeps and the PDFs print:
     paragraphs, two heading sizes, bold, italic and lists. Follows the app's light/dark theme. -->
<script setup lang="ts">
import type { Editor } from 'tinymce';
import { onBeforeUnmount, onMounted, ref, useId, useTemplateRef, watch } from 'vue';
import { theme } from '../../theme';

const model = defineModel<string>({ required: true });
const props = defineProps<{ label: string; height?: number }>();
const id = useId();
const area = useTemplateRef<HTMLTextAreaElement>('area');
const failed = ref(false);
let editor: Editor | undefined;

async function start() {
  editor?.remove();
  editor = undefined;
  const { default: tinymce } = await import('./tinymce');
  if (!area.value) return; // left the page while it loaded
  const [e] = await tinymce.init({
    target: area.value,
    license_key: 'gpl',
    promotion: false,
    branding: false,
    menubar: false,
    statusbar: false,
    skin: theme.value === 'dark' ? 'oxide-dark' : 'oxide',
    content_css: theme.value === 'dark' ? 'dark' : 'default',
    plugins: 'lists',
    toolbar: 'undo redo | blocks | bold italic | bullist numlist',
    block_formats: 'Paragraph=p; Heading=h2; Subheading=h3',
    valid_elements: 'p,h2,h3,strong/b,em/i,ul,ol,li,br',
    entity_encoding: 'raw',
    height: props.height ?? 420,
    iframe_aria_text: props.label,
    setup: (ed) => {
      ed.on('init', () => ed.setContent(model.value));
      ed.on('input change undo redo ExecCommand', () => { model.value = ed.getContent(); });
    },
  }).catch(() => [undefined]);
  editor = e;
  failed.value = !e;
}

onMounted(start);
watch(theme, start); // the skin is chosen at init
// a new value from outside (another tab loaded, saved and cleaned by the server)
watch(model, (v) => { if (editor && v !== editor.getContent()) editor.setContent(v); });
onBeforeUnmount(() => editor?.remove());
</script>

<template>
  <div>
    <label :for="id" class="form-label">{{ label }}</label>
    <textarea :id="id" ref="area" class="form-control" rows="12" :value="model" @input="model = ($event.target as HTMLTextAreaElement).value"></textarea>
    <p v-if="failed" class="small fg-3 mt-1 mb-0">The editor couldn't load: this is plain HTML.</p>
  </div>
</template>
