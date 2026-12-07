<script setup>
import { computed } from 'vue'
import { RouterLink, RouterView, useRoute, useRouter } from 'vue-router'
import { currentUser, logout } from '../api'

const route = useRoute()
const router = useRouter()

// 七个功能区（决策 70）。
const nav = [
  { to: '/dashboard', label: '统计概览' },
  { to: '/resources', label: '资源管理' },
  { to: '/pending', label: '上传审核' },
  { to: '/trash', label: '回收站' },
  { to: '/consistency', label: '差异校准' },
  { to: '/audit', label: '操作日志' },
  { to: '/users', label: '用户管理' },
]

const user = computed(() => currentUser())
const title = computed(() => route.meta.title || '')
const subtitle = computed(() => route.meta.subtitle || '')

async function signOut() {
  await logout()
  router.replace('/login')
}
</script>

<template>
  <div class="layout">
    <aside class="sidebar">
      <div class="brand">
        <span class="brand-name">NutVault</span>
        <span class="brand-tag">管理</span>
      </div>

      <nav class="nav">
        <RouterLink v-for="item in nav" :key="item.to" :to="item.to" class="nav-item">
          {{ item.label }}
        </RouterLink>
      </nav>

      <div class="account">
        <div class="account-name">{{ user?.username }}</div>
        <button class="ghost" @click="signOut">退出</button>
      </div>
    </aside>

    <main class="content">
      <header class="topbar">
        <div>
          <h1>{{ title }}</h1>
          <p v-if="subtitle" class="muted">{{ subtitle }}</p>
        </div>
      </header>

      <div class="body">
        <RouterView />
      </div>
    </main>
  </div>
</template>

<style scoped>
.layout {
  display: flex;
  min-height: 100%;
}

.sidebar {
  display: flex;
  flex-direction: column;
  width: 200px;
  flex-shrink: 0;
  padding: var(--space-4) var(--space-3);
  border-right: 1px solid var(--color-border);
  background: var(--color-surface);
}

.brand {
  display: flex;
  align-items: baseline;
  gap: var(--space-2);
  padding: var(--space-2) var(--space-2) var(--space-4);
}

.brand-name {
  font-size: 17px;
  font-weight: 600;
  letter-spacing: 0.5px;
}

.brand-tag {
  color: var(--color-text-muted);
  font-size: 12px;
}

.nav {
  display: flex;
  flex-direction: column;
  gap: 2px;
  flex: 1;
}

.nav-item {
  padding: 8px 10px;
  border-radius: var(--radius);
  color: var(--color-text);
  font-size: 14px;
}

.nav-item:hover {
  background: var(--color-bg);
  color: var(--color-text);
}

.nav-item.router-link-active {
  background: #eef2ff;
  color: var(--color-primary);
  font-weight: 500;
}

.account {
  display: flex;
  align-items: center;
  gap: var(--space-2);
  padding-top: var(--space-3);
  border-top: 1px solid var(--color-border);
}

.account-name {
  flex: 1;
  overflow: hidden;
  color: var(--color-text-muted);
  font-size: 13px;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.account button {
  padding: 4px 8px;
  font-size: 13px;
}

.content {
  display: flex;
  flex-direction: column;
  flex: 1;
  min-width: 0;
}

.topbar {
  padding: var(--space-4) var(--space-5);
  border-bottom: 1px solid var(--color-border);
  background: var(--color-surface);
}

.topbar h1 {
  font-size: 18px;
}

.topbar p {
  margin: 2px 0 0;
  font-size: 13px;
}

.body {
  flex: 1;
  padding: var(--space-5);
}

/* 窄屏时侧边栏变成顶部横向导航。 */
@media (max-width: 900px) {
  .layout {
    flex-direction: column;
  }

  .sidebar {
    width: 100%;
    padding: var(--space-2) var(--space-3);
    border-right: none;
    border-bottom: 1px solid var(--color-border);
  }

  .brand {
    padding: var(--space-1) var(--space-2);
  }

  .nav {
    flex-direction: row;
    overflow-x: auto;
    gap: var(--space-1);
    padding-bottom: var(--space-1);
  }

  .nav-item {
    white-space: nowrap;
  }

  .account {
    display: none;
  }

  .body {
    padding: var(--space-4) var(--space-3);
  }
}
</style>
