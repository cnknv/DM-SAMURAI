<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One BHPH loan: what's owed and the payoff today, taking a payment (with its receipt), the schedule and the history. -->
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
import { formatDate, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, myRoles } from '../../session';
import { vehicleName } from '../inventory/inventory';
import { dpdTone, FREQUENCY, LEDGER_TYPES, LOAN_PAYMENT_METHODS, LOAN_STATUS, SCHEDULE_STATUS, scheduleTone } from './loan';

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
  payoff: { date: string; principal: string; interest: string; fees: string; total: string } | null;
  canTakePayment: boolean;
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

const TABS = { payments: 'Payments', schedule: 'Schedule', history: 'History' } as const;
const scheduleCols = [{ key: 'installment_no', label: '#' }, { key: 'due_date', label: 'Due' }, { key: 'amount_due', label: 'Amount', align: 'end' as const },
  { key: 'amount_paid', label: 'Paid', align: 'end' as const }, { key: 'status', label: 'Status' }, { key: 'late_fee_charged', label: 'Late fee', align: 'end' as const }];
const paymentCols = [{ key: 'receipt_number', label: 'Receipt' }, { key: 'effective_date', label: 'Date' }, { key: 'amount', label: 'Amount', align: 'end' as const },
  { key: 'method', label: 'Paid by' }, { key: 'received_by', label: 'Taken by' }, { key: 'print', label: '' }];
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

          <DsCard>
            <DsTabs v-model="tab" :tabs="TABS" label="Loan details">
              <DsTable v-if="tab === 'payments'" :columns="paymentCols" :rows="detail.payments" row-key="id" empty="No payments yet.">
                <template #cell-receipt_number="{ row }"><span class="id">{{ row.receipt_number }}</span><DsBadge v-if="row.reversed_at" theme="danger" variant="subtle" class="ms-2">Reversed</DsBadge></template>
                <template #cell-effective_date="{ row }">{{ formatDate(row.effective_date) }}</template>
                <template #cell-amount="{ row }">{{ formatMoney(row.amount) }}</template>
                <template #cell-method="{ row }">{{ LOAN_PAYMENT_METHODS[row.method as keyof typeof LOAN_PAYMENT_METHODS] ?? row.method }}<span v-if="row.processor_ref" class="fg-3"> #{{ row.processor_ref }}</span></template>
                <template #cell-print="{ row }"><DsButton variant="text" size="sm" icon="print" @click="pdf?.open(receiptUrl(row.id), `Receipt ${row.receipt_number}`)">Receipt</DsButton></template>
              </DsTable>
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
