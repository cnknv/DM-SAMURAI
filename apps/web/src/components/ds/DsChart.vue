<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Chart.js wrapper: bar, line and pie charts (register more controllers here when a screen needs them).
     Colours follow the light/dark theme; `label` is read by screen readers in place of the canvas. -->
<script setup lang="ts">
import {
  ArcElement, BarController, BarElement, PieController, CategoryScale, Chart, Legend, LinearScale, LineController, LineElement, PointElement, Tooltip,
  type ChartData, type ChartOptions,
} from 'chart.js';
import { onBeforeUnmount, onMounted, useTemplateRef, watch } from 'vue';
import { theme } from '../../theme';

Chart.register(ArcElement, PieController, BarController, BarElement, LineController, LineElement, PointElement, CategoryScale, LinearScale, Tooltip, Legend);

const props = defineProps<{ data: ChartData<'bar' | 'line' | 'pie'>; options?: ChartOptions<'bar'> | ChartOptions<'pie'>;
  label: string; height?: string; type?: 'bar' | 'pie' }>();
const canvas = useTemplateRef<HTMLCanvasElement>('canvas');
let chart: Chart | null = null;

function draw() {
  chart?.destroy();
  if (!canvas.value) return;
  const css = getComputedStyle(document.body);
  const text = css.color;
  const grid = css.getPropertyValue('--bs-border-color').trim() || 'rgba(128,128,128,.25)';
  Chart.defaults.color = text;
  Chart.defaults.font.family = css.fontFamily;
  if (props.type === 'pie') {
    // slices are separated by the card's own colour
    const surface = css.getPropertyValue('--bs-bg-1').trim() || css.backgroundColor;
    chart = new Chart(canvas.value, {
      type: 'pie',
      data: { ...props.data, datasets: props.data.datasets.map((d) => ({ ...d, borderColor: surface, borderWidth: 2 })) } as ChartData<'pie'>,
      options: { responsive: true, maintainAspectRatio: false, animation: false, ...(props.options as ChartOptions<'pie'>) },
    });
    return;
  }
  chart = new Chart(canvas.value, {
    type: 'bar',
    data: props.data as ChartData<'bar'>,
    options: {
      responsive: true, maintainAspectRatio: false, animation: false,
      ...(props.options as ChartOptions<'bar'>),
      scales: Object.fromEntries(Object.entries((props.options as ChartOptions<'bar'>)?.scales ?? { x: {}, y: {} })
        .map(([k, v]) => [k, { ...v, grid: { color: grid, ...v?.grid }, border: { color: grid } }])),
    },
  });
}
onMounted(draw);
watch(() => [props.data, props.options, theme.value], draw, { deep: true });
onBeforeUnmount(() => chart?.destroy());
</script>

<template>
  <div :style="{ position: 'relative', height: height ?? '16rem' }">
    <canvas ref="canvas" role="img" :aria-label="label" />
  </div>
</template>
