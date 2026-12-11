import { createRouter, createWebHistory } from 'vue-router'
import { loadTokens, mustChangePassword } from './api'

// 管理页挂在 /admin/ 下（决策 72），与接口同源。
// 七个功能区（决策 70）挂在统一布局下，各自对应一个管理员职责。
const sections = [
  { path: 'dashboard', name: 'dashboard', title: '统计概览', subtitle: '资源库、待审核、回收站、磁盘与用户的整体情况', view: 'Dashboard' },
  { path: 'resources', name: 'resources', title: '资源管理', subtitle: '浏览、搜索、重命名、移动、打标签与删除', view: 'Resources' },
  { path: 'pending', name: 'pending', title: '上传审核', subtitle: '普通用户上传的文件在此通过或驳回', view: 'Pending' },
  { path: 'trash', name: 'trash', title: '回收站', subtitle: '还原或彻底清除已删除的资源', view: 'Trash' },
  { path: 'consistency', name: 'consistency', title: '差异校准', subtitle: '处理元数据与磁盘之间的不一致', view: 'Consistency' },
  { path: 'audit', name: 'audit', title: '操作日志', subtitle: '按时间与操作人查询写操作记录', view: 'Audit' },
  { path: 'users', name: 'users', title: '用户管理', subtitle: '创建、禁用、删除用户与重置密码', view: 'Users' },
]

const routes = [
  {
    path: '/login',
    name: 'login',
    component: () => import('./views/Login.vue'),
    meta: { public: true },
  },
  {
    // 待改密账号只能停留在这一页（决策 24）；服务端同样拦截其余接口。
    path: '/change-password',
    name: 'changePassword',
    component: () => import('./views/ChangePassword.vue'),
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
        component: () => import(`./views/${section.view}.vue`),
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
// 待改密账号一律送到改密页（决策 24），服务端对业务接口同样返回 403。
router.beforeEach((to) => {
  const tokens = loadTokens()
  const isPublic = to.matched.some((record) => record.meta.public)
  if (isPublic) return true
  if (!tokens?.access_token) {
    return { name: 'login', query: { redirect: to.fullPath } }
  }
  if (mustChangePassword()) {
    return { name: 'changePassword' }
  }
  // 管理页只对管理员开放。本地令牌里的角色不匹配时回到登录页，避免普通用户看到空壳页面；
  // 服务端 adminOnly 同样返回 403，权限判定以服务端为准。
  if (tokens.user?.role !== 'admin') {
    return { name: 'login' }
  }
  return true
})

export default router
