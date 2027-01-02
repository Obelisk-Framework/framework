const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const root = path.resolve(__dirname, '..');
const webRoot = path.join(root, 'web');
const fixture = `WebContributionSpec_${process.pid}_${Date.now().toString(36)}`;
const moduleRoot = path.join(root, 'modules', fixture);
const pluginRoot = path.join(root, 'plugins', fixture);
const makeWebAsset = require('../cli/commands/make-web-asset');

const vueComponent = '<template><div>contribution probe</div></template>\n';
const storePage = `<template><div>{{ store.state.value }}</div></template>\n<script setup>\nimport { useProbeStore } from '../stores/useProbeStore.js'\nconst store = useProbeStore()\n</script>\n`;
const write = async (base, relative, content) => {
  const target = path.join(base, relative);
  await fs.mkdir(path.dirname(target), { recursive: true });
  await fs.writeFile(target, content, { flag: 'wx' });
};

async function main() {
  const outputDir = await fs.mkdtemp(path.join(os.tmpdir(), 'obelisk-web-contributions-'));
  try {
    await write(moduleRoot, 'web/routes.js', `export default [{
    path: '/${fixture}/module-root', name: '${fixture}-module-root', component: () => import('./pages/Root.vue')
  }]\n`);
    await write(moduleRoot, 'web/pages/Root.vue', vueComponent);
    await write(moduleRoot, 'web/globalElements.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-module-root', component: defineAsyncComponent(() => import('./components/Root.vue')) }]\n`);
    await write(moduleRoot, 'web/components/Root.vue', vueComponent);

    await write(pluginRoot, 'web/routes.js', `export default [{
    path: '/${fixture}/plugin-root', name: '${fixture}-plugin-root', component: () => import('./pages/Root.vue')
  }]\n`);
    await write(pluginRoot, 'web/pages/Root.vue', vueComponent);
    await write(pluginRoot, 'web/globalElements.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-plugin-root', component: defineAsyncComponent(() => import('./components/Root.vue')) }]\n`);
    await write(pluginRoot, 'web/components/Root.vue', vueComponent);

    await makeWebAsset.createWebAsset({
      kind: 'page', name: 'Module Probe', targetType: 'module', targetName: fixture, root,
    });
    const [pluginPage] = await makeWebAsset.createWebAsset({
      kind: 'page', name: 'Plugin Probe', targetType: 'plugin', targetName: fixture, root,
    });
    await fs.writeFile(pluginPage, storePage);

    await makeWebAsset.createWebAsset({
      kind: 'element', name: 'Probe Overlay', targetType: 'plugin', targetName: fixture, root,
    });
    await makeWebAsset.createWebAsset({
      kind: 'element', name: 'Probe HUD', targetType: 'module', targetName: fixture, root,
    });
    await makeWebAsset.createWebAsset({
      kind: 'store', name: 'Probe', targetType: 'plugin', targetName: fixture, root,
    });

    const viteModule = await import(pathToFileURL(path.join(webRoot, 'node_modules/vite/dist/node/index.js')));
    const originalCwd = process.cwd();
    try {
      process.chdir(webRoot);
      await viteModule.build({
        configFile: path.join(webRoot, 'vite.config.js'),
        root: webRoot,
        build: {
          outDir: outputDir,
          emptyOutDir: true,
          rollupOptions: { output: { dir: outputDir } },
        },
      });
  } finally {
    process.chdir(originalCwd);
  }

  const assetsDir = path.join(outputDir, 'assets');
  const scripts = (await fs.readdir(assetsDir))
    .filter((file) => file.endsWith('.js'));
  const bundled = (await Promise.all(scripts.map((file) => fs.readFile(path.join(assetsDir, file), 'utf8')))).join('\n');
  for (const contribution of [
    `${fixture}-module-root`,
    `module:${fixture.replaceAll('_', '-').toLowerCase()}:module-probe`,
    `module:${fixture.replaceAll('_', '-').toLowerCase()}:probe-hud`,
    `${fixture}-plugin-root`,
    `plugin:${fixture.replaceAll('_', '-').toLowerCase()}:plugin-probe`,
    `plugin:${fixture.replaceAll('_', '-').toLowerCase()}:probe-overlay`,
  ]) {
    assert(bundled.includes(contribution), `web build did not discover ${contribution}`);
  }
  console.log('web contribution build checks passed');
  } finally {
    await fs.rm(moduleRoot, { recursive: true, force: true });
    await fs.rm(pluginRoot, { recursive: true, force: true });
    await fs.rm(outputDir, { recursive: true, force: true });
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
