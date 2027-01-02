const assert = require('node:assert/strict');
const fs = require('fs-extra');
const inquirer = require('inquirer');
const os = require('node:os');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const makeModule = require('../cli/commands/make-module');
const makePlugin = require('../cli/commands/make-plugin');
const makeWebAsset = require('../cli/commands/make-web-asset');

async function withPrompts(answers, run) {
  const originalPrompt = inquirer.prompt;
  let index = 0;
  inquirer.prompt = async () => {
    assert(index < answers.length, 'generator asked for an unexpected prompt');
    return answers[index++];
  };
  try {
    const result = await run();
    assert.equal(index, answers.length, 'generator did not consume every prompt answer');
    return result;
  } finally {
    inquirer.prompt = originalPrompt;
  }
}

async function main() {
  const projectRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'obelisk-cli-web-'));
  const originalCwd = process.cwd();
  const originalLog = console.log;
  const originalError = console.error;
  console.log = () => {};
  console.error = () => {};
  process.chdir(projectRoot);

  try {
    const moduleRoot = path.join(projectRoot, 'modules', 'Characters');
    const pluginRoot = path.join(projectRoot, 'plugins', 'Shop');
    await fs.ensureDir(moduleRoot);
    await fs.ensureDir(pluginRoot);
    const customRoutes = "export default [{ name: 'user-route', path: '/user', component: {} }]\n";
    const customElements = "export default [{ name: 'user-element', component: {} }]\n";
    await fs.outputFile(path.join(moduleRoot, 'web/routes.js'), customRoutes);
    await fs.outputFile(path.join(pluginRoot, 'web/globalElements.js'), customElements);

    const routeFiles = await makeWebAsset.createWebAsset({
      kind: 'page', name: 'Garage', targetType: 'module', targetName: 'Characters', root: projectRoot,
    });
    assert.equal(routeFiles.length, 2);
    assert.match(await fs.readFile(routeFiles[1], 'utf8'), /component: \(\) => import\('\.\.\/pages\/Garage\.vue'\)/);
    assert.match(await fs.readFile(routeFiles[1], 'utf8'), /path: "\/module\/characters\/garage"/);

    await makeWebAsset.createWebAsset({
      kind: 'element', name: 'Cash Counter', targetType: 'plugin', targetName: 'Shop', root: projectRoot,
    });
    await makeWebAsset.createWebAsset({
      kind: 'store', name: 'Cart', targetType: 'plugin', targetName: 'Shop', root: projectRoot,
    });
    const elementFragment = await fs.readFile(path.join(pluginRoot, 'web/globalElements/CashCounter.js'), 'utf8');
    const storeSource = await fs.readFile(path.join(pluginRoot, 'web/stores/useCartStore.js'), 'utf8');
    assert.match(elementFragment, /defineAsyncComponent\(\(\) => import\('\.\.\/components\/CashCounter\.vue'\)\)/);
    assert.match(elementFragment, /plugin:shop:cash-counter/);
    assert.match(storeSource, /import \{ reactive \} from 'vue'/);
    assert.match(storeSource, /export function useCartStore\(\)/);

    const promptedFiles = await withPrompts([
      { targetType: 'module' },
      { targetName: 'Characters' },
    ], () => makeWebAsset('component', 'Vehicle Card', { root: projectRoot }));
    assert.equal(promptedFiles.length, 1);
    assert(await fs.pathExists(path.join(moduleRoot, 'web/components/VehicleCard.vue')));
    const flaggedFiles = await makeWebAsset('page', 'Receipts', {
      plugin: 'Shop', path: '/shops/receipts', root: projectRoot,
    });
    assert.match(await fs.readFile(flaggedFiles[1], 'utf8'), /path: "\/shops\/receipts"/);

    await fs.outputFile(path.join(pluginRoot, 'web/components/Conflict.vue'), 'custom component\n');
    await fs.outputFile(path.join(pluginRoot, 'web/routes/Conflict.js'), 'custom route fragment\n');
    await assert.rejects(makeWebAsset.createWebAsset({
      kind: 'page', name: 'Conflict', targetType: 'plugin', targetName: 'Shop', root: projectRoot,
    }), /File already exists/);
    assert.equal(await fs.pathExists(path.join(pluginRoot, 'web/pages/Conflict.vue')), false,
      'preflight must avoid leaving the page when its paired route already exists');
    assert.equal(await fs.readFile(path.join(pluginRoot, 'web/components/Conflict.vue'), 'utf8'), 'custom component\n');
    assert.equal(await fs.readFile(path.join(pluginRoot, 'web/routes/Conflict.js'), 'utf8'), 'custom route fragment\n');
    await assert.rejects(makeWebAsset.createWebAsset({
      kind: 'component', name: 'Conflict', targetType: 'plugin', targetName: 'Shop', root: projectRoot,
    }), /File already exists/);
    assert.equal(await fs.readFile(path.join(moduleRoot, 'web/routes.js'), 'utf8'), customRoutes);
    assert.equal(await fs.readFile(path.join(pluginRoot, 'web/globalElements.js'), 'utf8'), customElements);

    const allClientFeatures = [
      'clientActions', 'clientCommands', 'clientEvents', 'clientNui', 'clientServices', 'clientMain', 'vue',
    ];
    await withPrompts([{ features: allClientFeatures }], () => makeModule('Garage'));
    await withPrompts([
      { description: 'Shop example', author: 'Test', features: allClientFeatures },
    ], () => makePlugin('Market'));
    const generatedTargets = [
      path.join(projectRoot, 'modules/Garage'),
      path.join(projectRoot, 'plugins/Market'),
    ];
    for (const target of generatedTargets) {
      for (const relative of [
        'client/actions/ExampleAction.lua',
        'client/commands/ExampleCommand.lua',
        'client/events/Events.lua',
        'client/nui/Callbacks.lua',
        'client/services/ClientService.lua',
        'client/main.lua',
        'web/pages/',
        'web/routes/',
      ]) {
        assert(await fs.pathExists(path.join(target, relative)), `missing ${path.join(target, relative)}`);
      }
      assert.equal(await fs.pathExists(path.join(target, 'web/package.json')), false,
        'module/plugin pages must use the shared framework web package');
    }
    assert.match(await fs.readFile(path.join(generatedTargets[0], 'web/routes/Garage.js'), 'utf8'),
      /name: "module:garage:garage"/);
    assert.match(await fs.readFile(path.join(generatedTargets[1], 'web/routes/Market.js'), 'utf8'),
      /name: "plugin:market:market"/);
    assert.match(await fs.readFile(path.join(generatedTargets[0], 'client/commands/ExampleCommand.lua'), 'utf8'),
      /RegisterCommand\('module_garage'/);
    assert.match(await fs.readFile(path.join(generatedTargets[1], 'client/commands/ExampleCommand.lua'), 'utf8'),
      /RegisterCommand\('plugin_market'/);
    for (const target of generatedTargets) {
      assert.match(await fs.readFile(path.join(target, 'client/nui/Callbacks.lua'), 'utf8'), /WebView\.on\(/);
    }
    const manifest = await fs.readFile(path.join(root, 'fxmanifest.lua'), 'utf8');
    assert(manifest.includes("'modules/*?/client/**/*.lua'"), 'manifest must recursively load module client paths');
    assert(manifest.includes("'plugins/*?/client/**/*.lua'"), 'manifest must recursively load plugin client paths');
    assert(manifest.indexOf("'core/client/Services/**/*.lua'") < manifest.indexOf("'modules/*?/client/**/*.lua'"),
      'core client services, including WebView, must load before module callbacks');

    const minimalRoot = path.join(projectRoot, 'modules', 'Emergency-Response');
    await withPrompts([{ features: ['clientServices'] }], () => makeModule('Emergency-Response'));
    assert.equal(await fs.pathExists(path.join(minimalRoot, 'client/main.lua')), false,
      'client main remains optional');
    assert.match(await fs.readFile(path.join(minimalRoot, 'client/services/ClientService.lua'), 'utf8'),
      /ModuleEmergencyResponseClientService = \{\}/, 'Lua service identifiers must normalize and namespace target names');

    for (const invalidName of ['24Seven', ' Bad', 'Bad\tName']) {
      const moduleTarget = path.join(projectRoot, 'modules', invalidName);
      await assert.rejects(
        withPrompts([{ features: ['vue'] }], () => makeModule(invalidName)),
        /Name must start|Target name must/,
      );
      assert.equal(await fs.pathExists(moduleTarget), false,
        `invalid Vue module name must be rejected before writing ${moduleTarget}`);

      const pluginTarget = path.join(projectRoot, 'plugins', invalidName);
      await assert.rejects(
        withPrompts([{ description: 'Test', author: 'Test', features: ['vue'] }], () => makePlugin(invalidName)),
        /Name must start|Target name must/,
      );
      assert.equal(await fs.pathExists(pluginTarget), false,
        `invalid Vue plugin name must be rejected before writing ${pluginTarget}`);
    }

    await withPrompts([{ features: ['clientServices'] }], () => makeModule('24Seven'));
    assert(await fs.pathExists(path.join(projectRoot, 'modules/24Seven')),
      'non-Vue module names keep their existing rules');
    await withPrompts([{ description: 'Test', author: 'Test', features: [] }], () => makePlugin('24Seven'));
    assert(await fs.pathExists(path.join(projectRoot, 'plugins/24Seven')),
      'non-Vue plugin names keep their existing rules');

    const cliSource = await fs.readFile(path.join(root, 'cli/index.js'), 'utf8');
    for (const command of ['make:page', 'make:component', 'make:element', 'make:store']) {
      assert(cliSource.includes(`.command('${command} [name]')`), `CLI must register ${command}`);
    }
    console.log('CLI web scaffold checks passed');
  } finally {
    process.chdir(originalCwd);
    console.log = originalLog;
    console.error = originalError;
    await fs.remove(projectRoot);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
