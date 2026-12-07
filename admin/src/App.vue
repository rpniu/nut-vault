<script setup>
import { RouterView } from 'vue-router'
import { toastState } from './toast'
</script>

<template>
  <RouterView />

  <div class="toasts">
    <div
      v-for="item in toastState.items"
      :key="item.id"
      class="toast"
      :class="item.type"
    >
      {{ item.message }}
    </div>
  </div>
</template>

<style scoped>
.toasts {
  position: fixed;
  right: var(--space-5);
  bottom: var(--space-5);
  display: flex;
  flex-direction: column;
  gap: var(--space-2);
  z-index: 50;
}

.toast {
  min-width: 200px;
  max-width: 360px;
  padding: 10px 14px;
  border: 1px solid var(--color-border);
  border-left: 3px solid var(--color-primary);
  border-radius: var(--radius);
  background: var(--color-surface);
  box-shadow: 0 4px 12px rgba(15, 23, 42, 0.12);
  font-size: 13px;
}

.toast.error {
  border-left-color: var(--color-danger);
  color: var(--color-danger);
}

.toast.success {
  border-left-color: var(--color-success);
  color: var(--color-success);
}
</style>
