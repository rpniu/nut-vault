<script setup>
import { computed } from 'vue'
import { useRouter } from 'vue-router'
import { currentUser, logout } from '../api'

const router = useRouter()
const user = computed(() => currentUser())

async function signOut() {
  await logout()
  router.replace('/login')
}
</script>

<template>
  <div class="page">
    <div class="card">
      <div class="row">
        <div>
          <h2>管理页已就绪</h2>
          <p class="muted">
            当前登录：{{ user?.username }}（{{ user?.role }}）
          </p>
        </div>
        <div class="spacer"></div>
        <button @click="signOut">退出登录</button>
      </div>
    </div>

    <div class="card">
      <p class="muted">
        导航与各功能区将在后续步骤接入：统计概览、资源管理、上传审核、回收站、差异校准、操作日志、用户管理。
      </p>
    </div>
  </div>
</template>

<style scoped>
.page {
  max-width: 960px;
  margin: 0 auto;
  padding: var(--space-6) var(--space-5);
}

h2 {
  font-size: 18px;
}

p {
  margin: var(--space-1) 0 0;
}
</style>
