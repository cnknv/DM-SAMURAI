<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Button look comes from the parent (variant/theme/size fall through to DsButton). -->
<script setup lang="ts">
import { theme } from '../theme';
import DsButton from './ds/DsButton.vue';
</script>

<template>
  <DsButton @click="theme = theme === 'dark' ? 'light' : 'dark'">
    {{ theme === 'dark' ? 'Light theme' : 'Dark theme' }}
  </DsButton>
</template>
