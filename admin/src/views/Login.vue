<script setup>
import { ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { login, logout } from '../api'

const route = useRoute()
const router = useRouter()

const username = ref('')
const password = ref('')
const error = ref('')
const submitting = ref(false)

// 改密成功后回到本页，提示用户用新密码登录。
const changed = route.query.changed === '1'

async function submit() {
  error.value = ''
  if (!username.value || !password.value) {
    error.value = '请输入用户名与密码'
    return
  }

  submitting.value = true
  try {
    const user = await login(username.value.trim(), password.value)
    if (user.role !== 'admin') {
      // 管理页仅管理员可用：登录接口已经签发了令牌，这里退出以撤销服务端 refresh token，
      // 本地也不留登录态。
      await logout()
      error.value = '该账号不是管理员，无法进入管理页'
      return
    }
    // 待改密账号先改密（决策 24），此时服务端会拦截其余接口。
    if (user.must_change_password) {
      router.replace({ name: 'changePassword' })
      return
    }
    const redirect = typeof route.query.redirect === 'string' ? route.query.redirect : '/dashboard'
    router.replace(redirect)
  } catch (err) {
    error.value = err.message || '登录失败'
  } finally {
    submitting.value = false
  }
}
</script>

<template>
  <div class="auth-page">
    <div class="auth-shell">
      <div class="brand">
        <span class="brand-mark brand-logo" aria-hidden="true">
          <svg width="30" height="30" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z" />
            <path d="m3.3 7 8.7 5 8.7-5" />
            <path d="M12 22V12" />
          </svg>
        </span>
        <h1>NutVault</h1>
        <p class="muted">素材库管理控制台</p>
      </div>

      <form class="auth-card" @submit.prevent="submit">
        <div class="field">
          <label for="username">用户名</label>
          <input
            id="username"
            v-model="username"
            autocomplete="username"
            placeholder="管理员账号"
            autofocus
            :disabled="submitting"
          />
        </div>

        <div class="field">
          <label for="password">密码</label>
          <input
            id="password"
            v-model="password"
            type="password"
            autocomplete="current-password"
            placeholder="输入密码"
            :disabled="submitting"
          />
        </div>

        <p v-if="changed && !error" class="notice success">密码已修改，请用新密码登录</p>
        <p v-if="error" class="notice error">{{ error }}</p>

        <button class="primary submit" type="submit" :disabled="submitting">
          {{ submitting ? '登录中…' : '登录' }}
        </button>
      </form>
    </div>
  </div>
</template>

<style scoped>
.brand {
  margin-bottom: 24px;
  text-align: center;
}

.brand-logo {
  width: 60px;
  height: 60px;
  border-radius: 16px;
  margin-bottom: 14px;
}

.brand h1 {
  font-size: 26px;
  font-weight: 700;
  letter-spacing: -0.03em;
}

.brand p {
  margin: 4px 0 0;
  font-size: 14px;
}

.field {
  margin-bottom: 16px;
}

.notice {
  margin: 0 0 16px;
}

.submit {
  width: 100%;
  min-height: 42px;
  margin-top: 4px;
  font-size: 15px;
  border-radius: 12px;
}
</style>
