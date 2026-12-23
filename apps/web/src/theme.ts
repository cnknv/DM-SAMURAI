// SPDX-License-Identifier: AGPL-3.0-or-later
// Light/dark theme (dark by default), as in the design system demos: data-bs-theme on <html>, remembered in localStorage.
// index.html applies the saved choice before the app loads, so there's no flash of the wrong theme.
import { ref, watch } from 'vue';

export type Theme = 'light' | 'dark';

export const theme = ref<Theme>(document.documentElement.getAttribute('data-bs-theme') === 'dark' ? 'dark' : 'light');

watch(theme, (t) => {
  document.documentElement.setAttribute('data-bs-theme', t);
  try {
    localStorage.setItem('dms-theme', t);
  } catch {
    // private mode / storage disabled: the choice just isn't remembered
  }
});
