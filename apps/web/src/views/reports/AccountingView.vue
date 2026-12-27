<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Accounting export: journal-entry files for QuickBooks Online, and which QuickBooks account each posting goes to. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatInt, formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';

interface Exports {
  pending: { entries: number; lines: number; first: string | null; last: string | null };
  batches: { id: string; status: string; createdAt: string; entries: number; lines: number; first: string; last: string; total: string }[];
}
interface Account { code: string; name: string; qbType: string; account: string | null; used: number }

const data = ref<Exports | null>(null);
const accounts = ref<Account[]>([]);
const edits = ref<Record<string, string>>({});
const problem = ref('');
const notice = ref('');
const busy = ref('');
const showAll = ref(false);
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const through = ref(iso(new Date()));

async function load() {
  if (!dealershipId.value) return;
  problem.value = '';
  try {
    const [e, a] = await Promise.all([
      api<Exports>('/api/accounting/exports', { dealershipId: dealershipId.value }),
      api<{ accounts: Account[] }>('/api/accounting/accounts', { dealershipId: dealershipId.value }),
    ]);
    data.value = e;
    accounts.value = a.accounts;
    edits.value = Object.fromEntries(a.accounts.map((x) => [x.code, x.account ?? '']));
  } catch (err) {
    problem.value = err instanceof ApiError && err.code === 'not_allowed' ? 'The accounting export is for owners, managers and the office.' : "Couldn't load the accounting export.";
  }
}
watch(dealershipId, load, { immediate: true });

async function run(key: string, fn: () => Promise<string | void>) {
  busy.value = key;
  notice.value = '';
  problem.value = '';
  try {
    notice.value = (await fn()) ?? '';
    await load();
  } catch (err) {
    const code = err instanceof ApiError ? err.code : '';
    problem.value = { nothing_to_export: 'Nothing to export up to that date.', already_imported: 'That file is marked as imported, so it can\'t be undone.' }[code]
      ?? "That didn't work. Try again.";
  } finally {
    busy.value = '';
  }
}

const createExport = () => run('create', async () => {
  const r = await api<{ id: string; entries: number; left: number }>('/api/accounting/exports', { dealershipId: dealershipId.value, body: { through: through.value } });
  window.location.href = csvUrl(r.id);
  return r.left
    ? `File made with ${formatInt(r.entries)} entries. QuickBooks takes under 1,000 lines a file, so ${formatInt(r.left)} entries are left: make another file after importing this one.`
    : `File made with ${formatInt(r.entries)} entries.`;
});
const markImported = (id: string) => run(id, async () => { await api(`/api/accounting/exports/${id}/imported`, { dealershipId: dealershipId.value, body: {} }); });
const undo = (id: string) => run(id, async () => {
  await api(`/api/accounting/exports/${id}/undo`, { dealershipId: dealershipId.value, body: {} });
  return 'Undone. Those entries will go in the next file.';
});
const csvUrl = (id: string) => `/api/accounting/exports/${id}/csv?dealership=${encodeURIComponent(dealershipId.value)}`;

const changed = computed(() => accounts.value.filter((a) => (edits.value[a.code] ?? '').trim() !== (a.account ?? '')));
const saveAccounts = () => run('accounts', async () => {
  await api('/api/accounting/accounts', { dealershipId: dealershipId.value,
    body: { accounts: changed.value.map((a) => ({ code: a.code, account: edits.value[a.code]?.trim() || null })) } });
  return 'Account names saved. They apply to every file made from now on.';
});
const shownAccounts = computed(() => (showAll.value ? accounts.value : accounts.value.filter((a) => a.used || a.account)));
const STATUS: Record<string, [string, 'success' | 'warning']> = { exported: ['Downloaded', 'warning'], acknowledged: ['Imported', 'success'] };
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 64rem">
      <h1 class="h2 mb-0">Accounting export</h1>
      <p class="fg-3 mb-0">
        Every sale, payment, purchase and repair order is already written as a balanced journal entry.
        Download them here and import the file in QuickBooks Online: <strong>Settings → Import data → Journal entries</strong>.
      </p>

      <DsAlert v-if="problem">{{ problem }}</DsAlert>
      <DsAlert v-if="notice" theme="success">{{ notice }}</DsAlert>

      <template v-if="data">
        <DsCard title="Ready to export">
          <p v-if="!data.pending.entries" class="mb-0">Everything has been exported.</p>
          <template v-else>
            <p>
              {{ formatInt(data.pending.entries) }} entries ({{ formatInt(data.pending.lines) }} lines)
              dated {{ formatDate(data.pending.first) }} – {{ formatDate(data.pending.last) }}.
            </p>
            <div class="d-flex flex-wrap align-items-end gap-3">
              <DsDate v-model="through" label="Entries dated up to" />
              <DsButton icon="download" :loading="busy === 'create'" @click="createExport">Make QuickBooks file</DsButton>
            </div>
          </template>
        </DsCard>

        <DsCard title="Files" cut>
          <DsTable :columns="[{ key: 'createdAt', label: 'Made' }, { key: 'first', label: 'Entries dated' }, { key: 'entries', label: 'Entries', align: 'end' },
            { key: 'total', label: 'Total debits', align: 'end' }, { key: 'status', label: 'Status' }, { key: 'actions', label: 'Actions', align: 'end' }]"
            :rows="data.batches" row-key="id" empty="No files yet.">
            <template #cell-createdAt="{ row }">{{ formatMoment(row.createdAt) }}</template>
            <template #cell-first="{ row }">{{ formatDate(row.first) }} – {{ formatDate(row.last) }}</template>
            <template #cell-total="{ row }">{{ formatMoney(row.total) }}</template>
            <template #cell-status="{ row }"><DsBadge :theme="STATUS[row.status]?.[1] ?? 'warning'">{{ STATUS[row.status]?.[0] ?? row.status }}</DsBadge></template>
            <template #cell-actions="{ row }">
              <div class="d-flex flex-wrap justify-content-end gap-2">
                <DsButton variant="outline" size="sm" icon="download" :href="csvUrl(row.id)">CSV</DsButton>
                <template v-if="row.status === 'exported'">
                  <DsButton variant="outline" size="sm" :loading="busy === row.id" @click="markImported(row.id)">Mark imported</DsButton>
                  <DsButton variant="outline" theme="danger" size="sm" :disabled="busy === row.id" @click="undo(row.id)">Undo</DsButton>
                </template>
              </div>
            </template>
          </DsTable>
          <p class="small fg-3 mb-0 p-3">
            If QuickBooks refuses a file, fix the account names below, then <strong>Undo</strong> it and make a new one.
            Mark a file imported once QuickBooks has taken it, so it can't be exported twice.
          </p>
        </DsCard>

        <DsCard title="QuickBooks accounts" cut>
          <p class="p-3 mb-0">
            Type the name of the QuickBooks account each kind of posting goes to, exactly as it appears in your chart of accounts
            (a sub-account as <code>Parent:Sub-account</code>). Left blank, the file uses the name shown, and QuickBooks offers to
            create that account. Lines to accounts payable or receivable carry the supplier's or customer's name, which must
            exist in QuickBooks.
          </p>
          <DsTable :columns="[{ key: 'name', label: 'Posting' }, { key: 'qbType', label: 'QuickBooks type' }, { key: 'used', label: 'Lines', align: 'end' },
            { key: 'account', label: 'QuickBooks account' }]" :rows="shownAccounts" row-key="code">
            <template #cell-name="{ row }">{{ row.name }}<div class="small fg-3">{{ row.code }}</div></template>
            <template #cell-used="{ row }">{{ formatInt(row.used) }}</template>
            <template #cell-account="{ row }">
              <DsInput v-model="edits[row.code]" :label="`QuickBooks account for ${row.name}`" hide-label :placeholder="row.name" :maxlength="100" />
            </template>
          </DsTable>
          <div class="d-flex flex-wrap justify-content-between gap-3 p-3">
            <DsButton variant="text" @click="showAll = !showAll">{{ showAll ? 'Show only postings in use' : 'Show all postings' }}</DsButton>
            <DsButton variant="outline" :disabled="!changed.length" :loading="busy === 'accounts'" @click="saveAccounts">Save account names</DsButton>
          </div>
        </DsCard>
      </template>
    </div>
  </AppShell>
</template>
