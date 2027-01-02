const assert = require('assert');
const fs = require('fs-extra');
const inquirer = require('inquirer');
const os = require('os');
const path = require('path');

const makeAction = require('../cli/commands/make-action');
const makeModule = require('../cli/commands/make-module');
const makePlugin = require('../cli/commands/make-plugin');
const makePolicy = require('../cli/commands/make-policy');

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
  const projectRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'obelisk-player-generators-'));
  const originalCwd = process.cwd();
  const originalLog = console.log;
  console.log = () => {};
  process.chdir(projectRoot);

  try {
    await withPrompts([{ features: ['actions'] }], () => makeModule('Townhall'));
    await withPrompts([{ actionId: 'greet', location: 'Core' }], () => makeAction('Greet'));
    await withPrompts([
      { policyId: 'can_enter', description: 'Checks entry', location: 'Core' },
    ], () => makePolicy('CanEnter'));
    await withPrompts([
      { description: 'Store example', author: 'Test', features: ['actions', 'commands'] },
    ], () => makePlugin('Store'));

    const read = (file) => fs.readFile(path.join(projectRoot, file), 'utf8');
    const action = await read('core/server/actions/Greet.lua');
    assert.match(action, /ActionService\.register\('greet', function\(player, data\)/);
    assert.match(action, /type\(player\.getSource\) ~= 'function'/);
    assert.match(action, /local source = player:getSource\(\)/);
    assert.match(action, /if not source or source == 0 then[\s\S]*?return false, 'Invalid player source'/);

    const policy = await read('core/server/Policies/CanEnterPolicy.lua');
    assert.match(policy, /Validator\(player, resource, config\)/);
    assert.match(policy, /type\(player\.getSource\) ~= 'function'/);
    assert.match(policy, /return false, 'Player not found'/);

    const moduleAction = await read('modules/Townhall/server/actions/Example.lua');
    assert.match(moduleAction, /ActionService\.register\('module_townhall_example', function\(player, data\)/);
    assert.match(moduleAction, /type\(player\.getSource\) ~= 'function'/);
    assert.match(moduleAction, /player:getSource\(\)/);

    const pluginAction = await read('plugins/Store/server/actions/ExampleAction.lua');
    assert.match(pluginAction, /ActionService\.register\('plugin_store_example', function\(player, data\)/);
    assert.match(pluginAction, /type\(player\.getSource\) ~= 'function'/);
    assert.match(pluginAction, /return true/);

    const pluginMain = await read('plugins/Store/server/main.lua');
    assert.doesNotMatch(pluginMain, /ActionService\.register/);

    const command = await read('plugins/Store/server/commands/ExampleCommand.lua');
    assert.match(command, /Obelisk\.registerCommand\('store', function\(player, args, rawCommand\)/);
    assert.match(command, /end, false\)/);
    assert.doesNotMatch(command, /Player\.new|Player:new|local player = source|PlayerService\.get/);
    assert.match(command, /NotificationService\.info\(player,/);
  } finally {
    console.log = originalLog;
    process.chdir(originalCwd);
    await fs.remove(projectRoot);
  }

  console.log('CLI Player handler contracts: 7/7 passed');
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
