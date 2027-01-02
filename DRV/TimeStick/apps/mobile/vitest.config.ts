import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vitest/config';
export default defineConfig({
  esbuild: { jsx: 'automatic' },
  resolve: { alias: { 'expo-constants':fileURLToPath(new URL('../studio/basic.tsx',import.meta.url)), 'react-native':'react-native-web', '@': fileURLToPath(new URL('./src', import.meta.url)) } },
  test: { include: ['test/**/*.test.ts'], env: { EXPO_PUBLIC_API_URL: 'https://ispcs.test' } },
});
