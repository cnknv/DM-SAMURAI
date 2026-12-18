<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- "Add many" from a spreadsheet: download the CSV template, fill it in, upload it, match its columns to our fields,
     then each row is saved one at a time through the same API as the single "add" form (same checks), with a progress bar.
     Rows that fail are listed with the reason and can be downloaded to fix and upload again. -->
<script setup lang="ts">
import { parseCsv, toCsv } from '@dmsamurai/shared/csv';
import { computed, reactive, ref, useTemplateRef, watch } from 'vue';
import { ApiError } from '../api';
import type { Check } from '../importing';
import DsAlert from './ds/DsAlert.vue';
import DsButton from './ds/DsButton.vue';
import DsModal from './ds/DsModal.vue';
import DsProgress from './ds/DsProgress.vue';
import DsSelect from './ds/DsSelect.vue';

/** unique: no two rows in the file may share it (e.g. VIN); check: a format check on the value (see importing.ts) */
export interface ImportField { key: string; label: string; example: string; required?: boolean; unique?: boolean; check?: Check }

const open = defineModel<boolean>({ default: false });
const props = defineProps<{
  title: string;
  noun: string;       // "vehicles", "leads"
  fileName: string;   // template download name, without .csv
  fields: ImportField[];
  /** saves one row (field key → trimmed text); throws to fail it */
  save: (row: Record<string, string>) => Promise<unknown>;
}>();
const emit = defineEmits<{ done: [added: number] }>();

const MAX_ROWS = 1000;
const input = useTemplateRef<HTMLInputElement>('input');
const step = ref<'pick' | 'map' | 'importing' | 'done'>('pick');
const error = ref('');
const fileLabel = ref('');
const headers = ref<string[]>([]);
const rows = ref<string[][]>([]);
const mapping = reactive<Record<string, string>>({}); // field key → 'c<column index>' or ''
const progress = reactive({ done: 0, added: 0, cancelled: false });
const failed = ref<{ line: number; reason: string; cells: string[] }[]>([]);
const total = ref(0); // rows being sent: the ones that passed the check

function reset() {
  step.value = 'pick';
  error.value = '';
  fileLabel.value = '';
  headers.value = [];
  rows.value = [];
  failed.value = [];
  Object.assign(progress, { done: 0, added: 0, cancelled: false });
  if (input.value) input.value.value = '';
}
watch(open, (v) => { if (v && step.value !== 'importing') reset(); });

function download(name: string, data: string[][]) {
  const url = URL.createObjectURL(new Blob([toCsv(data)], { type: 'text/csv;charset=utf-8' }));
  const a = Object.assign(document.createElement('a'), { href: url, download: `${name}.csv` });
  a.click();
  URL.revokeObjectURL(url);
}
const downloadTemplate = () => download(props.fileName, [props.fields.map((f) => f.label), props.fields.map((f) => f.example)]);

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');
async function pick(file: File | undefined) {
  if (!file) return;
  error.value = '';
  const all = parseCsv(await file.text());
  if (all.length < 2) { error.value = 'That file has no rows under the header row. Use the template: one header row, then one row per item.'; return; }
  if (all.length - 1 > MAX_ROWS) { error.value = `That file has ${all.length - 1} rows. Import up to ${MAX_ROWS} at a time: split it into smaller files.`; return; }
  headers.value = all[0]!.map((h) => h.trim());
  rows.value = all.slice(1);
  fileLabel.value = file.name;
  // match columns by name: the template's own headers, or close enough ("Phone #" → Phone)
  for (const f of props.fields) {
    const i = headers.value.findIndex((h) => norm(h) === norm(f.label) || norm(h) === norm(f.key));
    mapping[f.key] = i >= 0 ? `c${i}` : '';
  }
  step.value = 'map';
}

const columnOptions = computed(() => ({ '': 'Not in my file', ...Object.fromEntries(headers.value.map((h, i) => [`c${i}`, h || `Column ${i + 1}`])) }));
const unmapped = computed(() => props.fields.filter((f) => f.required && !mapping[f.key]).map((f) => f.label));
const sample = (key: string) => {
  const m = mapping[key];
  return m ? (rows.value[0]?.[Number(m.slice(1))] ?? '').trim() : '';
};

function reason(err: unknown): string {
  if (err instanceof ApiError) {
    if (err.issues.length) {
      return err.issues.map((i) => {
        const f = props.fields.find((x) => x.key === i.path.split('.').at(-1));
        return `${f?.label ?? i.path}: ${i.message}`;
      }).join('; ');
    }
    return err.code.replace(/_/g, ' ');
  }
  return err instanceof Error ? err.message : "couldn't be saved";
}

const rowOf = (cells: string[]) =>
  Object.fromEntries(props.fields.map((f) => [f.key, mapping[f.key] ? (cells[Number(mapping[f.key]!.slice(1))] ?? '').trim() : '']));

// the format check: every row, before anything is saved; follows the column matching as it changes
const problems = computed(() => {
  const out = new Map<number, string[]>(); // row index → what's wrong
  const seen = new Map<string, number>();  // "field:value" → first line with it
  rows.value.forEach((cells, i) => {
    const row = rowOf(cells);
    const errs: string[] = [];
    for (const f of props.fields) {
      const v = row[f.key]!;
      if (f.required && mapping[f.key] && !v) { errs.push(`${f.label}: required`); continue; }
      const bad = f.check?.(v, row);
      if (bad) errs.push(`${f.label}: ${bad}`);
      if (f.unique && v) {
        const k = `${f.key}:${v.toUpperCase()}`;
        if (seen.has(k)) errs.push(`${f.label}: same as line ${seen.get(k)}`);
        else seen.set(k, i + 2);
      }
    }
    if (errs.length) out.set(i, errs);
  });
  return out;
});
const goodCount = computed(() => rows.value.length - problems.value.size);
const problemList = computed(() => [...problems.value].slice(0, 100).map(([i, errs]) => ({ line: i + 2, reason: errs.join('; ') })));
const downloadProblems = () => download(`${props.fileName}-to-fix`, [headers.value, ...[...problems.value.keys()].map((i) => rows.value[i]!)]);

async function run() {
  step.value = 'importing';
  Object.assign(progress, { done: 0, added: 0, cancelled: false });
  // rows that failed the check aren't sent; they're listed with the failures to fix
  failed.value = [...problems.value].map(([i, errs]) => ({ line: i + 2, reason: errs.join('; '), cells: rows.value[i]! }));
  const todo = rows.value.map((cells, i) => ({ cells, i })).filter(({ i }) => !problems.value.has(i));
  total.value = todo.length;
  for (const { cells, i } of todo) {
    if (progress.cancelled) break;
    const row = rowOf(cells);
    try {
      await props.save(row);
      progress.added++;
    } catch (err) {
      failed.value.push({ line: i + 2, reason: reason(err), cells }); // +2: the header is line 1
    }
    progress.done++;
  }
  failed.value.sort((a, b) => a.line - b.line);
  step.value = 'done';
  if (progress.added) emit('done', progress.added);
}
</script>

<template>
  <DsModal v-model="open" :title="title" size="lg">
    <template v-if="step === 'pick'">
      <ol class="ps-4 mb-4">
        <li class="mb-2">
          Download the template and open it in Excel, Google Sheets or Numbers.
          <div class="mt-2"><DsButton variant="outline" theme="secondary" size="sm" icon="download" @click="downloadTemplate">Download CSV template</DsButton></div>
        </li>
        <li class="mb-2">Keep the header row. Replace the example row with your {{ noun }}, one per row (up to {{ MAX_ROWS }}).</li>
        <li class="mb-2">Save it as <strong>CSV</strong> (in Excel: File → Save As → CSV UTF-8).</li>
        <li>Upload it below. You'll match its columns to ours before anything is added.</li>
      </ol>
      <div class="small fg-3 mb-4">
        <p class="mb-2">Columns marked * are required. Other notes:</p>
        <slot />
      </div>
      <DsButton icon="upload" @click="input?.click()">Choose CSV file</DsButton>
      <input ref="input" type="file" accept=".csv,text/csv" class="d-none" @change="pick(($event.target as HTMLInputElement).files?.[0])" />
      <DsAlert v-if="error" class="mt-4 mb-0">{{ error }}</DsAlert>
    </template>

    <template v-else-if="step === 'map'">
      <p class="mb-4"><strong>{{ fileLabel }}</strong>: {{ rows.length }} {{ rows.length === 1 ? 'row' : 'rows' }}. Match each of our fields to a column in your file.
        The first row's value shows on the right so you can check.</p>
      <div v-for="f in fields" :key="f.key" class="row g-3 align-items-center mb-2">
        <div class="col-12 md:col-4 fw-semibold">{{ f.label }}<span v-if="f.required" class="text-danger"> *</span></div>
        <div class="col-12 md:col-4"><DsSelect v-model="mapping[f.key]!" :label="`Column for ${f.label}`" hide-label :options="columnOptions" /></div>
        <div class="col-12 md:col-4 small fg-3 text-truncate">{{ sample(f.key) || '—' }}</div>
      </div>
      <DsAlert v-if="unmapped.length" theme="warning" class="mt-4 mb-0">Pick a column for: {{ unmapped.join(', ') }}.</DsAlert>
      <template v-else>
        <h3 class="h6 mt-5 mb-2">Format check</h3>
        <DsAlert v-if="!problems.size" theme="success" class="mb-0">All {{ rows.length }} rows look right.</DsAlert>
        <template v-else>
          <DsAlert theme="warning" class="mb-2">
            {{ problems.size }} of {{ rows.length }} {{ rows.length === 1 ? 'row has' : 'rows have' }} a problem. Fix the file and choose it again,
            or add the {{ goodCount }} good {{ goodCount === 1 ? 'row' : 'rows' }} now and fix the rest later.
          </DsAlert>
          <ul class="small mb-2" style="max-height: 14rem; overflow: auto">
            <li v-for="p in problemList" :key="p.line">Line {{ p.line }}: {{ p.reason }}</li>
            <li v-if="problems.size > problemList.length" class="fg-3">…and {{ problems.size - problemList.length }} more.</li>
          </ul>
          <DsButton variant="outline" theme="secondary" size="sm" icon="download" @click="downloadProblems">Download the rows to fix</DsButton>
        </template>
      </template>
    </template>

    <template v-else>
      <DsProgress :value="progress.done" :max="total"
        :label="step === 'importing' ? `Adding ${noun}: ${progress.done} of ${total}` : `Finished: ${progress.done} of ${total}`" />
      <template v-if="step === 'done'">
        <DsAlert v-if="progress.added" theme="success" class="mt-4">{{ progress.added }} {{ noun }} added.</DsAlert>
        <DsAlert v-if="progress.cancelled" theme="warning" class="mt-4">Stopped after {{ progress.done }} of {{ total }}. The rest weren't imported.</DsAlert>
        <template v-if="failed.length">
          <DsAlert theme="danger" class="mt-4">{{ failed.length }} {{ failed.length === 1 ? 'row was' : 'rows were' }} not added (format problems, or refused when saving). Fix them and upload them again.</DsAlert>
          <ul class="small mb-3" style="max-height: 14rem; overflow: auto">
            <li v-for="f in failed" :key="f.line">Line {{ f.line }}: {{ f.reason }}</li>
          </ul>
          <DsButton variant="outline" theme="secondary" size="sm" icon="download" @click="download(`${fileName}-to-fix`, [headers, ...failed.map((f) => f.cells)])">
            Download the rows to fix
          </DsButton>
        </template>
      </template>
    </template>

    <template #footer>
      <DsButton v-if="step === 'map'" variant="text" theme="secondary" @click="reset">Choose another file</DsButton>
      <DsButton v-if="step === 'map'" :disabled="unmapped.length > 0 || goodCount === 0" @click="run">
        Add {{ goodCount }} {{ problems.size ? 'good ' : '' }}{{ noun }}
      </DsButton>
      <DsButton v-if="step === 'importing'" variant="outline" theme="secondary" @click="progress.cancelled = true">Stop</DsButton>
      <DsButton v-if="step === 'done'" variant="text" theme="secondary" @click="reset">Import another file</DsButton>
      <DsButton v-if="step !== 'importing'" variant="outline" theme="secondary" @click="open = false">Close</DsButton>
    </template>
  </DsModal>
</template>
