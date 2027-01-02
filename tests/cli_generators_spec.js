const assert = require('assert');
const childProcess = require('child_process');
const fs = require('fs-extra');
const inquirer = require('inquirer');
const os = require('os');
const path = require('path');

const makeAction = require('../cli/commands/make-action');
const makeInteraction = require('../cli/commands/make-interaction');
const makeModule = require('../cli/commands/make-module');
const makePlugin = require('../cli/commands/make-plugin');
const makePolicy = require('../cli/commands/make-policy');

const REPO_ROOT = path.resolve(__dirname, '..');

async function withPrompts(answers, run) {
  const originalPrompt = inquirer.prompt;
  let index = 0;
  inquirer.prompt = async () => {
    assert(index < answers.length, 'generator requested an unexpected prompt');
    return answers[index++];
  };

  try {
    await run();
    assert.strictEqual(index, answers.length, 'generator did not consume every prompt answer');
  } finally {
    inquirer.prompt = originalPrompt;
  }
}

async function main() {
  const projectRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'obelisk-cli-scaffold-'));
  const originalCwd = process.cwd();
  const originalLog = console.log;
  console.log = () => {};
  process.chdir(projectRoot);

  try {
    await fs.ensureDir(path.join(projectRoot, 'plugins', 'PolicyHost'));

    await withPrompts([{ actionId: 'core_greet', location: 'Core' }], () => makeAction('Greet'));
    const coreActionContent = await fs.readFile(path.join(projectRoot, 'core', 'server', 'actions', 'Greet.lua'), 'utf8');
    await withPrompts([{ actionId: 'different_id', location: 'Core' }], () => makeAction('Greet'));
    assert.strictEqual(
      await fs.readFile(path.join(projectRoot, 'core', 'server', 'actions', 'Greet.lua'), 'utf8'),
      coreActionContent,
      'make:action must preserve an existing action file'
    );
    await withPrompts([
      { policyId: 'can_use_terminal', description: 'Checks terminal access', location: 'Plugin' },
      { plugin: 'PolicyHost' },
    ], () => makePolicy('CanUseTerminal'));
    await withPrompts([{ features: ['actions'] }], () => makeModule('Shop'));
    await withPrompts([
      { description: 'Shop example', author: 'Test', features: ['actions'] },
    ], () => makePlugin('Shop'));
    await withPrompts([
      { label: 'Use terminal', actionId: 'terminal_use', location: 'Module' },
      { module: 'Shop' },
    ], () => makeInteraction('Terminal'));

    const generated = {
      coreAction: path.join(projectRoot, 'core', 'server', 'actions', 'Greet.lua'),
      moduleAction: path.join(projectRoot, 'modules', 'Shop', 'server', 'actions', 'Example.lua'),
      pluginAction: path.join(projectRoot, 'plugins', 'Shop', 'server', 'actions', 'ExampleAction.lua'),
      policy: path.join(projectRoot, 'plugins', 'PolicyHost', 'server', 'policies', 'CanUseTerminalPolicy.lua'),
      pluginMain: path.join(projectRoot, 'plugins', 'Shop', 'server', 'main.lua'),
      interaction: path.join(projectRoot, 'modules', 'Shop', 'server', 'interactions', 'TerminalInteraction.lua'),
    };
    for (const file of Object.values(generated)) assert(await fs.pathExists(file), `missing generated file: ${file}`);

    const manifest = await fs.readFile(path.join(REPO_ROOT, 'fxmanifest.lua'), 'utf8');
    assert(manifest.includes("'core/server/actions/*.lua'"), 'core actions must use the loaded core actions tier');
    assert(manifest.split(/\r?\n/).some((line) => line.includes("'modules/*") && line.includes('/server/**/*.lua')),
      'module scaffolds must use the loaded server tree');
    assert(manifest.split(/\r?\n/).some((line) => line.includes("'plugins/*") && line.includes('/server/**/*.lua')),
      'plugin scaffolds must use the loaded server tree');

    const harness = path.join(projectRoot, 'generated_scaffolds_spec.lua');
    await fs.writeFile(harness, `local registered = {}
local notificationCount = 0
ActionService = { register = function(id, handler)
    assert(not registered[id], 'duplicate action registration: ' .. id)
    registered[id] = handler
end }
PolicyService = { register = function(id, validator) PolicyService.id, PolicyService.validator = id, validator end }
local player = { getSource = function() return 17 end }
GetPlayerPed = function(source) assert(source == 17, 'expected Player:getSource()'); return 41 end
DoesEntityExist = function(ped) return ped == 41 end
NotificationService = {
    success = function(recipient) assert(recipient == player, 'notification must receive Player'); notificationCount = notificationCount + 1 end,
    error = function(recipient) assert(recipient == player, 'error notification must receive Player') end,
}

dofile(arg[1])
dofile(arg[2])
dofile(arg[3])
assert(registered.core_greet, 'core action was not registered')
assert(registered.module_shop_example, 'module action was not registered')
assert(registered.plugin_shop_example, 'plugin action was not registered')
assert(registered.core_greet(player, {}) == true)
assert(registered.module_shop_example(player, {}) == true)
assert(registered.plugin_shop_example(player, {}) == true)
assert(registered.core_greet({}, {}) == false, 'core action must reject non-Player inputs')
assert(registered.module_shop_example({}, {}) == false, 'module action must reject non-Player inputs')
assert(registered.plugin_shop_example({}, {}) == false, 'plugin action must reject non-Player inputs')
assert(notificationCount == 0, 'placeholder actions should not perform unrelated notification work')

dofile(arg[4])
assert(PolicyService.id == 'can_use_terminal', 'policy was not registered')
assert(PolicyService.validator(player, { type = 'interaction', id = 1 }, {}) == true)

Citizen = { CreateThread = function(fn) fn() end }
dofile(arg[5])
local registeredInteraction
InteractionService = { register = function(data) registeredInteraction = data; return 1 end }
dofile(arg[6])
assert(registeredInteraction and registeredInteraction.action == 'terminal_use', 'interaction scaffold did not register')
assert(registeredInteraction.label == 'Use terminal' and registeredInteraction.range == 2.0,
    'interaction scaffold must pass the runtime label and range fields')
assert(registeredInteraction.x == 0.0 and registeredInteraction.y == 0.0 and registeredInteraction.z == 0.0,
    'interaction scaffold must pass the runtime coordinate fields')
`);

    const result = childProcess.spawnSync('lua5.4', [
      harness,
      generated.coreAction,
      generated.moduleAction,
      generated.pluginAction,
      generated.policy,
      generated.pluginMain,
      generated.interaction,
    ], { encoding: 'utf8' });
    assert.strictEqual(result.status, 0, `generated Lua scaffolds failed:\n${result.stdout}\n${result.stderr}`);
  } finally {
    process.chdir(originalCwd);
    console.log = originalLog;
    await fs.remove(projectRoot);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
