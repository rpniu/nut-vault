<script setup>
import { RouterView } from 'vue-router'
import { toastState } from './toast'
</script>

<template>
  <RouterView />

  <TransitionGroup name="toast" tag="div" class="toasts" aria-live="polite">
    <div
      v-for="item in toastState.items"
      :key="item.id"
      class="toast"
      :class="item.type"
    >
      <span class="toast-dot"></span>
      <span class="toast-text">{{ item.message }}</span>
    </div>
  </TransitionGroup>
</template>

<style scoped>
.toasts {
  position: fixed;
  right: var(--space-5);
  bottom: var(--space-5);
  display: flex;
  flex-direction: column;
  gap: var(--space-2);
  z-index: 60;
  pointer-events: none;
}

.toast {
  display: inline-flex;
  align-items: center;
  gap: 10px;
  min-width: 220px;
  max-width: 380px;
  padding: 11px 16px;
  border: 1px solid var(--glass-border);
  border-radius: 14px;
  background: var(--glass-bg);
  backdrop-filter: var(--glass-blur);
  -webkit-backdrop-filter: var(--glass-blur);
  box-shadow: var(--shadow-lg);
  color: var(--color-text);
  font-size: 13.5px;
  font-weight: 500;
  pointer-events: auto;
}

.toast-dot {
  width: 8px;
  height: 8px;
  border-radius: 999px;
  background: var(--color-primary);
  flex-shrink: 0;
}

.toast.error .toast-dot {
  background: var(--color-danger);
}

.toast.success .toast-dot {
  background: var(--color-success);
}

.toast-enter-active,
.toast-leave-active {
  transition: opacity 0.22s var(--ease), transform 0.22s var(--ease);
}

.toast-enter-from,
.toast-leave-to {
  opacity: 0;
  transform: translateY(10px) scale(0.97);
}
</style>
