const assert = require('assert');
const { spawnSync } = require('child_process');
const fs = require('fs-extra');
const inquirer = require('inquirer');
const os = require('os');
const path = require('path');

const makeModel = require('../cli/commands/make-model');
const makeModule = require('../cli/commands/make-module');

async function main() {
  const projectRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'obelisk-model-generators-'));
  const originalCwd = process.cwd();
  const originalPrompt = inquirer.prompt;
  const originalLog = console.log;
  console.log = () => {};

  try {
    process.chdir(projectRoot);
    inquirer.prompt = async () => ({ table: 'things', location: 'core' });
    await makeModel('Thing');
    const model = await fs.readFile(path.join(projectRoot, 'core/server/Models/Thing.lua'), 'utf8');
    assert.match(model, /Thing = BaseModel:extend\('things'\)/);
    assert.doesNotMatch(model, /function Thing\.new|BaseModel\.new/);

    inquirer.prompt = async () => ({ features: ['model'] });
    await makeModule('Vehicle');
    const moduleModel = await fs.readFile(path.join(projectRoot, 'modules/Vehicle/server/models/Vehicle.lua'), 'utf8');
    assert.match(moduleModel, /Vehicle = BaseModel:extend\('vehicles'\)/);
    assert.doesNotMatch(moduleModel, /BaseModel:new\(\)|function Vehicle\.new/);

    const baseModelPath = path.resolve(__dirname, '../core/server/ORM/BaseModel.lua');
    const luaCheck = `dofile(${JSON.stringify(baseModelPath)})
local Thing = dofile(${JSON.stringify(path.join(projectRoot, 'core/server/Models/Thing.lua'))})
local Vehicle = dofile(${JSON.stringify(path.join(projectRoot, 'modules/Vehicle/server/models/Vehicle.lua'))})
assert(Thing.new({ id = 42 }).id == 42)
assert(Vehicle.new({ id = 84 }).id == 84)
`;
    const runtime = spawnSync('lua5.4', ['-e', luaCheck], { encoding: 'utf8' });
    assert.strictEqual(runtime.status, 0, runtime.stderr || runtime.stdout);
  } finally {
    inquirer.prompt = originalPrompt;
    console.log = originalLog;
    process.chdir(originalCwd);
    await fs.remove(projectRoot);
  }

  console.log('CLI model generators use BaseModel:extend: 2/2 passed');
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
