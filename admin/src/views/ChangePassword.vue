<script setup>
import { ref } from 'vue'
import { useRouter } from 'vue-router'
import { changePassword, logout } from '../api'

const router = useRouter()

const oldPassword = ref('')
const newPassword = ref('')
const confirmPassword = ref('')
const error = ref('')
const submitting = ref(false)

// 改密成功后服务端清除待改密标记，但已签发的 access token 仍带标记，
// 必须重新登录换取不受限的 token（决策 24）。
async function submit() {
  error.value = ''
  if (!oldPassword.value || !newPassword.value) {
    error.value = '请填写当前密码与新密码'
    return
  }
  if (newPassword.value !== confirmPassword.value) {
    error.value = '两次输入的新密码不一致'
    return
  }
  if (newPassword.value === oldPassword.value) {
    error.value = '新密码不能与当前密码相同'
    return
  }

  submitting.value = true
  try {
    await changePassword(oldPassword.value, newPassword.value)
    await logout()
    router.replace({ name: 'login', query: { changed: '1' } })
  } catch (err) {
    error.value = err.message || '修改失败'
  } finally {
    submitting.value = false
  }
}
</script>

<template>
  <div class="auth-page">
    <div class="auth-shell">
      <div class="brand">
        <span class="icon-badge" aria-hidden="true">
          <svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <rect x="3" y="11" width="18" height="11" rx="2" />
            <path d="M7 11V7a5 5 0 0 1 10 0v4" />
          </svg>
        </span>
        <h1>修改密码</h1>
        <p class="muted">首次登录或密码被重置后需先修改密码</p>
      </div>

      <form class="auth-card" @submit.prevent="submit">
        <div class="field">
          <label for="old-password">当前密码</label>
          <input
            id="old-password"
            v-model="oldPassword"
            type="password"
            autocomplete="current-password"
            autofocus
            :disabled="submitting"
          />
        </div>

        <div class="field">
          <label for="new-password">新密码</label>
          <input
            id="new-password"
            v-model="newPassword"
            type="password"
            autocomplete="new-password"
            :disabled="submitting"
          />
        </div>

        <div class="field">
          <label for="confirm-password">确认新密码</label>
          <input
            id="confirm-password"
            v-model="confirmPassword"
            type="password"
            autocomplete="new-password"
            :disabled="submitting"
          />
        </div>

        <p v-if="error" class="notice error">{{ error }}</p>

        <button class="primary submit" type="submit" :disabled="submitting">
          {{ submitting ? '提交中…' : '修改并重新登录' }}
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

.icon-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 58px;
  height: 58px;
  margin-bottom: 14px;
  border-radius: 16px;
  background: var(--color-primary-soft);
  color: var(--color-primary);
}

.brand h1 {
  font-size: 24px;
  font-weight: 700;
  letter-spacing: -0.025em;
}

.brand p {
  margin: 4px 0 0;
  font-size: 13.5px;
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
