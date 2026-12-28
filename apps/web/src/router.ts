// SPDX-License-Identifier: AGPL-3.0-or-later
import { createRouter, createWebHistory } from 'vue-router';
import { api } from './api';
import { deptOff, isAdmin, isOwner, loadMe } from './session';
import RooftopsView from './views/admin/RooftopsView.vue';
import IntegrationsView from './views/rooftops/IntegrationsView.vue';
import PaperworkView from './views/rooftops/PaperworkView.vue';
import RooftopView from './views/rooftops/RooftopView.vue';
import UsersView from './views/admin/UsersView.vue';
import CustomersView from './views/customers/CustomersView.vue';
import InboxView from './views/inbox/InboxView.vue';
import CustomerView from './views/customers/CustomerView.vue';
import DealsView from './views/deals/DealsView.vue';
import DealView from './views/deals/DealView.vue';
import NewDealView from './views/deals/NewDealView.vue';
import LoansView from './views/loans/LoansView.vue';
import LoanView from './views/loans/LoanView.vue';
import NewRoView from './views/service/NewRoView.vue';
import RepairOrderView from './views/service/RepairOrderView.vue';
import ServiceView from './views/service/ServiceView.vue';
import PartsView from './views/service/PartsView.vue';
import SuppliersView from './views/service/SuppliersView.vue';
import AppointmentsView from './views/service/AppointmentsView.vue';
import AppointmentLinkView from './views/service/AppointmentLinkView.vue';
import VisitLinkView from './views/customers/VisitLinkView.vue';
import EstimateLinkView from './views/service/EstimateLinkView.vue';
import BookView from './views/service/BookView.vue';
import InventoryAddView from './views/inventory/InventoryAddView.vue';
import InventoryListView from './views/inventory/InventoryListView.vue';
import InventoryUnitView from './views/inventory/InventoryUnitView.vue';
import ForgotPasswordView from './views/ForgotPasswordView.vue';
import HomeView from './views/HomeView.vue';
import NotFoundView from './views/NotFoundView.vue';
import PasswordView from './views/PasswordView.vue';
import ProfileView from './views/ProfileView.vue';
import SetPasswordView from './views/SetPasswordView.vue';
import SetupView from './views/SetupView.vue';
import SignInView from './views/SignInView.vue';
import TwoFactorView from './views/TwoFactorView.vue';
import ReportsView from './views/reports/ReportsView.vue';
import TitlesView from './views/titles/TitlesView.vue';
import AccountingView from './views/reports/AccountingView.vue';

declare module 'vue-router' {
  interface RouteMeta { public?: boolean; title?: string; ownersOnly?: boolean; adminsOnly?: boolean; dept?: 'sales' | 'service' }
}

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', name: 'home', component: HomeView, meta: { title: 'Home' } },
    { path: '/setup', name: 'setup', component: SetupView, meta: { public: true, title: 'Set up DM Samurai' } },
    { path: '/sign-in', name: 'sign-in', component: SignInView, meta: { public: true, title: 'Sign in' } },
    { path: '/account/profile', name: 'profile', component: ProfileView, meta: { title: 'Personal info' } },
    { path: '/account/password', name: 'password', component: PasswordView, meta: { title: 'Change password' } },
    { path: '/inventory', name: 'inventory', component: InventoryListView, meta: { dept: 'sales', title: 'Inventory' } },
    { path: '/inventory/new', name: 'inventory-add', component: InventoryAddView, meta: { dept: 'sales', title: 'Add vehicle' } },
    { path: '/inventory/:id', name: 'inventory-unit', component: InventoryUnitView, meta: { dept: 'sales', title: 'Vehicle' } },
    { path: '/customers', name: 'customers', component: CustomersView, meta: { title: 'Customers' } },
    { path: '/customers/new', redirect: { name: 'lead-add' } }, // people become customers by buying or visiting
    { path: '/customers/:id', name: 'customer', component: CustomerView, meta: { title: 'Customer' } },
    { path: '/appointments', name: 'appointments', component: AppointmentsView, meta: { title: 'Appointments' } },
    { path: '/leads', name: 'leads', component: CustomersView, meta: { dept: 'sales', title: 'Leads' } },
    { path: '/leads/new', name: 'lead-add', component: CustomerView, meta: { dept: 'sales', title: 'Add lead' } },
    { path: '/leads/:id', name: 'lead', component: CustomerView, meta: { dept: 'sales', title: 'Lead' } },
    { path: '/inbox', name: 'inbox', component: InboxView, meta: { title: 'Inbox' } },
    { path: '/deals', name: 'deals', component: DealsView, meta: { dept: 'sales', title: 'Deals' } },
    { path: '/titles', name: 'titles', component: TitlesView, meta: { dept: 'sales', title: 'Titles & tags' } },
    { path: '/deals/new', name: 'deal-add', component: NewDealView, meta: { dept: 'sales', title: 'Start a deal' } },
    { path: '/deals/:id', name: 'deal', component: DealView, meta: { dept: 'sales', title: 'Deal' } },
    { path: '/loans', name: 'loans', component: LoansView, meta: { dept: 'sales', title: 'Loans' } },
    { path: '/loans/:id', name: 'loan', component: LoanView, meta: { dept: 'sales', title: 'Loan' } },
    { path: '/service', name: 'service', component: ServiceView, meta: { dept: 'service', title: 'Service' } },
    { path: '/service/parts', name: 'service-parts', component: PartsView, meta: { dept: 'service', title: 'Parts' } },
    { path: '/service/appointments', redirect: { name: 'appointments' } }, // moved under CRM
    { path: '/service/suppliers', name: 'service-suppliers', component: SuppliersView, meta: { dept: 'service', title: 'Suppliers' } },
    { path: '/service/new', name: 'service-add', component: NewRoView, meta: { dept: 'service', title: 'New repair order' } },
    { path: '/service/:id', name: 'service-ro', component: RepairOrderView, meta: { dept: 'service', title: 'Repair order' } },
    { path: '/reports', name: 'reports', component: ReportsView, meta: { title: 'Reports' } },
    { path: '/accounting', name: 'accounting', component: AccountingView, meta: { title: 'Accounting export' } },
    { path: '/rooftop', name: 'rooftop', component: RooftopView, meta: { title: 'Rooftop', adminsOnly: true } },
    { path: '/rooftop/integrations', name: 'rooftop-integrations', component: IntegrationsView, meta: { title: 'Integrations', ownersOnly: true } },
    { path: '/rooftop/paperwork', name: 'rooftop-paperwork', component: PaperworkView, meta: { dept: 'sales', title: 'Paperwork', adminsOnly: true } },
    { path: '/admin/rooftops', name: 'admin-rooftops', component: RooftopsView, meta: { title: 'Rooftops', ownersOnly: true } },
    { path: '/admin/users', name: 'admin-users', component: UsersView, meta: { title: 'Users', adminsOnly: true } },
    { path: '/book/:dealershipId', name: 'book', component: BookView, meta: { public: true, title: 'Book service' } },
    { path: '/appointment/:token', name: 'appointment-link', component: AppointmentLinkView, meta: { public: true, title: 'Your appointment' } },
    { path: '/visit/:token', name: 'visit-link', component: VisitLinkView, meta: { public: true, title: 'Your visit' } },
    { path: '/estimate/:token', name: 'estimate-link', component: EstimateLinkView, meta: { public: true, title: 'Your estimate' } },
    { path: '/forgot-password', name: 'forgot-password', component: ForgotPasswordView, meta: { public: true, title: 'Forgot password' } },
    { path: '/set-password', name: 'set-password', component: SetPasswordView, meta: { public: true, title: 'Set your password' } },
    { path: '/two-factor', name: 'two-factor', component: TwoFactorView, meta: { title: 'Two-factor sign-in' } },
    { path: '/:path(.*)*', name: 'not-found', component: NotFoundView, meta: { public: true, title: 'Not found' } },
  ],
});

let setupNeeded: boolean | undefined;
export const markSetupDone = () => { setupNeeded = false; };

router.beforeEach(async (to) => {
  setupNeeded ??= await api('/api/setup').then(() => true, () => false);
  if (setupNeeded) return to.name === 'setup' || { name: 'setup' };
  if (to.name === 'setup') return { name: 'home' };
  if (to.meta.public) return true;
  if (!(await loadMe())) return { name: 'sign-in', query: to.fullPath === '/' ? {} : { next: to.fullPath } };
  if ((to.meta.ownersOnly && !isOwner.value) || (to.meta.adminsOnly && !isAdmin.value) || deptOff(to.meta.dept)) return { name: 'home' };
  return true;
});

router.afterEach((to) => {
  document.title = to.meta.title ? `${to.meta.title} · DM Samurai` : 'DM Samurai';
});
