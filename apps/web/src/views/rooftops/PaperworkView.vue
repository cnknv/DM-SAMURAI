<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Paperwork (owners and dealer admins): the logo on the rooftop's documents, its own wording for the bill of sale and privacy notice,
     and its own documents (printed from a deal, with {{fields}} filled in). -->
<script setup lang="ts">
import { computed, reactive, ref, useTemplateRef, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsEditor from '../../components/ds/DsEditor.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';

type Kind = 'sale_terms' | 'return_policy' | 'privacy_notice' | 'loan_terms';
const KINDS: Record<Kind, string> = { sale_terms: 'Terms of sale', return_policy: 'Return policy', privacy_notice: 'Privacy notice', loan_terms: 'Loan contract terms' };
const WHERE: Record<Kind, string> = {
  sale_terms: 'Printed on the bill of sale, under the price. Leave it empty to print none.',
  return_policy: 'Printed on the bill of sale after the terms of sale. Leave it empty if you take no returns and say so in the terms.',
  privacy_notice: 'Its own page in the deal packet (the GLBA notice a dealer that arranges financing gives each buyer). Leave it empty to leave the page out.',
  loan_terms: "The rest of your buy-here-pay-here installment contract, after the federal disclosures: default, repossession, insurance, arbitration, and any notices your state requires. Have your attorney review it.",
};

const texts = reactive<Record<Kind, string>>({ sale_terms: '', return_policy: '', privacy_notice: '', loan_terms: '' });
const saved = reactive<Record<Kind, string>>({ sale_terms: '', return_policy: '', privacy_notice: '', loan_terms: '' });
const tab = ref<Kind>('sale_terms');
const logoUpdatedAt = ref<string | null>(null);
const loaded = ref(false);
const error = ref('');
const notice = ref('');
const busy = ref(false);
const logoBusy = ref(false);
const logoError = ref('');
const input = useTemplateRef<HTMLInputElement>('input');

interface Doc { id?: string; title: string; html: string; inPacket: boolean; signatures: boolean }
const documents = ref<Doc[]>([]);
const fields = ref<Record<string, string>>({});
const draft = ref<Doc | null>(null);
const docBusy = ref(false);
const fieldTag = (f: string) => `{{${f}}}`; // built here: a literal {{ in the template would start an interpolation
const docError = ref('');
const docNotice = ref('');

function editDoc(d?: Doc) {
  draft.value = d ? { ...d } : { title: '', html: '', inPacket: false, signatures: true };
  docError.value = '';
  docNotice.value = '';
}

const DOC_ERRORS: Record<string, string> = {
  empty: 'Write something first: the document is empty.',
  too_long: 'That is too long to print. Shorten it and try again.',
};

async function saveDoc() {
  const d = draft.value!;
  docBusy.value = true;
  docError.value = '';
  docNotice.value = '';
  try {
    const r = await api<Doc & { id: string }>('/api/admin/rooftop/documents', { dealershipId: dealershipId.value, body: d });
    documents.value = [...documents.value.filter((x) => x.id !== r.id), r].sort((a, b) => a.title.localeCompare(b.title));
    draft.value = { ...r };
    docNotice.value = `${r.title} saved.`;
  } catch (err) {
    const e = err instanceof ApiError ? err : null;
    docError.value = e?.code === 'unknown_field' ? `{{${String((e.body as { field?: string })?.field ?? '')}}} isn't a field this document can use. Pick one from the list below.`
      : e?.code === 'invalid_input' ? 'Give the document a title (up to 100 characters).'
      : (e && DOC_ERRORS[e.code]) || 'Saving failed. Try again.';
  } finally {
    docBusy.value = false;
  }
}

async function deleteDoc() {
  const d = draft.value!;
  if (!d.id || !confirm(`Delete "${d.title}"? It won't be printable any more.`)) return;
  docBusy.value = true;
  try {
    await api(`/api/admin/rooftop/documents/${d.id}/delete`, { dealershipId: dealershipId.value, body: {} });
    documents.value = documents.value.filter((x) => x.id !== d.id);
    draft.value = null;
  } catch {
    docError.value = "The document couldn't be deleted.";
  } finally {
    docBusy.value = false;
  }
}

const dirty = computed(() => texts[tab.value] !== saved[tab.value]);
const logoUrl = computed(() => logoUpdatedAt.value
  && `/api/admin/rooftop/logo?dealership=${encodeURIComponent(dealershipId.value ?? '')}&v=${encodeURIComponent(logoUpdatedAt.value)}`);

async function load() {
  loaded.value = false;
  error.value = '';
  try {
    const r = await api<{ logoUpdatedAt: string | null; texts: Record<Kind, string>; documents: Doc[]; fields: Record<string, string> }>(
      '/api/admin/rooftop/paperwork', { dealershipId: dealershipId.value });
    logoUpdatedAt.value = r.logoUpdatedAt;
    documents.value = r.documents;
    fields.value = r.fields;
    draft.value = null;
    Object.assign(texts, r.texts);
    Object.assign(saved, r.texts);
    loaded.value = true;
  } catch {
    error.value = "Couldn't load the paperwork settings.";
  }
}
watch(dealershipId, load, { immediate: true });
watch(tab, () => { notice.value = ''; error.value = ''; });

async function save() {
  const kind = tab.value;
  busy.value = true;
  error.value = '';
  notice.value = '';
  try {
    const r = await api<{ html: string }>(`/api/admin/rooftop/paperwork/${kind}`, { dealershipId: dealershipId.value, body: { html: texts[kind] } });
    texts[kind] = r.html; // what the server kept (anything the PDFs can't print is removed)
    saved[kind] = r.html;
    notice.value = r.html ? `${KINDS[kind]} saved.` : `${KINDS[kind]} cleared: it won't be printed.`;
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'too_long' ? 'That is too long to print. Shorten it and try again.' : 'Saving failed. Try again.';
  } finally {
    busy.value = false;
  }
}

const LOGO_ERRORS: Record<string, string> = {
  not_an_image: "That isn't a JPEG, PNG or WebP image.",
  file_too_large: 'That file is over 5 MB.',
};

async function uploadLogo(e: Event) {
  const file = (e.target as HTMLInputElement).files?.[0];
  if (!file) return;
  logoBusy.value = true;
  logoError.value = '';
  const form = new FormData();
  form.append('logo', file);
  try {
    const r = await api<{ logoUpdatedAt: string }>('/api/admin/rooftop/logo', { dealershipId: dealershipId.value, body: form });
    logoUpdatedAt.value = r.logoUpdatedAt;
  } catch (err) {
    logoError.value = (err instanceof ApiError && LOGO_ERRORS[err.code]) || "The logo couldn't be uploaded.";
  } finally {
    logoBusy.value = false;
    if (input.value) input.value.value = '';
  }
}

async function removeLogo() {
  if (!confirm('Remove the logo? Documents will show the rooftop name only.')) return;
  logoBusy.value = true;
  logoError.value = '';
  try {
    await api('/api/admin/rooftop/logo/delete', { dealershipId: dealershipId.value, body: {} });
    logoUpdatedAt.value = null;
  } catch {
    logoError.value = "The logo couldn't be removed.";
  } finally {
    logoBusy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <h1 class="h2 mb-6">Paperwork</h1>
    <DsAlert v-if="error && !loaded">{{ error }}</DsAlert>

    <div v-else-if="loaded" class="vstack gap-4" style="max-width: 56rem">
      <DsCard title="Logo">
        <div class="vstack gap-3">
          <p class="small fg-3 mb-0">Printed at the top of the bill of sale and the privacy notice, beside the rooftop's name and address.
            A wide logo on a white or clear background prints best.</p>
          <div v-if="logoUrl" class="logo-preview"><img :src="logoUrl" alt="Current logo" /></div>
          <p v-else class="mb-0 fg-3">No logo yet.</p>
          <input ref="input" type="file" accept="image/jpeg,image/png,image/webp" class="d-none" @change="uploadLogo" />
          <div class="d-flex gap-2">
            <DsButton variant="outline" icon="upload" :loading="logoBusy" @click="input?.click()">{{ logoUrl ? 'Replace logo' : 'Upload logo' }}</DsButton>
            <DsButton v-if="logoUrl" variant="outline" theme="danger" :disabled="logoBusy" @click="removeLogo">Remove</DsButton>
          </div>
          <DsAlert v-if="logoError">{{ logoError }}</DsAlert>
        </div>
      </DsCard>

      <DsCard title="Wording">
        <DsTabs v-model="tab" :tabs="KINDS" label="Documents">
          <form class="vstack gap-3" @submit.prevent="save">
            <p class="small fg-3 mb-0">{{ WHERE[tab] }}</p>
            <DsEditor :key="tab" v-model="texts[tab]" :label="KINDS[tab]" />
            <DsAlert v-if="error">{{ error }}</DsAlert>
            <DsAlert v-if="notice" theme="success">{{ notice }}</DsAlert>
            <div><DsButton type="submit" :loading="busy" :disabled="!dirty">Save {{ KINDS[tab].toLowerCase() }}</DsButton></div>
          </form>
        </DsTabs>
      </DsCard>

      <DsCard title="Your documents">
        <div class="vstack gap-3">
          <p class="small fg-3 mb-0">Documents of your own (a We-owe, an arbitration agreement, an as-is acknowledgment…), printed from any deal
            with your logo on top. Fields like <code v-pre>{{buyer.name}}</code> are filled in from the deal.</p>
          <ul v-if="documents.length" class="list-unstyled vstack gap-2 mb-0">
            <li v-for="d in documents" :key="d.id" class="d-flex align-items-center gap-2">
              <span class="flex-grow-1">{{ d.title }}<span v-if="d.inPacket" class="small fg-3"> · in the deal packet</span></span>
              <DsButton variant="outline" size="sm" @click="editDoc(d)">Edit</DsButton>
            </li>
          </ul>
          <p v-else class="mb-0 fg-3">None yet.</p>
          <div v-if="!draft"><DsButton variant="outline" icon="add" @click="editDoc()">New document</DsButton></div>

          <form v-else class="vstack gap-3 border-top pt-3" @submit.prevent="saveDoc">
            <DsInput v-model="draft.title" label="Title" :maxlength="100" required hint="Printed at the top, e.g. WE OWE" />
            <DsEditor :key="draft.id ?? 'new'" v-model="draft.html" label="Text" />
            <details class="small">
              <summary>Fields you can use</summary>
              <dl class="field-list mt-2 mb-0">
                <template v-for="(label, f) in fields" :key="f">
                  <dt><code>{{ fieldTag(f) }}</code></dt><dd class="fg-3">{{ label }}</dd>
                </template>
              </dl>
            </details>
            <DsCheckbox v-model="draft.inPacket" label="Print it in the deal packet" hint="After the bill of sale, Buyers Guide and privacy notice." />
            <DsCheckbox v-model="draft.signatures" label="Signature lines" hint="Buyer and dealer, with dates, at the end." />
            <DsAlert v-if="docError">{{ docError }}</DsAlert>
            <DsAlert v-if="docNotice" theme="success">{{ docNotice }}</DsAlert>
            <div class="d-flex gap-2">
              <DsButton type="submit" :loading="docBusy">Save document</DsButton>
              <DsButton variant="outline" :disabled="docBusy" @click="draft = null">Close</DsButton>
              <DsButton v-if="draft.id" variant="outline" theme="danger" class="ms-auto" :disabled="docBusy" @click="deleteDoc">Delete</DsButton>
            </div>
          </form>
        </div>
      </DsCard>
    </div>
  </AppShell>
</template>

<style scoped>
.logo-preview {
  align-self: start;
  padding: 0.75rem;
  border: 1px solid var(--bs-border-color);
  border-radius: var(--bs-border-radius);
  background: #fff; /* how it prints */
}
.field-list {
  display: grid;
  grid-template-columns: max-content 1fr;
  gap: 0.25rem 1rem;
}
.field-list dd { margin: 0; }
.logo-preview img {
  display: block;
  max-width: 300px;
  max-height: 100px;
}
</style>
