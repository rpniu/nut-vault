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
  <div class="login-page">
    <form class="login-card card" @submit.prevent="submit">
      <div class="brand">
        <h1>修改密码</h1>
        <p class="muted">首次登录或密码被重置后需先修改密码</p>
      </div>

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

      <button class="primary" type="submit" :disabled="submitting">
        {{ submitting ? '提交中…' : '修改并重新登录' }}
      </button>
    </form>
  </div>
</template>

<style scoped>
.login-page {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 100%;
  padding: var(--space-5);
}

.login-card {
  width: 100%;
  max-width: 360px;
}

.brand {
  margin-bottom: var(--space-5);
  text-align: center;
}

.brand h1 {
  font-size: 22px;
  letter-spacing: 0.5px;
}

.brand p {
  margin: var(--space-1) 0 0;
  font-size: 13px;
}

.field {
  margin-bottom: var(--space-4);
}

button {
  width: 100%;
  margin-top: var(--space-2);
}

.notice {
  margin: 0 0 var(--space-4);
}
</style>
