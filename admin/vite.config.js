import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

const outDir = '../server/internal/api/webui'

// 管理页构建产物直接输出到服务端的嵌入目录，go build 后随二进制一起分发。
// 部署形态为同源单进程（决策 71、72），因此 base 固定为 /admin/。
export default defineConfig({
  base: '/admin/',
  plugins: [vue()],
  build: {
    outDir,
    emptyOutDir: true,
  },
  server: {
    port: 5173,
    // 开发时把接口请求代理到本地服务端，避免跨域与鉴权差异。
    proxy: {
      '/api': 'http://localhost:8080',
    },
  },
})
