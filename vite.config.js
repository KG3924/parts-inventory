import { defineConfig } from 'vite';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { resolveBuildVersion } from './src/build-version.js';

const root = fileURLToPath(new URL('.', import.meta.url));
const buildVersion = resolveBuildVersion();

function appVersionPlugin() {
  const body = JSON.stringify(buildVersion);
  return {
    name: 'app-version',
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        const path = String(req.url || '').split('?')[0];
        if (path === '/version.json') {
          res.setHeader('Content-Type', 'application/json');
          res.setHeader('Cache-Control', 'no-store');
          res.end(body);
          return;
        }
        next();
      });
    },
    generateBundle() {
      this.emitFile({ type: 'asset', fileName: 'version.json', source: body });
    }
  };
}

// Live site is https://inventory.inmarsystems.com/ (old kg3924.github.io/parts-inventory/ redirects there). Relative base so the build works at either address. PR preview still overrides with --base /parts-inventory-preview/.
export default defineConfig({
  base: './',
  esbuild: { legalComments: 'none' },
  define: {
    __APP_SHA__: JSON.stringify(buildVersion.sha),
    __APP_BUILT_AT__: JSON.stringify(buildVersion.builtAt)
  },
  plugins: [appVersionPlugin()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    rollupOptions: {
      input: {
        main: resolve(root, 'index.html'),
        archive: resolve(root, 'archive.html')
      }
    }
  }
});
