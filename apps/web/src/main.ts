// SPDX-License-Identifier: AGPL-3.0-or-later
// Brand fonts, served by our own server (no Google Fonts: nothing phones home).
import '@fontsource/barlow/400.css';
import '@fontsource/barlow/500.css';
import '@fontsource/barlow/600.css';
import '@fontsource/chakra-petch/600.css';
import '@fontsource/chakra-petch/700.css';
import '@fontsource/chakra-petch/700-italic.css';
import '@fontsource/ibm-plex-mono/500.css';
import { createApp } from 'vue';
import App from './App.vue';
import { router } from './router';
import './styles/dm-samurai.scss';

createApp(App).use(router).mount('#app');
