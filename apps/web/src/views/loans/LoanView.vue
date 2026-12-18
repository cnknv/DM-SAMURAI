<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One BHPH loan: what's owed and the payoff today, taking a payment (with its receipt), collections (calls, promises,
     returned payments), texts and emails to the borrower (consent, send now, what was sent), the schedule and the history. -->
<script setup lang="ts">
import { computed, reactive, ref, useTemplateRef, watch } from 'vue';
import { useRoute } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import PdfPreview from '../../components/PdfPreview.vue';
import { formatDate, formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, myRoles } from '../../session';
import { vehicleName } from '../inventory/inventory';
import {
  ACTIVITY_TYPES, BLOCK_REASONS, CONTACTED, dpdTone, FREQUENCY, LEDGER_TYPES, LOAN_PAYMENT_METHODS, LOAN_STATUS, MESSAGE_STATUS, messageTone, NOTICES,
  OUTCOMES, PROMISE_STATUS, promiseTone, SCHEDULE_STATUS, scheduleTone,
} from './loan';

interface Detail {
  loan: {
    id: string; account_number: string; status: string; deal_id: string; borrower_id: string; borrower_name: string; borrower_phone: string | null;
    customer_number: string; vin: string; model_year: number; make: string; model: string; stock_number: string | null; deal_number: string;
    contract_date: string; principal: string; apr: string; finance_charge: string; total_of_payments: string; payment_frequency: string;
    payment_amount: string; number_of_payments: number; first_due_date: string; maturity_date: string; late_fee_amount: string | null;
    late_fee_grace_days: number | null; principal_balance: string; interest_due: string; fees_due: string; next_due_date: string | null;
    days_past_due: number; closed_at: string | null;
  };
  schedule: { installment_no: number; due_date: string; amount_due: string; amount_paid: string; status: string; paid_at: string | null; late_fee_charged: string | null; [k: string]: unknown }[];
  payments: { id: string; receipt_number: string; effective_date: string; amount: string; method: string; processor_ref: string | null; reversed_at: string | null; received_by: string | null; [k: string]: unknown }[];
  ledger: { id: string; txn_type: string; effective_date: string; principal_delta: string; interest_delta: string; fees_delta: string;
    principal_balance_after: string; fees_due_after: string; memo: string | null; [k: string]: unknown }[];
  activities: { id: string; activity_type: string; contacted: string | null; outcome: string | null; note: string | null; occurred_at: string;
    promised_amount: string | null; promised_date: string | null; promise_status: string | null; collector: string | null; [k: string]: unknown }[];
  payoff: { date: string; principal: string; interest: string; fees: string; total: string } | null;
  messages: { id: string; channel: 'sms' | 'email'; purpose: string; to_address: string; status: string; blocked_reason: string | null; error_message: string | null;
    subject: string | null; body: string; queued_at: string; scheduled_for: string | null; sent_at: string | null; sent_by: string | null; [k: string]: unknown }[];
  textConsent: { granted: boolean; at: string } | null;
  reachable: { sms: boolean; email: boolean };
  canTakePayment: boolean;
  canCollect: boolean;
}

const DESK = ['owner', 'manager', 'office', 'sales', 'f_and_i'];
const route = useRoute();
const detail = ref<Detail | null>(null);
const loadError = ref('');
const tab = ref<'schedule' | 'payments' | 'history'>('payments');
const pdf = useTemplateRef<InstanceType<typeof PdfPreview>>('pdf');
const now = new Date();
const today = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;

const pay = reactive({ amount: '', method: 'cash', date: today, reference: '', busy: false, error: '', notice: '', receiptId: '' });
const errors = ref<Record<string, string>>({});

async function load() {
  loadError.value = '';
  try {
    detail.value = await api<Detail>(`/api/loans/${String(route.params.id)}`, { dealershipId: dealershipId.value });
    pay.amount = detail.value.loan.payment_amount;
  } catch (err) {
    loadError.value = err instanceof ApiError && err.status === 404 ? 'Loan not found at this rooftop.' : "Couldn't load this loan.";
  }
}
watch(() => [route.params.id, dealershipId.value], load, { immediate: true });

const q = () => `dealership=${encodeURIComponent(dealershipId.value ?? '')}`;
const receiptUrl = (paymentId: string) => `/api/loans/${String(route.params.id)}/payments/${paymentId}/receipt.pdf?${q()}`;
const dealDocUrl = (doc: string) => `/api/deals/${detail.value!.loan.deal_id}/paperwork.pdf?doc=${doc}&${q()}`;
const canPrintContract = computed(() => myRoles.value.some((r) => DESK.includes(r)));

const PAY_ERRORS: Record<string, string> = {
  more_than_payoff: 'That is more than the payoff. Take the payoff amount instead.',
  loan_not_active: 'This loan is no longer active.',
  not_allowed: "Your role can't take payments.",
};

const log = reactive({ activityType: 'call_out', contacted: 'borrower', outcome: 'no_answer', note: '', amount: '', date: '', busy: false, error: '' });
const logErrors = ref<Record<string, string>>({});
async function logActivity() {
  log.busy = true;
  log.error = '';
  logErrors.value = {};
  try {
    await api(`/api/loans/${String(route.params.id)}/activities`, {
      dealershipId: dealershipId.value,
      body: {
        activityType: log.activityType, contacted: log.contacted || null, outcome: log.outcome || null, note: log.note || undefined,
        ...(log.outcome === 'promise' && { promise: { amount: log.amount, date: log.date } }),
      },
    });
    Object.assign(log, { note: '', amount: '', date: '' });
    await load();
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') logErrors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
    else log.error = "Couldn't save it. Try again.";
  } finally {
    log.busy = false;
  }
}

// only the newest payment can be returned (the API says why if not)
const returnable = computed(() => detail.value?.payments.find((p) => !p.reversed_at)?.id ?? null);
const ret = reactive({ paymentId: '', reason: 'NSF', fee: '', busy: false, error: '' });
const RETURN_ERRORS: Record<string, string> = {
  not_latest_payment: 'Only the newest payment can be returned.', already_reversed: 'That payment was already returned.', loan_not_active: 'This loan is closed.',
};
async function returnPayment() {
  ret.busy = true;
  ret.error = '';
  try {
    await api(`/api/loans/${String(route.params.id)}/payments/${ret.paymentId}/reverse`, {
      dealershipId: dealershipId.value, body: { reason: ret.reason, nsfFee: ret.fee || undefined },
    });
    ret.paymentId = '';
    await load();
  } catch (err) {
    ret.error = err instanceof ApiError && err.code === 'invalid_input' ? `Check the fee: ${err.issues[0]?.message ?? 'not valid'}.`
      : (err instanceof ApiError && RETURN_ERRORS[err.code]) || "The payment wasn't returned. Try again.";
  } finally {
    ret.busy = false;
  }
}

async function takePayment() {
  pay.busy = true;
  pay.error = '';
  pay.notice = '';
  errors.value = {};
  try {
    const r = await api<{ id: string; receiptNumber: string; paidOff: boolean }>(`/api/loans/${String(route.params.id)}/payments`, {
      dealershipId: dealershipId.value,
      body: { amount: pay.amount, method: pay.method, effectiveDate: pay.date || undefined, reference: pay.reference || undefined },
    });
    pay.notice = r.paidOff ? `Receipt ${r.receiptNumber}. The loan is paid off.` : `Receipt ${r.receiptNumber} recorded.`;
    pay.receiptId = r.id;
    pay.reference = '';
    await load();
    pdf.value?.open(receiptUrl(r.id), `Receipt ${r.receiptNumber}`);
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
    } else if (err instanceof ApiError && err.code === 'more_than_payoff') {
      pay.error = `${PAY_ERRORS.more_than_payoff} (${formatMoney(String(err.body.payoff))})`;
    } else {
      pay.error = (err instanceof ApiError && PAY_ERRORS[err.code]) || 'The payment was not recorded. Try again.';
    }
  } finally {
    pay.busy = false;
  }
}

// texts and emails: the borrower's consent, "send now", and what was sent
const note = reactive({ busy: '', error: '', result: '' });
const NOTIFY_ERRORS: Record<string, string> = {
  no_contact: 'No mobile number or email on file for this customer. Add one on their customer page.',
  no_payment: 'No payment to send a receipt for.',
  template_incomplete: "The message is missing a value. Usually the rooftop's phone number: add it under Rooftop.",
};
async function setConsent(granted: boolean) {
  note.error = '';
  try {
    await api(`/api/loans/${String(route.params.id)}/text-consent`, { dealershipId: dealershipId.value, body: { granted } });
    await load();
  } catch {
    note.error = "Couldn't save that. Try again.";
  }
}
async function sendNow(notice: string) {
  Object.assign(note, { busy: notice, error: '', result: '' });
  try {
    const r = await api<{ sent: { channel: string; status: string; blockedReason: string | null }[] }>(
      `/api/loans/${String(route.params.id)}/notify`, { dealershipId: dealershipId.value, body: { notice } });
    note.result = r.sent.map((x) => `${x.channel === 'sms' ? 'Text' : 'Email'}: ${x.status === 'blocked' ? `not sent. ${BLOCK_REASONS[x.blockedReason ?? ''] ?? x.blockedReason}`
      : x.status === 'scheduled' ? 'scheduled after quiet hours' : 'on its way'}`).join(' ');
    await load();
  } catch (err) {
    note.error = (err instanceof ApiError && NOTIFY_ERRORS[err.code]) || "Couldn't send. Try again.";
  } finally {
    note.busy = '';
  }
}
const messageCols = [{ key: 'queued_at', label: 'When' }, { key: 'purpose', label: 'What' }, { key: 'to_address', label: 'To' }, { key: 'status', label: 'Status' }];

const TABS = { payments: 'Payments', schedule: 'Schedule', history: 'History' } as const;
const scheduleCols = [{ key: 'installment_no', label: '#' }, { key: 'due_date', label: 'Due' }, { key: 'amount_due', label: 'Amount', align: 'end' as const },
  { key: 'amount_paid', label: 'Paid', align: 'end' as const }, { key: 'status', label: 'Status' }, { key: 'late_fee_charged', label: 'Late fee', align: 'end' as const }];
const paymentCols = [{ key: 'receipt_number', label: 'Receipt' }, { key: 'effective_date', label: 'Date' }, { key: 'amount', label: 'Amount', align: 'end' as const },
  { key: 'method', label: 'Paid by' }, { key: 'received_by', label: 'Taken by' }, { key: 'print', label: '' }];
const activityCols = [{ key: 'occurred_at', label: 'When' }, { key: 'activity_type', label: 'What' }, { key: 'outcome', label: 'Outcome' },
  { key: 'promise', label: 'Promise' }, { key: 'note', label: 'Note' }, { key: 'collector', label: 'By' }];
const ledgerCols = [{ key: 'effective_date', label: 'Date' }, { key: 'txn_type', label: 'What' }, { key: 'principal_delta', label: 'Principal', align: 'end' as const },
  { key: 'interest_delta', label: 'Interest', align: 'end' as const }, { key: 'fees_delta', label: 'Fees', align: 'end' as const },
  { key: 'principal_balance_after', label: 'Balance', align: 'end' as const }, { key: 'memo', label: 'Note' }];
const signed = (v: string) => (v === '0.00' ? '' : v.startsWith('-') ? `− ${formatMoney(v.slice(1))}` : `+ ${formatMoney(v)}`);
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'loans' }" class="small">← Loans</RouterLink></div>
    <DsAlert v-if="loadError">{{ loadError }}</DsAlert>
    <template v-else-if="detail">
      <div class="d-flex flex-wrap align-items-center gap-3 mb-2">
        <h1 class="h2 mb-0">Loan {{ detail.loan.account_number }}</h1>
        <DsBadge v-bind="dpdTone(detail.loan.days_past_due, detail.loan.status)">
          {{ detail.loan.status !== 'active' ? LOAN_STATUS[detail.loan.status] : detail.loan.days_past_due ? `${detail.loan.days_past_due} days past due` : 'Current' }}
        </DsBadge>
      </div>
      <p class="fg-3 mb-6">
        <RouterLink :to="{ name: 'customer', params: { id: detail.loan.borrower_id } }">{{ detail.loan.borrower_name }}</RouterLink>
        · {{ vehicleName(detail.loan) }} · VIN <span class="id">{{ detail.loan.vin }}</span>
        · <RouterLink :to="{ name: 'deal', params: { id: detail.loan.deal_id } }">Deal {{ detail.loan.deal_number }}</RouterLink>
      </p>

      <div class="row g-4">
        <div class="col-12 lg:col-8 vstack gap-4">
          <DsCard v-if="detail.canTakePayment" title="Take a payment">
            <form class="vstack gap-3" @submit.prevent="takePayment">
              <div class="grid gap-4 md:grid-cols-4">
                <DsMoney v-model="pay.amount" label="Amount" :error="errors.amount" required
                  :hint="`Payment ${formatMoney(detail.loan.payment_amount)}${detail.payoff ? ` · payoff ${formatMoney(detail.payoff.total)}` : ''}`" />
                <DsSelect v-model="pay.method" label="Paid by" :options="LOAN_PAYMENT_METHODS" />
                <DsDate v-model="pay.date" label="Received" :max="today" :error="errors.effectiveDate" />
                <DsInput v-model="pay.reference" label="Check # / reference" :maxlength="50" />
              </div>
              <p class="small fg-3 mb-0">Pays late fees first, then interest to the day received, then principal.</p>
              <DsAlert v-if="pay.error">{{ pay.error }}</DsAlert>
              <DsAlert v-if="pay.notice" theme="success">{{ pay.notice }}</DsAlert>
              <div class="d-flex flex-wrap gap-2">
                <DsButton type="submit" icon="finalize" :loading="pay.busy">Take payment</DsButton>
                <DsButton v-if="detail.payoff" variant="text" theme="secondary" size="sm" @click="pay.amount = detail.payoff!.total">Payoff amount</DsButton>
                <DsButton v-if="pay.receiptId" variant="outline" icon="print" @click="pdf?.open(receiptUrl(pay.receiptId), 'Receipt')">Print receipt</DsButton>
              </div>
            </form>
          </DsCard>

          <DsCard v-if="detail.canCollect" title="Collections">
            <div class="vstack gap-4">
              <form v-if="detail.loan.status === 'active'" class="vstack gap-3" @submit.prevent="logActivity">
                <div class="grid gap-4 md:grid-cols-3">
                  <DsSelect v-model="log.activityType" label="What" :options="ACTIVITY_TYPES" />
                  <DsSelect v-model="log.contacted" label="Reached" :options="CONTACTED" />
                  <DsSelect v-model="log.outcome" label="Outcome" :options="OUTCOMES" />
                </div>
                <div v-if="log.outcome === 'promise'" class="grid gap-4 md:grid-cols-3">
                  <DsMoney v-model="log.amount" label="Promised amount" :error="logErrors['promise.amount'] ?? logErrors.promise" required />
                  <DsDate v-model="log.date" label="Will pay by" :min="today" :error="logErrors['promise.date']" required />
                </div>
                <DsInput v-model="log.note" label="Note" :maxlength="1000" :rows="2" />
                <DsAlert v-if="log.error">{{ log.error }}</DsAlert>
                <div><DsButton type="submit" variant="outline" :loading="log.busy">Save</DsButton></div>
              </form>
              <DsTable :columns="activityCols" :rows="detail.activities" row-key="id" empty="No calls or notes yet.">
                <template #cell-occurred_at="{ row }"><span class="text-nowrap">{{ formatMoment(row.occurred_at) }}</span></template>
                <template #cell-activity_type="{ row }">{{ ACTIVITY_TYPES[row.activity_type] ?? row.activity_type }}<span v-if="row.contacted && row.contacted !== 'borrower'" class="fg-3"> · {{ CONTACTED[row.contacted] }}</span></template>
                <template #cell-outcome="{ row }">{{ row.outcome ? OUTCOMES[row.outcome] ?? row.outcome : '' }}</template>
                <template #cell-promise="{ row }">
                  <span v-if="row.promise_status" class="text-nowrap">
                    {{ formatMoney(row.promised_amount) }} by {{ formatDate(row.promised_date) }}
                    <DsBadge v-bind="promiseTone(row.promise_status)" class="ms-1">{{ PROMISE_STATUS[row.promise_status] }}</DsBadge>
                  </span>
                </template>
              </DsTable>
            </div>
          </DsCard>

          <DsCard v-if="detail.canCollect" title="Texts and emails">
            <div class="vstack gap-4">
              <div class="d-flex flex-wrap align-items-center gap-2">
                <span>Texts about their account:</span>
                <DsBadge v-bind="messageTone(detail.textConsent?.granted ? 'sent' : detail.textConsent ? 'failed' : 'blocked')">
                  {{ detail.textConsent?.granted ? 'Agreed' : detail.textConsent ? 'Said no' : 'Not asked' }}
                </DsBadge>
                <span v-if="detail.textConsent" class="small fg-3">{{ formatMoment(detail.textConsent.at) }}</span>
                <DsButton v-if="!detail.textConsent?.granted" variant="text" size="sm" @click="setConsent(true)">They agreed</DsButton>
                <DsButton v-if="detail.textConsent?.granted !== false" variant="text" size="sm" theme="secondary" @click="setConsent(false)">They said no</DsButton>
              </div>
              <p class="small fg-3 mb-0">
                Reminders and past-due texts need their yes (receipts and emails don't).
                <template v-if="!detail.reachable.sms && !detail.reachable.email"> No mobile number or email on file: nothing can be sent.</template>
                <template v-else-if="!detail.reachable.sms"> No mobile number on file: email only.</template>
                <template v-else-if="!detail.reachable.email"> No email on file: texts only.</template>
              </p>
              <div class="d-flex flex-wrap gap-2">
                <DsButton v-for="(label, k) in NOTICES" :key="k" variant="outline" size="sm" :loading="note.busy === k"
                  :disabled="!!note.busy || (k === 'payment_receipt' && !detail.payments.length)" @click="sendNow(k)">Send {{ label.toLowerCase() }}</DsButton>
              </div>
              <DsAlert v-if="note.error" class="mb-0">{{ note.error }}</DsAlert>
              <DsAlert v-if="note.result" theme="info" class="mb-0">{{ note.result }}</DsAlert>
              <DsTable :columns="messageCols" :rows="detail.messages" row-key="id" empty="Nothing sent yet.">
                <template #cell-queued_at="{ row }"><span class="text-nowrap">{{ formatMoment(row.sent_at ?? row.queued_at) }}</span></template>
                <template #cell-purpose="{ row }">
                  {{ row.channel === 'sms' ? 'Text' : 'Email' }}: {{ NOTICES[row.purpose] ?? row.purpose }}
                  <span class="fg-3 small">{{ row.sent_by ? '(sent by staff)' : '(automatic)' }}</span>
                  <details class="small"><summary class="fg-3">Message</summary><div v-if="row.subject" class="fw-semibold">{{ row.subject }}</div><div style="white-space: pre-line">{{ row.body }}</div></details>
                </template>
                <template #cell-status="{ row }">
                  <DsBadge v-bind="messageTone(row.status)">{{ MESSAGE_STATUS[row.status] ?? row.status }}</DsBadge>
                  <div v-if="row.status === 'blocked'" class="small fg-3">{{ BLOCK_REASONS[row.blocked_reason ?? ''] ?? row.blocked_reason }}</div>
                  <div v-else-if="row.status === 'scheduled' && row.scheduled_for" class="small fg-3">After quiet hours: {{ formatMoment(row.scheduled_for) }}</div>
                  <div v-else-if="row.error_message" class="small fg-3">{{ row.error_message }}</div>
                </template>
              </DsTable>
            </div>
          </DsCard>

          <DsCard>
            <DsTabs v-model="tab" :tabs="TABS" label="Loan details">
              <DsTable v-if="tab === 'payments'" :columns="paymentCols" :rows="detail.payments" row-key="id" empty="No payments yet.">
                <template #cell-receipt_number="{ row }"><span class="id">{{ row.receipt_number }}</span><DsBadge v-if="row.reversed_at" theme="danger" variant="subtle" class="ms-2">Reversed</DsBadge></template>
                <template #cell-effective_date="{ row }">{{ formatDate(row.effective_date) }}</template>
                <template #cell-amount="{ row }">{{ formatMoney(row.amount) }}</template>
                <template #cell-method="{ row }">{{ LOAN_PAYMENT_METHODS[row.method as keyof typeof LOAN_PAYMENT_METHODS] ?? row.method }}<span v-if="row.processor_ref" class="fg-3"> #{{ row.processor_ref }}</span></template>
                <template #cell-print="{ row }">
                  <div class="d-flex justify-content-end gap-1">
                    <DsButton variant="text" size="sm" icon="print" @click="pdf?.open(receiptUrl(row.id), `Receipt ${row.receipt_number}`)">Receipt</DsButton>
                    <DsButton v-if="detail.canCollect && row.id === returnable" variant="text" size="sm" theme="danger" @click="Object.assign(ret, { paymentId: row.id, error: '' })">Returned</DsButton>
                  </div>
                </template>
              </DsTable>
              <form v-if="tab === 'payments' && ret.paymentId" class="vstack gap-3 border-top pt-3 mt-3" @submit.prevent="returnPayment">
                <p class="mb-0">The payment comes off the loan, its entry is reversed, and the customer owes it again.</p>
                <div class="grid gap-4 md:grid-cols-3">
                  <DsInput v-model="ret.reason" label="Why it came back" placeholder="NSF, stop payment, chargeback…" :maxlength="200" required />
                  <DsMoney v-model="ret.fee" label="Returned-payment fee" hint="Leave empty for none." />
                </div>
                <DsAlert v-if="ret.error">{{ ret.error }}</DsAlert>
                <div class="d-flex gap-2">
                  <DsButton type="submit" theme="danger" :loading="ret.busy">Return payment</DsButton>
                  <DsButton variant="text" theme="secondary" @click="ret.paymentId = ''">Cancel</DsButton>
                </div>
              </form>
              <DsTable v-else-if="tab === 'schedule'" :columns="scheduleCols" :rows="detail.schedule" row-key="installment_no">
                <template #cell-due_date="{ row }">{{ formatDate(row.due_date) }}</template>
                <template #cell-amount_due="{ row }">{{ formatMoney(row.amount_due) }}</template>
                <template #cell-amount_paid="{ row }">{{ row.amount_paid === '0.00' ? '' : formatMoney(row.amount_paid) }}</template>
                <template #cell-status="{ row }">
                  <DsBadge v-bind="scheduleTone(row.status)">{{ SCHEDULE_STATUS[row.status] ?? row.status }}</DsBadge>
                </template>
                <template #cell-late_fee_charged="{ row }">{{ row.late_fee_charged && row.late_fee_charged !== '0.00' ? formatMoney(row.late_fee_charged) : '' }}</template>
              </DsTable>
              <DsTable v-else :columns="ledgerCols" :rows="detail.ledger" row-key="id">
                <template #cell-effective_date="{ row }">{{ formatDate(row.effective_date) }}</template>
                <template #cell-txn_type="{ row }">{{ LEDGER_TYPES[row.txn_type] ?? row.txn_type }}</template>
                <template #cell-principal_delta="{ row }">{{ signed(row.principal_delta) }}</template>
                <template #cell-interest_delta="{ row }">{{ signed(row.interest_delta) }}</template>
                <template #cell-fees_delta="{ row }">{{ signed(row.fees_delta) }}</template>
                <template #cell-principal_balance_after="{ row }">{{ formatMoney(row.principal_balance_after) }}</template>
              </DsTable>
            </DsTabs>
          </DsCard>
        </div>

        <div class="col-12 lg:col-4 vstack gap-4">
          <DsCard title="Balance">
            <dl class="vstack gap-2 mb-0">
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Principal</dt><dd class="mb-0">{{ formatMoney(detail.loan.principal_balance) }}</dd></div>
              <div v-if="detail.loan.fees_due !== '0.00'" class="d-flex justify-content-between gap-3"><dt class="fw-normal">Fees owed</dt><dd class="mb-0">{{ formatMoney(detail.loan.fees_due) }}</dd></div>
              <template v-if="detail.payoff">
                <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Interest to today</dt><dd class="mb-0">{{ formatMoney(detail.payoff.interest) }}</dd></div>
                <div class="d-flex justify-content-between gap-3 fw-semibold border-top pt-2"><dt>Payoff today</dt><dd class="mb-0">{{ formatMoney(detail.payoff.total) }}</dd></div>
              </template>
              <div v-if="detail.loan.next_due_date" class="d-flex justify-content-between gap-3 border-top pt-2">
                <dt class="fw-normal">Next due</dt><dd class="mb-0">{{ formatMoney(detail.loan.payment_amount) }} on {{ formatDate(detail.loan.next_due_date) }}</dd>
              </div>
              <div v-if="detail.loan.closed_at" class="d-flex justify-content-between gap-3 border-top pt-2"><dt class="fw-normal">Closed</dt><dd class="mb-0">{{ formatDate(detail.loan.closed_at) }}</dd></div>
            </dl>
          </DsCard>
          <DsCard title="Terms">
            <dl class="vstack gap-2 mb-0">
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Amount financed</dt><dd class="mb-0">{{ formatMoney(detail.loan.principal) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">APR</dt><dd class="mb-0">{{ detail.loan.apr }} %</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Payments</dt><dd class="mb-0">{{ detail.loan.number_of_payments }} × {{ formatMoney(detail.loan.payment_amount) }}, {{ FREQUENCY[detail.loan.payment_frequency] }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Contract date</dt><dd class="mb-0">{{ formatDate(detail.loan.contract_date) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Last payment</dt><dd class="mb-0">{{ formatDate(detail.loan.maturity_date) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Finance charge</dt><dd class="mb-0">{{ formatMoney(detail.loan.finance_charge) }}</dd></div>
              <div v-if="detail.loan.late_fee_amount" class="d-flex justify-content-between gap-3">
                <dt class="fw-normal">Late fee</dt><dd class="mb-0">{{ formatMoney(detail.loan.late_fee_amount) }} after {{ detail.loan.late_fee_grace_days ?? 0 }} days</dd>
              </div>
            </dl>
          </DsCard>
          <DsCard v-if="canPrintContract" title="Paperwork">
            <div class="d-flex flex-wrap gap-2">
              <DsButton variant="outline" icon="print" @click="pdf?.open(dealDocUrl('installment_contract'), 'Installment contract')">Installment contract</DsButton>
              <DsButton variant="outline" @click="pdf?.open(dealDocUrl('payment_schedule'), 'Payment schedule')">Payment schedule</DsButton>
            </div>
          </DsCard>
        </div>
      </div>
      <PdfPreview ref="pdf" />
    </template>
  </AppShell>
</template>
