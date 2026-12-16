<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Integrations → Facebook: the rooftop's vehicle catalog feed for Meta Commerce Manager (automotive inventory ads).
     Meta fetches the feed link itself on a schedule; nothing here signs in to Facebook. -->
<script setup lang="ts">
import { reactive, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsIcon from '../../components/ds/DsIcon.vue';
import DsInput from '../../components/ds/DsInput.vue';
import { dealershipId } from '../../session';

interface Feed {
  enabled: boolean; latitude: string; longitude: string; listingUrl: string; footer: string; feedUrl: string | null;
  listed: number; skipped: { id: string; stockNumber: string; name: string; reason: string }[]; missingAddress: boolean;
}

const data = ref<Feed | null>(null);
const form = reactive({ enabled: false, latitude: '', longitude: '', listingUrl: '', footer: '', busy: false, error: '', saved: false, errors: {} as Record<string, string> });
const copied = ref(false);
const loadError = ref('');

async function load() {
  loadError.value = '';
  try {
    data.value = await api<Feed>('/api/admin/integrations/facebook', { dealershipId: dealershipId.value });
    const { enabled, latitude, longitude, listingUrl, footer } = data.value;
    Object.assign(form, { enabled, latitude, longitude, listingUrl, footer, errors: {}, error: '' });
  } catch {
    loadError.value = "Couldn't load the Facebook settings.";
  }
}
watch(dealershipId, load, { immediate: true });

async function save() {
  Object.assign(form, { busy: true, error: '', saved: false, errors: {} });
  try {
    const { enabled, latitude, longitude, listingUrl, footer } = form;
    await api('/api/admin/integrations/facebook', { dealershipId: dealershipId.value, body: { enabled, latitude, longitude, listingUrl, footer } });
    await load();
    form.saved = true;
  } catch (err) {
    if (err instanceof ApiError && err.issues.length) form.errors = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
    form.error = 'Check the highlighted fields.';
  } finally {
    form.busy = false;
  }
}

async function newLink() {
  await api('/api/admin/integrations/facebook/new-link', { dealershipId: dealershipId.value, body: {} });
  copied.value = false;
  await load();
}

async function copy() {
  if (!data.value?.feedUrl) return;
  await navigator.clipboard.writeText(data.value.feedUrl);
  copied.value = true;
}
</script>

<template>
  <DsCard>
    <DsAlert v-if="loadError">{{ loadError }}</DsAlert>
    <form v-else-if="data" class="vstack gap-4" @submit.prevent="save">
      <div class="d-flex flex-wrap justify-content-between align-items-center gap-2">
        <h2 class="h4 mb-0 d-flex align-items-center gap-2"><DsIcon name="facebook" />Facebook vehicle catalog</h2>
        <DsBadge v-if="data.enabled" theme="success">On: {{ data.listed }} {{ data.listed === 1 ? 'car' : 'cars' }} in the feed</DsBadge>
        <DsBadge v-else variant="outline">Off</DsBadge>
      </div>
      <p class="fg-3 mb-0">
        A list of your cars for sale that Facebook reads every day, so sold cars drop off and price changes show up on their own.
        Facebook uses it for automotive inventory ads (paid), which show your cars to people shopping for one, Marketplace browsers included.
        Facebook doesn't let any app post to Marketplace or to someone's profile: to list a car there yourself, use
        <strong>Post to Marketplace</strong> on the car's page.
      </p>

      <DsCheckbox v-model="form.enabled" label="Publish the feed" hint="Off: the link stops working and Facebook's copy stops updating." />
      <div class="grid gap-4 md:grid-cols-2">
        <DsInput v-model="form.latitude" label="Lot latitude" inputmode="decimal" placeholder="30.267153" :error="form.errors.latitude"
          hint="Facebook needs your lot's location. In Google Maps, right-click your lot: the first number." />
        <DsInput v-model="form.longitude" label="Lot longitude" inputmode="decimal" placeholder="-97.743057" :error="form.errors.longitude"
          hint="The second number." />
      </div>
      <DsInput v-model="form.listingUrl" label="Your website's car page (optional)" placeholder="https://yourdealership.com/inventory/{vin}"
        :error="form.errors.listingUrl" :maxlength="500"
        hint="Where an ad links to. {vin} and {stock} are filled in for each car. Empty: a simple page for the car, made from this feed." />
      <DsInput v-model="form.footer" label="Closing words on every listing (optional)" :rows="3" :maxlength="1000"
        placeholder="Financing available. Call or stop by: open Monday to Saturday." :error="form.errors.footer"
        hint="No links and no ALL CAPS: Facebook rejects those." />

      <DsAlert v-if="data!.missingAddress" theme="warning">
        Facebook needs your city and state: add them under Rooftop first.
      </DsAlert>
      <DsAlert v-if="form.error">{{ form.error }}</DsAlert>
      <DsAlert v-if="form.saved" theme="success">Saved.</DsAlert>
      <div><DsButton type="submit" :loading="form.busy">Save</DsButton></div>

      <template v-if="data!.enabled && data!.feedUrl">
        <hr class="my-0" />
        <div class="vstack gap-2">
          <DsInput :model-value="data!.feedUrl" label="Feed link" readonly
            hint="Anyone with this link can see the cars, prices and photos in it (what you advertise anyway). Don't post it publicly." />
          <div class="d-flex flex-wrap gap-2">
            <DsButton size="sm" icon="copy" @click="copy">{{ copied ? 'Copied' : 'Copy link' }}</DsButton>
            <DsButton size="sm" variant="outline" theme="secondary" :href="data!.feedUrl">Open the feed</DsButton>
            <DsButton size="sm" variant="text" theme="secondary" @click="newLink">Make a new link</DsButton>
          </div>
        </div>
        <ol class="small mb-0 vstack gap-1">
          <li>In Meta Commerce Manager, create a catalog of type <strong>Vehicles</strong> (or open the one you have).</li>
          <li>Go to <strong>Catalog → Data sources → Add items → Data feed</strong>, choose <strong>Scheduled feed</strong> and paste the link.</li>
          <li>Set it to update <strong>daily</strong> and to <strong>replace</strong> the catalog, so sold cars are removed.</li>
        </ol>
        <div v-if="data?.skipped.length" class="vstack gap-1">
          <div class="fw-semibold">Not in the feed yet ({{ data?.skipped.length }})</div>
          <ul class="small mb-0">
            <li v-for="s in data?.skipped ?? []" :key="s.id">
              <RouterLink :to="{ name: 'inventory-unit', params: { id: s.id } }">#{{ s.stockNumber }} {{ s.name }}</RouterLink>: {{ s.reason }}
            </li>
          </ul>
        </div>
      </template>
    </form>
  </DsCard>
</template>
