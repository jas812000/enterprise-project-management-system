import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';
import { loadEnv } from 'vite';

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), 'EPMS_');
  const target = new URL(process.env.EPMS_BACKEND_URL ?? env.EPMS_BACKEND_URL ?? 'http://127.0.0.1:8080');
  if (!['http:', 'https:'].includes(target.protocol) || !['127.0.0.1', 'localhost', '[::1]'].includes(target.hostname) || target.username || target.password || target.pathname !== '/' || target.search || target.hash) {
    throw new Error('EPMS_BACKEND_URL must be a loopback HTTP(S) origin');
  }
  return { plugins: [react()], server: { host: '127.0.0.1', strictPort: true, proxy: { '/api': { target: target.origin } } }, test: { environment: 'jsdom', setupFiles: ['./src/test/setup.ts'] } };
});
