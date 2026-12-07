<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Photos of one vehicle: upload (button or drag and drop; phones offer the camera), reorder, main photo, delete.
     Uploads go one file at a time, so a big batch from a phone shows progress and one bad file doesn't stop the rest. -->
<script setup lang="ts">
import { computed, ref, useTemplateRef, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import { dealershipId, myRoles } from '../../session';
import { photoUrl } from './inventory';

const props = defineProps<{ unitId: string; vehicle: string }>();
const emit = defineEmits<{ changed: [] }>();

interface Photo { id: string; width: number; height: number; sort_order: number }

const MAX = 60;
const canEdit = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'office', 'sales'].includes(r)));

const photos = ref<Photo[]>([]);
const error = ref('');
const notice = ref('');
const progress = ref<{ done: number; total: number } | null>(null);
const dragging = ref(false);
const busy = ref(false);
const input = useTemplateRef<HTMLInputElement>('input');

async function load() {
  error.value = '';
  try {
    photos.value = await api<Photo[]>(`/api/inventory/${props.unitId}/photos`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load photos.";
  }
}
watch(() => props.unitId, load, { immediate: true });

const UPLOAD_ERRORS: Record<string, string> = {
  not_an_image: "isn't a JPEG, PNG or WebP image",
  file_too_large: 'is over 20 MB',
  too_many_photos: `would go over ${MAX} photos`,
  not_allowed: "can't be added: your role can't change photos",
};

async function upload(list: FileList | File[]) {
  const all = [...list].filter((f) => f.type.startsWith('image/') || /\.(jpe?g|png|webp)$/i.test(f.name));
  if (!all.length) return;
  error.value = '';
  notice.value = '';
  const room = MAX - photos.value.length;
  const queue = all.slice(0, Math.max(0, room));
  const failed: string[] = all.length > room ? [`${all.length - room} more would go over ${MAX} photos`] : [];
  progress.value = { done: 0, total: queue.length };
  for (const file of queue) {
    const form = new FormData();
    form.append('photo', file);
    try {
      await api(`/api/inventory/${props.unitId}/photos`, { dealershipId: dealershipId.value, body: form });
    } catch (err) {
      const why = err instanceof ApiError ? UPLOAD_ERRORS[err.code] : undefined;
      failed.push(`${file.name} ${why ?? "couldn't be uploaded"}`);
    }
    progress.value = { done: progress.value.done + 1, total: queue.length };
  }
  progress.value = null;
  if (input.value) input.value.value = '';
  await load();
  emit('changed');
  if (failed.length) error.value = failed.join('. ') + '.';
  else notice.value = `${queue.length} ${queue.length === 1 ? 'photo' : 'photos'} added.`;
}

function onDrop(e: DragEvent) {
  dragging.value = false;
  if (canEdit.value && e.dataTransfer?.files.length) void upload(e.dataTransfer.files);
}

async function saveOrder(next: Photo[]) {
  const before = photos.value;
  photos.value = next; // show it at once; put it back if saving fails
  busy.value = true;
  try {
    await api(`/api/inventory/${props.unitId}/photos/order`, { dealershipId: dealershipId.value, body: { ids: next.map((p) => p.id) } });
    emit('changed');
  } catch {
    photos.value = before;
    error.value = "Couldn't save the new order. Reload and try again.";
  } finally {
    busy.value = false;
  }
}
function move(index: number, to: number) {
  const next = [...photos.value];
  const [p] = next.splice(index, 1);
  next.splice(to, 0, p!);
  void saveOrder(next);
}

async function remove(p: Photo, index: number) {
  if (!confirm(`Delete photo ${index + 1}? This can't be undone.`)) return;
  busy.value = true;
  try {
    await api(`/api/inventory/${props.unitId}/photos/${p.id}/delete`, { dealershipId: dealershipId.value, body: {} });
    photos.value = photos.value.filter((x) => x.id !== p.id);
    emit('changed');
  } catch {
    error.value = "Couldn't delete the photo.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <DsCard :title="`Photos (${photos.length})`">
    <div
      class="vstack gap-4"
      :class="{ 'drop-target': dragging }"
      @dragover.prevent="dragging = canEdit"
      @dragleave.self="dragging = false"
      @drop.prevent="onDrop"
    >
      <div v-if="canEdit" class="d-flex flex-wrap align-items-center gap-3">
        <DsButton variant="outline" theme="secondary" icon="upload" :loading="!!progress" :disabled="photos.length >= MAX" @click="input?.click()">
          Add photos
        </DsButton>
        <span class="small fg-3">
          <template v-if="progress">Uploading {{ progress.done + 1 }} of {{ progress.total }}…</template>
          <template v-else>Or drag them here. JPEG, PNG or WebP, up to {{ MAX }}. The first photo is the main one.</template>
        </span>
        <input
          ref="input"
          type="file"
          class="d-none"
          accept="image/jpeg,image/png,image/webp"
          multiple
          @change="upload(($event.target as HTMLInputElement).files ?? [])"
        />
      </div>

      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsAlert v-if="notice" theme="success">{{ notice }}</DsAlert>

      <p v-if="!photos.length" class="fg-3 mb-0">No photos yet.</p>
      <ol v-else class="photo-grid list-unstyled mb-0">
        <li v-for="(p, i) in photos" :key="p.id" class="photo">
          <a :href="photoUrl(p.id, 'large', dealershipId)" target="_blank" rel="noopener" class="d-block">
            <img
              :src="photoUrl(p.id, 'thumb', dealershipId)"
              :alt="`${vehicle}, photo ${i + 1}${i === 0 ? ' (main)' : ''}`"
              loading="lazy"
              width="480"
              height="360"
            />
          </a>
          <DsBadge v-if="i === 0" theme="primary" variant="subtle" class="main-badge">Main</DsBadge>
          <div v-if="canEdit" class="d-flex justify-content-between gap-1 mt-1">
            <div class="d-flex gap-1">
              <DsButton variant="text" theme="secondary" size="sm" :disabled="busy || i === 0" :aria-label="`Move photo ${i + 1} earlier`" @click="move(i, i - 1)">←</DsButton>
              <DsButton variant="text" theme="secondary" size="sm" :disabled="busy || i === photos.length - 1" :aria-label="`Move photo ${i + 1} later`" @click="move(i, i + 1)">→</DsButton>
            </div>
            <DsButton variant="text" theme="danger" size="sm" icon="delete" :disabled="busy" :aria-label="`Delete photo ${i + 1}`" @click="remove(p, i)">Delete</DsButton>
          </div>
        </li>
      </ol>
    </div>
  </DsCard>
</template>

<style scoped>
.photo-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(10rem, 1fr));
  gap: 1rem;
}
.photo {
  position: relative;
}
.photo img {
  display: block;
  width: 100%;
  height: auto;
  aspect-ratio: 4 / 3;
  object-fit: cover;
  background: var(--bs-bg-1);
}
.main-badge {
  position: absolute;
  top: 0.5rem;
  left: 0.5rem;
}
.drop-target {
  outline: 2px dashed var(--bs-border-color);
  outline-offset: 0.5rem;
}
</style>
