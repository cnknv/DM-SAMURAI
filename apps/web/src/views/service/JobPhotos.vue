<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Up to 5 photos of what was found (cause) or what was done (correction) on one job. Optional.
     Uploads go one file at a time; phones offer the camera. A job needs saving once before it can take photos. -->
<script setup lang="ts">
import { ref, useTemplateRef } from 'vue';
import { api, ApiError } from '../../api';
import DsButton from '../../components/ds/DsButton.vue';
import { dealershipId } from '../../session';
import type { RoDetail } from './service';

const props = defineProps<{ roId: string; jobId?: string; kind: 'cause' | 'correction'; ids: string[]; canEdit: boolean }>();
const emit = defineEmits<{ changed: [RoDetail] }>();

const MAX = 5;
const label = props.kind === 'cause' ? 'what was found' : 'what was done';
const busy = ref(false);
const error = ref('');
const input = useTemplateRef<HTMLInputElement>('input');
const url = (id: string, size: 'large' | 'thumb') => `/api/service/photos/${id}/${size}?dealership=${encodeURIComponent(dealershipId.value)}`;

const WHY: Record<string, string> = {
  not_an_image: "isn't a JPEG, PNG or WebP image", file_too_large: 'is over 20 MB', too_many_photos: `would go over ${MAX} photos`,
  ro_locked: "can't be added: the RO is invoiced", not_allowed: "can't be added: your role can't do that",
};

async function upload(list: FileList | null) {
  const queue = [...(list ?? [])].slice(0, MAX - props.ids.length);
  if (!queue.length || !props.jobId) return;
  busy.value = true;
  error.value = '';
  const failed: string[] = (list?.length ?? 0) > queue.length ? [`only ${MAX} photos fit`] : [];
  for (const file of queue) {
    const form = new FormData();
    form.append('photo', file);
    try {
      emit('changed', await api<RoDetail>(`/api/service/ros/${props.roId}/jobs/${props.jobId}/photos/${props.kind}`, { dealershipId: dealershipId.value, body: form }));
    } catch (err) {
      failed.push(`${file.name} ${(err instanceof ApiError && WHY[err.code]) || "couldn't be uploaded"}`);
    }
  }
  busy.value = false;
  if (input.value) input.value.value = '';
  if (failed.length) error.value = failed.join('. ') + '.';
}

async function remove(id: string, i: number) {
  if (!confirm(`Delete photo ${i + 1} of ${label}?`)) return;
  busy.value = true;
  error.value = '';
  try {
    emit('changed', await api<RoDetail>(`/api/service/ros/${props.roId}/photos/${id}/delete`, { dealershipId: dealershipId.value, body: {} }));
  } catch {
    error.value = "Couldn't delete the photo.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <div v-if="ids.length || canEdit" class="mt-2">
    <ul v-if="ids.length" class="job-photos list-unstyled mb-2">
      <li v-for="(id, i) in ids" :key="id">
        <a :href="url(id, 'large')" target="_blank" rel="noopener"><img :src="url(id, 'thumb')" :alt="`Photo ${i + 1} of ${label}`" loading="lazy" width="480" height="360" /></a>
        <DsButton v-if="canEdit" variant="text" theme="danger" size="sm" icon="delete" :disabled="busy" :aria-label="`Delete photo ${i + 1} of ${label}`" @click="remove(id, i)" />
      </li>
    </ul>
    <template v-if="canEdit">
      <DsButton v-if="jobId" variant="outline" theme="secondary" size="sm" icon="upload" :loading="busy" :disabled="ids.length >= MAX" @click="input?.click()">
        Photos ({{ ids.length }}/{{ MAX }})
      </DsButton>
      <span v-else class="small fg-3">Save the RO to add photos of {{ label }}.</span>
      <input ref="input" type="file" class="d-none" accept="image/jpeg,image/png,image/webp" multiple @change="upload(($event.target as HTMLInputElement).files)" />
      <div v-if="error" class="small fg-danger mt-1" role="alert">{{ error }}</div>
    </template>
  </div>
</template>

<style scoped>
.job-photos {
  display: flex;
  flex-wrap: wrap;
  gap: 0.5rem;
}
.job-photos li {
  display: flex;
  align-items: flex-start;
}
.job-photos img {
  display: block;
  width: 6rem;
  height: auto;
  aspect-ratio: 4 / 3;
  object-fit: cover;
  border-radius: var(--bs-border-radius);
  background: var(--bs-bg-1);
}
</style>
