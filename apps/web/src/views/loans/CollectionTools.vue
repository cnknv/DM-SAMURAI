<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- The loan page's collections tools: who works the loan, deferring payments, the repossession steps and charging
     off what's left. Owners and managers defer, repossess and charge off; collectors assign. The API enforces the
     state's notice periods and says how long is left. -->
<script setup lang="ts">
import { computed, reactive, ref } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { formatDate, formatMoney } from '../../format';
import { dealershipId } from '../../session';
import { REPO_STATUS } from './loan';

export interface CollectionsInfo {
  collector: { id: string | null; name: string | null };
  collectors: { id: string; name: string }[];
  repo: {
    id: string; status: string; ordered_at: string; voluntary_surrender: boolean; right_to_cure_sent_at: string | null; recovered_at: string | null;
    recovery_location: string | null; redemption_notice_sent_at: string | null; note: string | null; resale_inventory_unit_id: string | null; resale_stock_number: string | null;
  } | null;
  deferrals: { id: string; installments_deferred: number; fee: string; new_maturity_date: string | null; created_at: string; approved_by: string | null }[];
  stateRules: { state: string; rightToCureDays: number | null; postRepoNoticeDays: number | null; deferralFeeMax: string | null };
  canManage: boolean;
}
const props = defineProps<{ loanId: string; status: string; daysPastDue: number; info: CollectionsInfo; payoff: string | null; today: string }>();
const emit = defineEmits<{ changed: [] }>();

const url = (path: string) => `/api/loans/${props.loanId}/${path}`;
const error = ref('');
const busy = ref('');
const ERRORS: Record<string, string> = {
  loan_not_active: 'This loan is not active.', repo_open: 'Finish the repossession first (back in stock, or reinstate it).',
  nothing_to_defer: 'Every payment is already made.', repo_recovered: 'The car was already recovered.', no_repo: 'There is no repossession on this loan.',
  repo_not_recovered: 'Mark the car recovered first.', vin_in_stock: 'This car is already in stock.', not_allowed: "Your role can't do that.",
};
async function send(path: string, body: object, done?: () => void) {
  error.value = '';
  busy.value = path + JSON.stringify(body).slice(0, 20);
  try {
    await api(url(path), { dealershipId: dealershipId.value, body });
    done?.();
    emit('changed');
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') error.value = err.issues.map((i) => i.message).join('. ');
    else if (err instanceof ApiError && err.code === 'cure_period') error.value = `The right-to-cure notice needs ${err.body.days} days; only ${err.body.waited} have passed.`;
    else if (err instanceof ApiError && err.code === 'notice_needed') error.value = `Send the notice of sale first; the car can go back in stock ${err.body.days} days after it.`;
    else if (err instanceof ApiError && err.code === 'notice_period') error.value = `The notice of sale needs ${err.body.days} days; only ${err.body.waited} have passed.`;
    else error.value = (err instanceof ApiError && ERRORS[err.code]) || "That didn't go through. Try again.";
  } finally {
    busy.value = '';
  }
}
const isBusy = (path: string) => busy.value.startsWith(path);

// collector
const collectorOptions = computed(() => ({ '': 'No one', ...Object.fromEntries(props.info.collectors.map((c) => [c.id, c.name])) }));
const collector = ref(props.info.collector.id ?? '');
const setCollector = (id: string) => send('collector', { userId: id || null });

// deferral
const DEFER = { 1: '1 payment', 2: '2 payments', 3: '3 payments', 4: '4 payments', 5: '5 payments', 6: '6 payments' } as const;
const defer = reactive({ open: false, installments: '1', fee: '', note: '' });
const submitDeferral = () => send('deferral', { installments: Number(defer.installments), fee: defer.fee || undefined, note: defer.note || undefined },
  () => Object.assign(defer, { open: false, fee: '', note: '' }));

// repossession
const repo = computed(() => props.info.repo);
const holding = computed(() => repo.value && ['ordered', 'recovered'].includes(repo.value.status));
const rules = computed(() => props.info.stateRules);
const order = reactive({ open: false, voluntary: false, cureSent: '', note: '' });
const recovered = reactive({ at: props.today, location: '', property: '' });
const noticeAt = ref(props.today);
const stock = reactive({ value: '', listPrice: '' });
const step = (body: object, done?: () => void) => send('repo', body, done);

// charge-off
const chargeOff = reactive({ open: false, reason: '' });
</script>

<template>
  <DsCard title="Collections tools">
    <div class="vstack gap-4">
      <div class="grid gap-4 md:grid-cols-2">
        <DsSelect v-model="collector" label="Collector" :options="collectorOptions" @update:model-value="setCollector" />
      </div>

      <!-- deferral -->
      <div v-if="info.canManage && status === 'active'" class="vstack gap-3 border-top pt-3">
        <div class="d-flex flex-wrap align-items-center justify-content-between gap-2">
          <div>
            <strong>Defer payments</strong>
            <p class="small fg-3 mb-0">Skips payments: every unpaid one moves later, and so does the last payment.</p>
          </div>
          <DsButton v-if="!defer.open" variant="outline" @click="defer.open = true">Defer…</DsButton>
        </div>
        <form v-if="defer.open" class="vstack gap-3" @submit.prevent="submitDeferral">
          <div class="grid gap-4 md:grid-cols-3">
            <DsSelect v-model="defer.installments" label="Skip" :options="DEFER" />
            <DsMoney v-model="defer.fee" label="Deferral fee" :hint="rules.deferralFeeMax ? `Up to ${formatMoney(rules.deferralFeeMax)} in ${rules.state}` : 'Leave empty for none.'" />
            <DsInput v-model="defer.note" label="Why" :maxlength="1000" />
          </div>
          <div class="d-flex gap-2">
            <DsButton type="submit" :loading="isBusy('deferral')">Defer {{ DEFER[Number(defer.installments) as keyof typeof DEFER] }}</DsButton>
            <DsButton variant="text" theme="secondary" @click="defer.open = false">Cancel</DsButton>
          </div>
        </form>
        <ul v-if="info.deferrals.length" class="small fg-3 mb-0">
          <li v-for="d in info.deferrals" :key="d.id">
            {{ formatDate(d.created_at.slice(0, 10)) }}: {{ d.installments_deferred }} deferred<template v-if="d.fee !== '0.00'">, fee {{ formatMoney(d.fee) }}</template>,
            last payment {{ formatDate(d.new_maturity_date) }}<template v-if="d.approved_by"> · {{ d.approved_by }}</template>
          </li>
        </ul>
      </div>

      <!-- repossession -->
      <div v-if="info.canManage && (repo || status === 'active')" class="vstack gap-3 border-top pt-3">
        <div class="d-flex flex-wrap align-items-center justify-content-between gap-2">
          <div class="d-flex flex-wrap align-items-center gap-2">
            <strong>Repossession</strong>
            <DsBadge v-if="repo" :theme="holding ? 'danger' : 'secondary'" variant="subtle">{{ REPO_STATUS[repo.status] ?? repo.status }}</DsBadge>
          </div>
          <DsButton v-if="status === 'active' && !holding && !order.open" variant="outline" theme="danger" @click="order.open = true">Order a repossession…</DsButton>
        </div>

        <form v-if="order.open && status === 'active' && !holding" class="vstack gap-3" @submit.prevent="step({ step: 'order', voluntary: order.voluntary, rightToCureSentAt: order.cureSent || undefined, note: order.note || undefined }, () => (order.open = false))">
          <DsCheckbox v-model="order.voluntary" label="They're handing the car over (voluntary surrender)" />
          <div class="grid gap-4 md:grid-cols-2">
            <DsDate v-if="!order.voluntary" v-model="order.cureSent" label="Right-to-cure notice sent" :max="today"
              :hint="rules.rightToCureDays ? `${rules.state} requires it ${rules.rightToCureDays} days before the repossession.` : `No waiting period on file for ${rules.state}. Check your state's rules.`" />
            <DsInput v-model="order.note" label="Repo agent / note" :maxlength="1000" />
          </div>
          <div class="d-flex gap-2">
            <DsButton type="submit" theme="danger" :loading="isBusy('repo')">Order repossession</DsButton>
            <DsButton variant="text" theme="secondary" @click="order.open = false">Cancel</DsButton>
          </div>
        </form>

        <template v-if="repo">
          <dl class="small mb-0 vstack gap-1">
            <div>Ordered {{ formatDate(repo.ordered_at) }}<template v-if="repo.voluntary_surrender"> (voluntary)</template><template v-if="repo.right_to_cure_sent_at"> · right-to-cure notice {{ formatDate(repo.right_to_cure_sent_at) }}</template></div>
            <div v-if="repo.recovered_at">Recovered {{ formatDate(repo.recovered_at) }}<template v-if="repo.recovery_location"> at {{ repo.recovery_location }}</template></div>
            <div v-if="repo.redemption_notice_sent_at">Notice of sale sent {{ formatDate(repo.redemption_notice_sent_at) }}</div>
            <div v-if="repo.resale_inventory_unit_id">Back in stock as <RouterLink :to="{ name: 'inventory-unit', params: { id: repo.resale_inventory_unit_id } }">#{{ repo.resale_stock_number }}</RouterLink></div>
            <div v-if="repo.note" class="fg-3">{{ repo.note }}</div>
          </dl>

          <form v-if="repo.status === 'ordered'" class="vstack gap-3" @submit.prevent="step({ step: 'recovered', recoveredAt: recovered.at, location: recovered.location || undefined, personalProperty: recovered.property || undefined })">
            <div class="grid gap-4 md:grid-cols-2">
              <DsDate v-model="recovered.at" label="Recovered on" :min="repo.ordered_at" :max="today" required />
              <DsInput v-model="recovered.location" label="Where it is now" :maxlength="200" />
            </div>
            <DsInput v-model="recovered.property" label="Personal things left in the car" :maxlength="2000" :rows="2" hint="They have a right to get these back." />
            <div class="d-flex gap-2">
              <DsButton type="submit" :loading="isBusy('repo')">Car recovered</DsButton>
              <DsButton variant="text" theme="secondary" @click="step({ step: 'cancel' })">Cancel the order</DsButton>
            </div>
          </form>

          <div v-if="repo.status === 'recovered'" class="vstack gap-3">
            <p class="small fg-3 mb-0">No late fees while the car is held. If they pay the payoff ({{ payoff ? formatMoney(payoff) : 'see Balance' }}), they redeem it.</p>
            <form class="d-flex flex-wrap align-items-end gap-2" @submit.prevent="step({ step: 'notice', sentAt: noticeAt })">
              <div style="max-width: 14rem"><DsDate v-model="noticeAt" label="Notice of sale sent" :min="repo.recovered_at ?? undefined" :max="today" required /></div>
              <DsButton type="submit" variant="outline" :loading="isBusy('repo')">Save</DsButton>
            </form>
            <p class="small fg-3 mb-0">
              {{ rules.postRepoNoticeDays ? `${rules.state} requires ${rules.postRepoNoticeDays} days between the notice and putting the car back in stock.` : `No notice period on file for ${rules.state}. Check your state's rules.` }}
            </p>
            <form class="vstack gap-3" @submit.prevent="step({ step: 'stock', value: stock.value, listPrice: stock.listPrice || undefined })">
              <div class="grid gap-4 md:grid-cols-2">
                <DsMoney v-model="stock.value" label="What the car is worth" hint="Its cost in stock; it comes off what they owe." required />
                <DsMoney v-model="stock.listPrice" label="List price" />
              </div>
              <div class="d-flex flex-wrap gap-2">
                <DsButton type="submit" :loading="isBusy('repo')">Put back in stock</DsButton>
                <DsButton variant="outline" theme="secondary" @click="step({ step: 'reinstate' })">Reinstate the loan</DsButton>
              </div>
            </form>
          </div>
        </template>
      </div>

      <!-- charge-off -->
      <div v-if="info.canManage && ['active', 'repossessed'].includes(status) && !holding" class="vstack gap-3 border-top pt-3">
        <div class="d-flex flex-wrap align-items-center justify-content-between gap-2">
          <div>
            <strong>Charge off</strong>
            <p class="small fg-3 mb-0">Writes off everything still owed{{ payoff ? ` (${formatMoney(payoff)} today)` : '' }} as a credit loss and closes the loan.</p>
          </div>
          <DsButton v-if="!chargeOff.open" variant="outline" theme="danger" @click="chargeOff.open = true">Charge off…</DsButton>
        </div>
        <form v-if="chargeOff.open" class="vstack gap-3" @submit.prevent="send('charge-off', { reason: chargeOff.reason }, () => (chargeOff.open = false))">
          <DsInput v-model="chargeOff.reason" label="Why" placeholder="Skipped, deficiency after the repo sale…" :maxlength="200" required />
          <div class="d-flex gap-2">
            <DsButton type="submit" theme="danger" :loading="isBusy('charge-off')">Charge off the loan</DsButton>
            <DsButton variant="text" theme="secondary" @click="chargeOff.open = false">Cancel</DsButton>
          </div>
        </form>
      </div>
      <DsAlert v-if="error" class="mb-0">{{ error }}</DsAlert>
    </div>
  </DsCard>
</template>
