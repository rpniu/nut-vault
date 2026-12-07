<script setup>
import { useRoute } from 'vue-router'

const route = useRoute()
</script>

<template>
  <div class="card">
    <h2>{{ route.meta.title }}</h2>
    <p class="muted">{{ route.meta.subtitle }}</p>
  </div>
</template>

<style scoped>
h2 {
  font-size: 16px;
}

p {
  margin: var(--space-2) 0 0;
}
</style>
