// SPDX-License-Identifier: AGPL-3.0-or-later
import { createRouter, createWebHistory } from 'vue-router';
import { api } from './api';
import { isOwner, loadMe } from './session';
import UsersView from './views/admin/UsersView.vue';
import InventoryAddView from './views/inventory/InventoryAddView.vue';
import InventoryListView from './views/inventory/InventoryListView.vue';
import InventoryUnitView from './views/inventory/InventoryUnitView.vue';
import HomeView from './views/HomeView.vue';
import NotFoundView from './views/NotFoundView.vue';
import PasswordView from './views/PasswordView.vue';
import ProfileView from './views/ProfileView.vue';
import SetPasswordView from './views/SetPasswordView.vue';
import SetupView from './views/SetupView.vue';
import SignInView from './views/SignInView.vue';
import TwoFactorView from './views/TwoFactorView.vue';

declare module 'vue-router' {
  interface RouteMeta { public?: boolean; title?: string; ownersOnly?: boolean }
}

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', name: 'home', component: HomeView, meta: { title: 'Home' } },
    { path: '/setup', name: 'setup', component: SetupView, meta: { public: true, title: 'Set up DM Samurai' } },
    { path: '/sign-in', name: 'sign-in', component: SignInView, meta: { public: true, title: 'Sign in' } },
    { path: '/account/profile', name: 'profile', component: ProfileView, meta: { title: 'Personal info' } },
    { path: '/account/password', name: 'password', component: PasswordView, meta: { title: 'Change password' } },
    { path: '/inventory', name: 'inventory', component: InventoryListView, meta: { title: 'Inventory' } },
    { path: '/inventory/new', name: 'inventory-add', component: InventoryAddView, meta: { title: 'Add vehicle' } },
    { path: '/inventory/:id', name: 'inventory-unit', component: InventoryUnitView, meta: { title: 'Vehicle' } },
    { path: '/admin/users', name: 'admin-users', component: UsersView, meta: { title: 'Users', ownersOnly: true } },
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
  if (to.meta.ownersOnly && !isOwner.value) return { name: 'home' };
  return true;
});

router.afterEach((to) => {
  document.title = to.meta.title ? `${to.meta.title} · DM Samurai` : 'DM Samurai';
});
