import { createRouter, createWebHistory } from 'vue-router'
import { loadTokens } from './api'

// 管理页挂在 /admin/ 下（决策 72），与接口同源。
const routes = [
  { path: '/', redirect: '/dashboard' },
  {
    path: '/login',
    name: 'login',
    component: () => import('./views/Login.vue'),
    meta: { public: true },
  },
  {
    path: '/dashboard',
    name: 'dashboard',
    component: () => import('./views/Home.vue'),
  },
  { path: '/:pathMatch(.*)*', redirect: '/dashboard' },
]

const router = createRouter({
  history: createWebHistory('/admin/'),
  routes,
})

// 未登录一律回到登录页，登录后跳回原目标。
router.beforeEach((to) => {
  if (to.meta.public) return true
  if (!loadTokens()?.access_token) {
    return { name: 'login', query: { redirect: to.fullPath } }
  }
  return true
})

export default router
