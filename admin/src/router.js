import { createRouter, createWebHistory } from 'vue-router'
import { loadTokens } from './api'

// 管理页挂在 /admin/ 下（决策 72），与接口同源。
// 七个功能区（决策 70）挂在统一布局下，各自对应一个管理员职责。
const sections = [
  { path: 'dashboard', name: 'dashboard', title: '统计概览', subtitle: '资源库、待审核、回收站、磁盘与用户的整体情况' },
  { path: 'resources', name: 'resources', title: '资源管理', subtitle: '浏览、搜索、重命名、移动、打标签与删除' },
  { path: 'pending', name: 'pending', title: '上传审核', subtitle: '普通用户上传的文件在此通过或驳回' },
  { path: 'trash', name: 'trash', title: '回收站', subtitle: '还原或彻底清除已删除的资源' },
  { path: 'consistency', name: 'consistency', title: '差异校准', subtitle: '处理元数据与磁盘之间的不一致' },
  { path: 'audit', name: 'audit', title: '操作日志', subtitle: '按时间与操作人查询写操作记录' },
  { path: 'users', name: 'users', title: '用户管理', subtitle: '创建、禁用、删除用户与重置密码' },
]

const routes = [
  {
    path: '/login',
    name: 'login',
    component: () => import('./views/Login.vue'),
    meta: { public: true },
  },
  {
    path: '/',
    component: () => import('./views/Layout.vue'),
    children: [
      { path: '', redirect: '/dashboard' },
      ...sections.map((section) => ({
        path: section.path,
        name: section.name,
        component: () => import('./views/Stub.vue'),
        meta: { title: section.title, subtitle: section.subtitle },
      })),
    ],
  },
  { path: '/:pathMatch(.*)*', redirect: '/dashboard' },
]

const router = createRouter({
  history: createWebHistory('/admin/'),
  routes,
})

// 未登录一律回到登录页，登录后跳回原目标。
router.beforeEach((to) => {
  const isPublic = to.matched.some((record) => record.meta.public)
  if (isPublic) return true
  if (!loadTokens()?.access_token) {
    return { name: 'login', query: { redirect: to.fullPath } }
  }
  return true
})

export default router
