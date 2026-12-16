<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- "Post to Marketplace": everything a salesperson types into Facebook's vehicle listing form, ready to copy,
     and the photos as JPEGs. Facebook has no API for Marketplace or personal profiles, so they post it themselves.
     With the DM Samurai Marketplace Helper extension (its own repo), "Send to extension" hands the car to it and it
     fills Facebook's form in; the person still checks it and clicks Publish. -->
<script setup lang="ts">
import { computed, ref } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatInt, formatMoney } from '../../format';
import { dealershipId } from '../../session';

interface Listing {
  title: string; description: string; price: string | null; mileage: number | null; year: number; make: string; model: string;
  bodyStyle: string; exteriorColor: string | null; interiorColor: string | null; fuel: string | null; transmission: string | null;
  cleanTitle: boolean; photos: string[];
}

const props = defineProps<{ unitId: string }>();
const MARKETPLACE = 'https://www.facebook.com/marketplace/create/vehicle';

const open = ref(false);
const listing = ref<Listing | null>(null);
const description = ref('');
const error = ref('');
const copied = ref('');

// the extension marks the page when it's installed and connected to this site (its dms.js)
const hasExtension = ref(false);
const extensionUrl = ref<string | null>(null);
const sending = ref(false);
const sent = ref('');

async function show() {
  error.value = '';
  sent.value = '';
  open.value = true;
  hasExtension.value = !!document.documentElement.dataset.dmsExtension;
  api<{ extensionUrl: string | null }>('/api/meta').then((m) => { extensionUrl.value = m.extensionUrl; }).catch(() => {});
  try {
    listing.value = await api<Listing>(`/api/inventory/${props.unitId}/marketplace`, { dealershipId: dealershipId.value });
    description.value = listing.value.description;
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'not_available'
      ? 'Only cars marked Available can be listed.' : "Couldn't load the listing. Try again.";
  }
}

// what to type in each of Facebook's fields: [label, shown, copied]
const fields = computed(() => {
  const l = listing.value;
  if (!l) return [];
  const rows: [string, string, string][] = [
    ['Vehicle type', 'Car/Truck', 'Car/Truck'],
    ['Year', String(l.year), String(l.year)],
    ['Make', l.make, l.make],
    ['Model', l.model, l.model],
    ['Mileage', formatInt(l.mileage), l.mileage == null ? '' : String(l.mileage)],
    ['Price', formatMoney(l.price, true), l.price?.replace(/\.00$/, '') ?? ''],
    ['Body style', l.bodyStyle, l.bodyStyle],
    ['Exterior color', l.exteriorColor ?? '', l.exteriorColor ?? ''],
    ['Interior color', l.interiorColor ?? '', l.interiorColor ?? ''],
    ['Clean title', l.cleanTitle ? 'Yes: tick "This vehicle has a clean title"' : 'No: leave it unticked', ''],
    ['Fuel type', l.fuel ?? '', l.fuel ?? ''],
    ['Transmission', l.transmission ?? '', l.transmission ?? ''],
  ];
  return rows.filter(([, shown]) => shown).map(([label, shown, value]) => ({ label, shown, value }));
});
const columns = [{ key: 'label', label: 'Facebook field' }, { key: 'shown', label: 'Enter' }, { key: 'value', label: '', align: 'end' as const }];

async function copy(key: string, text: string) {
  await navigator.clipboard.writeText(text);
  copied.value = key;
}

const q = () => `dealership=${encodeURIComponent(dealershipId.value)}`;
const thumb = (id: string) => `/api/photos/${id}/thumb?${q()}`;
const jpg = (id: string) => `/api/photos/${id}/jpg?${q()}`;

const toDataUrl = (blob: Blob) => new Promise<string>((resolve, reject) => {
  const r = new FileReader();
  r.onload = () => resolve(String(r.result));
  r.onerror = () => reject(r.error);
  r.readAsDataURL(blob);
});

/** Hands the car, photos included, to the extension on this page; it answers once it has stored it. */
async function sendToExtension() {
  const l = listing.value;
  if (!l) return;
  sending.value = true;
  sent.value = '';
  try {
    const photos = await Promise.all(l.photos.map(async (id) => {
      const res = await fetch(jpg(id), { credentials: 'same-origin' });
      if (!res.ok) throw new Error('photo');
      return toDataUrl(await res.blob());
    }));
    const fields = Object.fromEntries(fieldValues.value);
    const answer = new Promise<boolean>((resolve) => {
      const onMessage = (e: MessageEvent) => {
        if (e.source !== window || e.data?.type !== 'dms-marketplace-received') return;
        window.removeEventListener('message', onMessage);
        resolve(true);
      };
      window.addEventListener('message', onMessage);
      setTimeout(() => { window.removeEventListener('message', onMessage); resolve(false); }, 5000);
    });
    window.postMessage({ type: 'dms-marketplace-listing', listing: { title: l.title, fields, description: description.value, photos } }, location.origin);
    sent.value = (await answer)
      ? 'Sent. Open Marketplace and click "Fill the form" in the DM Samurai box.'
      : "The extension didn't answer. Reload this page, or reconnect this site in the extension.";
  } catch {
    sent.value = "Couldn't get the photos. Try again.";
  } finally {
    sending.value = false;
  }
}

// what the extension types into each Facebook field (Facebook's own wording, matched there)
const fieldValues = computed<[string, string | boolean][]>(() => {
  const l = listing.value;
  if (!l) return [];
  return [
    ['vehicleType', 'Car/Truck'], ['year', String(l.year)], ['make', l.make], ['model', l.model],
    ['mileage', l.mileage == null ? '' : String(l.mileage)], ['price', l.price?.replace(/\.00$/, '') ?? ''],
    ['bodyStyle', l.bodyStyle], ['exteriorColor', l.exteriorColor ?? ''], ['interiorColor', l.interiorColor ?? ''],
    ['fuel', l.fuel ?? ''], ['transmission', l.transmission ?? ''], ['cleanTitle', l.cleanTitle],
  ];
});

// one download per photo; the browser may ask once to allow several downloads
async function downloadAll() {
  for (const id of listing.value?.photos ?? []) {
    const a = document.createElement('a');
    a.href = jpg(id);
    a.download = '';
    a.click();
    await new Promise((r) => setTimeout(r, 400));
  }
}
</script>

<template>
  <DsButton size="sm" variant="outline" icon="facebook" @click="show">Post to Marketplace</DsButton>
  <DsModal v-model="open" title="Post to Facebook Marketplace" size="lg">
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <div v-else-if="listing" class="vstack gap-4">
      <div v-if="hasExtension" class="vstack gap-2">
        <div class="d-flex flex-wrap align-items-center gap-2">
          <DsButton icon="facebook" :loading="sending" @click="sendToExtension">Send to extension</DsButton>
          <span class="small fg-3">The Marketplace Helper extension fills Facebook's form in for you.</span>
        </div>
        <DsAlert v-if="sent" :theme="sent.startsWith('Sent') ? 'success' : 'warning'">{{ sent }}</DsAlert>
      </div>
      <DsAlert v-else-if="extensionUrl" theme="info">
        Fill Facebook's form in one click with the DM Samurai Marketplace Helper for Chrome or Edge:
        <a :href="extensionUrl" target="_blank" rel="noopener">get the extension</a>, unzip it, turn on Developer mode
        in chrome://extensions and click Load unpacked. Then open it here and click Connect this site.
      </DsAlert>

      <ol class="mb-0 vstack gap-1">
        <li>Download the photos.</li>
        <li>Open Marketplace, signed in to your own Facebook account, and start a vehicle listing.</li>
        <li>Copy each field below into Facebook's form, add the photos, and publish.</li>
      </ol>

      <div class="vstack gap-2">
        <div class="d-flex flex-wrap justify-content-between align-items-center gap-2">
          <strong>Photos ({{ listing.photos.length }})</strong>
          <DsButton v-if="listing.photos.length" size="sm" icon="download" @click="downloadAll">Download all</DsButton>
        </div>
        <p v-if="!listing.photos.length" class="fg-3 mb-0">No photos yet: add some on the car's page first. Marketplace needs at least one.</p>
        <div v-else class="mp-photos">
          <a v-for="(p, i) in listing.photos" :key="p" :href="jpg(p)" download :title="`Download photo ${i + 1}`">
            <img :src="thumb(p)" :alt="`Photo ${i + 1}`" loading="lazy" />
          </a>
        </div>
      </div>

      <DsTable :columns="columns" :rows="fields" row-key="label">
        <template #cell-label="{ row }"><span class="fg-3">{{ row.label }}</span></template>
        <template #cell-value="{ row }">
          <DsButton v-if="row.value" size="sm" variant="text" icon="copy" @click="copy(row.label, row.value)">{{ copied === row.label ? 'Copied' : 'Copy' }}</DsButton>
        </template>
      </DsTable>

      <div class="vstack gap-2">
        <DsInput v-model="description" label="Description" :rows="8" :maxlength="5000" hint="You can change it here before copying." />
        <div><DsButton size="sm" icon="copy" @click="copy('description', description)">{{ copied === 'description' ? 'Copied' : 'Copy description' }}</DsButton></div>
      </div>
    </div>
    <p v-else class="fg-3 mb-0">Loading…</p>
    <template #footer>
      <DsButton :href="MARKETPLACE" icon="facebook">Open Marketplace</DsButton>
      <DsButton variant="text" theme="secondary" @click="open = false">Close</DsButton>
    </template>
  </DsModal>
</template>

<style scoped>
.mp-photos { display: grid; grid-template-columns: repeat(auto-fill, minmax(7rem, 1fr)); gap: 0.5rem; }
.mp-photos img { width: 100%; aspect-ratio: 4 / 3; object-fit: cover; border-radius: var(--bs-border-radius); }
</style>
