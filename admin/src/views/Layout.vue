<script setup>
import { computed } from 'vue'
import { RouterLink, RouterView, useRoute, useRouter } from 'vue-router'
import { currentUser, logout } from '../api'

const route = useRoute()
const router = useRouter()

// 七个功能区（决策 70）。
const nav = [
  { to: '/dashboard', label: '统计概览', icon: 'dashboard' },
  { to: '/resources', label: '资源管理', icon: 'folder' },
  { to: '/pending', label: '上传审核', icon: 'review' },
  { to: '/trash', label: '回收站', icon: 'trash' },
  { to: '/consistency', label: '差异校准', icon: 'sync' },
  { to: '/audit', label: '操作日志', icon: 'log' },
  { to: '/users', label: '用户管理', icon: 'users' },
]

const user = computed(() => currentUser())
const userInitial = computed(() => (user.value?.username || 'A').slice(0, 1).toUpperCase())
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
        <span class="brand-mark brand-logo" aria-hidden="true">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z" />
            <path d="m3.3 7 8.7 5 8.7-5" />
            <path d="M12 22V12" />
          </svg>
        </span>
        <span class="brand-name">NutVault</span>
        <span class="tag neutral brand-tag">管理</span>
      </div>

      <div class="nav-label">控制台</div>
      <nav class="nav" aria-label="管理导航">
        <RouterLink v-for="item in nav" :key="item.to" :to="item.to" class="nav-item">
          <svg v-if="item.icon === 'dashboard'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <rect x="3" y="3" width="7" height="7" rx="1.8" />
            <rect x="14" y="3" width="7" height="7" rx="1.8" />
            <rect x="3" y="14" width="7" height="7" rx="1.8" />
            <rect x="14" y="14" width="7" height="7" rx="1.8" />
          </svg>
          <svg v-else-if="item.icon === 'folder'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z" />
          </svg>
          <svg v-else-if="item.icon === 'review'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M9 11l3 3L22 4" />
            <path d="M21 12v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11" />
          </svg>
          <svg v-else-if="item.icon === 'trash'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M3 6h18" />
            <path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6" />
            <path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2" />
          </svg>
          <svg v-else-if="item.icon === 'sync'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M21 12a9 9 0 0 0-9-9 9.75 9.75 0 0 0-6.74 2.74L3 8" />
            <path d="M3 3v5h5" />
            <path d="M3 12a9 9 0 0 0 9 9 9.75 9.75 0 0 0 6.74-2.74L21 16" />
            <path d="M16 16h5v5" />
          </svg>
          <svg v-else-if="item.icon === 'log'" class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z" />
            <path d="M14 2v6h6" />
            <path d="M8 13h8" />
            <path d="M8 17h5" />
          </svg>
          <svg v-else class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2" />
            <circle cx="9" cy="7" r="4" />
            <path d="M22 21v-2a4 4 0 0 0-3-3.87" />
            <path d="M16 3.13a4 4 0 0 1 0 7.75" />
          </svg>
          <span>{{ item.label }}</span>
        </RouterLink>
      </nav>

      <div class="account">
        <span class="avatar" aria-hidden="true">{{ userInitial }}</span>
        <div class="account-meta">
          <div class="account-name">{{ user?.username }}</div>
          <div class="account-role">管理员</div>
        </div>
        <button class="ghost sm" @click="signOut">退出</button>
      </div>
    </aside>

    <main class="content">
      <header class="topbar">
        <div class="topbar-inner">
          <h1>{{ title }}</h1>
          <p v-if="subtitle" class="muted">{{ subtitle }}</p>
        </div>
      </header>

      <div class="body">
        <div class="body-inner">
          <RouterView />
        </div>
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
  position: sticky;
  top: 0;
  display: flex;
  flex-direction: column;
  width: 236px;
  height: 100vh;
  flex-shrink: 0;
  padding: 18px 12px 12px;
  border-right: 1px solid var(--color-border);
  background: var(--color-sidebar);
}

.brand {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 0 8px 18px;
}

.brand-logo {
  width: 30px;
  height: 30px;
  border-radius: 9px;
  box-shadow: 0 4px 12px rgba(0, 104, 224, 0.25);
}

.brand-name {
  font-size: 16px;
  font-weight: 700;
  letter-spacing: -0.02em;
}

.brand-tag {
  margin-left: auto;
  font-size: 10.5px;
}

.nav-label {
  padding: 0 10px 6px;
  color: var(--color-text-muted);
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.04em;
}

.nav {
  display: flex;
  flex-direction: column;
  gap: 2px;
  flex: 1;
  overflow-y: auto;
}

.nav-item {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 8px 10px;
  border-radius: var(--radius);
  color: var(--color-text);
  font-size: 13.5px;
  font-weight: 500;
  transition: background 0.14s var(--ease), color 0.14s var(--ease);
}

.nav-icon {
  width: 17px;
  height: 17px;
  flex-shrink: 0;
  color: var(--color-text-muted);
  transition: color 0.14s var(--ease);
}

.nav-item:hover {
  background: var(--color-surface-hover);
  opacity: 1;
}

.nav-item.router-link-active {
  background: var(--color-primary-soft);
  color: var(--color-primary-text);
  font-weight: 600;
}

.nav-item.router-link-active .nav-icon {
  color: var(--color-primary);
}

.account {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 12px 6px 2px;
  border-top: 1px solid var(--color-border);
}

.avatar {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  height: 30px;
  flex-shrink: 0;
  border-radius: 999px;
  background: var(--color-primary-soft);
  color: var(--color-primary-text);
  font-size: 12.5px;
  font-weight: 700;
}

.account-meta {
  flex: 1;
  min-width: 0;
}

.account-name {
  overflow: hidden;
  font-size: 13px;
  font-weight: 600;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.account-role {
  color: var(--color-text-muted);
  font-size: 11px;
}

.content {
  display: flex;
  flex-direction: column;
  flex: 1;
  min-width: 0;
}

.topbar {
  position: sticky;
  top: 0;
  z-index: 20;
  padding: 14px var(--space-5);
  border-bottom: 1px solid var(--color-border);
  background: var(--glass-bg);
  backdrop-filter: var(--glass-blur);
  -webkit-backdrop-filter: var(--glass-blur);
}

.topbar-inner {
  max-width: 1280px;
  margin: 0 auto;
}

.topbar h1 {
  font-size: 20px;
  font-weight: 700;
  letter-spacing: -0.025em;
}

.topbar p {
  margin: 2px 0 0;
  font-size: 13px;
}

.body {
  flex: 1;
  padding: var(--space-5);
}

.body-inner {
  max-width: 1280px;
  margin: 0 auto;
}

/* 窄屏时侧边栏变成顶部横向毛玻璃导航。 */
@media (max-width: 900px) {
  .layout {
    flex-direction: column;
  }

  .sidebar {
    position: static;
    width: 100%;
    height: auto;
    padding: 10px 12px;
    border-right: none;
    border-bottom: 1px solid var(--color-border);
  }

  .brand {
    padding: 2px 4px 10px;
  }

  .nav-label {
    display: none;
  }

  .nav {
    flex-direction: row;
    overflow-x: auto;
    gap: 4px;
    padding-bottom: 2px;
  }

  .nav-item {
    white-space: nowrap;
    padding: 6px 10px;
    font-size: 13px;
  }

  .account {
    display: none;
  }

  .topbar {
    padding: 12px var(--space-4);
  }

  .body {
    padding: var(--space-4) var(--space-3);
  }
}
</style>
