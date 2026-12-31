const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const root = path.resolve(__dirname, '..');
const webRoot = path.join(root, 'web');
const fixture = `__web_contribution_spec_${process.pid}_${Date.now().toString(36)}`;
const moduleRoot = path.join(root, 'modules', fixture);
const pluginRoot = path.join(root, 'plugins', fixture);

const vueComponent = '<template><div>contribution probe</div></template>\n';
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
  await write(moduleRoot, 'web/routes/Generated.js', `export default [{
  path: '/${fixture}/module-fragment', name: '${fixture}-module-fragment', component: () => import('../pages/Generated.vue')
}]\n`);
  await write(moduleRoot, 'web/pages/Root.vue', vueComponent);
  await write(moduleRoot, 'web/pages/Generated.vue', vueComponent);
  await write(moduleRoot, 'web/globalElements.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-module-root', component: defineAsyncComponent(() => import('./components/Root.vue')) }]\n`);
  await write(moduleRoot, 'web/globalElements/Generated.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-module-fragment', component: defineAsyncComponent(() => import('../components/Generated.vue')) }]\n`);
  await write(moduleRoot, 'web/components/Root.vue', vueComponent);
  await write(moduleRoot, 'web/components/Generated.vue', vueComponent);

  await write(pluginRoot, 'web/routes.js', `export default [{
  path: '/${fixture}/plugin-root', name: '${fixture}-plugin-root', component: () => import('./pages/Root.vue')
}]\n`);
  await write(pluginRoot, 'web/routes/Generated.js', `export default [{
  path: '/${fixture}/plugin-fragment', name: '${fixture}-plugin-fragment', component: () => import('../pages/Generated.vue')
}]\n`);
  await write(pluginRoot, 'web/pages/Root.vue', vueComponent);
  await write(pluginRoot, 'web/pages/Generated.vue', vueComponent);
  await write(pluginRoot, 'web/globalElements.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-plugin-root', component: defineAsyncComponent(() => import('./components/Root.vue')) }]\n`);
  await write(pluginRoot, 'web/globalElements/Generated.js', `import { defineAsyncComponent } from 'vue'\nexport default [{ name: '${fixture}-plugin-fragment', component: defineAsyncComponent(() => import('../components/Generated.vue')) }]\n`);
  await write(pluginRoot, 'web/components/Root.vue', vueComponent);
  await write(pluginRoot, 'web/components/Generated.vue', vueComponent);

  const viteModule = await import(pathToFileURL(path.join(webRoot, 'node_modules/vite/dist/node/index.js')));
  await viteModule.build({
    configFile: path.join(webRoot, 'vite.config.js'),
    root: webRoot,
    css: { postcss: { plugins: [] } },
    build: {
      outDir: outputDir,
      emptyOutDir: true,
      rollupOptions: { output: { dir: outputDir } },
    },
  });

  const assetsDir = path.join(outputDir, 'assets');
  const scripts = (await fs.readdir(assetsDir))
    .filter((file) => file.endsWith('.js'));
  const bundled = (await Promise.all(scripts.map((file) => fs.readFile(path.join(assetsDir, file), 'utf8')))).join('\n');
  for (const contribution of [
    `${fixture}-module-root`,
    `${fixture}-module-fragment`,
    `${fixture}-plugin-root`,
    `${fixture}-plugin-fragment`,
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
