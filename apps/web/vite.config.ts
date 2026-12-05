// SPDX-License-Identifier: AGPL-3.0-or-later
import { fileURLToPath } from 'node:url';
import vue from '@vitejs/plugin-vue';
import { defineConfig } from 'vite';

// Bootstrap 6's Sass emits `--bg-1`; its release build (and its JS) use `--bs-bg-1`.
// Bootstrap's PostCSS step isn't shipped on npm, so do the same rename for our theme file.
// Our own --dms-* properties keep their names.
const unprefixed = /--(?!bs-|dms-)([\w-]+)/g;
const bootstrapVarPrefix = {
  postcssPlugin: 'bootstrap-var-prefix',
  Once(root: { source?: { input: { file?: string } } }) {
    if (!root.source?.input.file?.endsWith('dm-samurai.scss')) return;
    (root as any).walkDecls((d: any) => {
      d.prop = d.prop.replace(unprefixed, '--bs-$1');
      d.value = d.value.replace(unprefixed, '--bs-$1');
    });
    (root as any).walkAtRules('property', (a: any) => {
      a.params = a.params.replace(unprefixed, '--bs-$1');
    });
  },
};

export default defineConfig({
  plugins: [vue()],
  css: {
    preprocessorOptions: {
      scss: { loadPaths: [fileURLToPath(new URL('node_modules/bootstrap/scss', import.meta.url))] },
    },
    postcss: { plugins: [bootstrapVarPrefix] },
  },
  build: {
    outDir: '../api/public',
    emptyOutDir: true,
    // Bootstrap 6 alpha 2's browsers; all support light-dark(), so don't polyfill it
    target: ['chrome123', 'edge123', 'firefox120', 'safari26'],
  },
  server: {
    proxy: { '/api': 'http://localhost:3000', '/healthz': 'http://localhost:3000' },
  },
});
