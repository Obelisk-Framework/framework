const inquirer = require('inquirer');
const fs = require('fs-extra');
const path = require('path');
const chalk = require('chalk');
const { buildMigrationTimestamp, registerMigration } = require('../utils');
const makeWebAsset = require('./make-web-asset');
const generateClientLayout = require('./client-layout');

async function makeModule(name) {
  console.log(chalk.blue('\n🔨 Obelisk Module Generator\n'));
  
  // Prompt for module name if not provided
  if (!name) {
    const answer = await inquirer.prompt([
      {
        type: 'input',
        name: 'name',
        message: 'Module name:',
        validate: (input) => input.length > 0 || 'Module name is required'
      }
    ]);
    name = answer.name;
  }
  
  // Convert to PascalCase for class names
  const moduleName = name.charAt(0).toUpperCase() + name.slice(1);
  const moduleDir = path.join(process.cwd(), 'modules', moduleName);
  
  // Check if module already exists
  if (await fs.pathExists(moduleDir)) {
    console.log(chalk.red(`✗ Module ${moduleName} already exists`));
    return;
  }
  
  // Ask which features to include
  const features = await inquirer.prompt([
    {
      type: 'checkbox',
      name: 'features',
      message: 'Select features to include:',
      choices: [
        { name: 'Database Model', value: 'model', checked: true },
        { name: 'Database Migration', value: 'migration', checked: true },
        { name: 'Database Seeder', value: 'seeder' },
        { name: 'Actions', value: 'actions', checked: true },
        { name: 'Interactions', value: 'interactions' },
        { name: 'Keybinds', value: 'keybinds' },
        { name: 'Policies', value: 'policies' },
        { name: 'Vue UI Page', value: 'vue' },
        { name: 'Client Actions', value: 'clientActions' },
        { name: 'Client Commands', value: 'clientCommands' },
        { name: 'Client Events', value: 'clientEvents' },
        { name: 'Client NUI Callbacks', value: 'clientNui' },
        { name: 'Client Services', value: 'clientServices', checked: true },
        { name: 'Client Main', value: 'clientMain' },
        { name: 'Server Services', value: 'server', checked: true }
      ]
    }
  ]);

  if (features.features.includes('vue')) {
    makeWebAsset.assertTargetName(moduleName);
  }
  
  console.log(chalk.cyan(`\n📦 Creating module: ${moduleName}...\n`));
  
  // Create module directory structure
  await fs.ensureDir(moduleDir);
  await fs.ensureDir(path.join(moduleDir, 'server'));
  await fs.ensureDir(path.join(moduleDir, 'shared'));

  // Create README
  const readmeContent = `# ${moduleName} Module

## Description
Add your module description here.

## Features
${features.features.map(f => `- ${f}`).join('\n')}

## Installation
This module loads as part of the \`core\` resource. Restart \`core\` (or the whole server) to pick up this module.

## Client and web files
Selected client files live under \`client/\`; the framework recursively loads Lua files there before client bootstrap. Vue pages use the shared framework web build and are registered by generated fragments under \`web/routes/\` or arrays in \`web/routes.js\`. Global overlays use generated fragments under \`web/globalElements/\` or arrays in \`web/globalElements.js\`. Add components, stores, and composables under \`web/components/\`, \`web/stores/\`, and \`web/composables/\`. No module-local web package is needed.

## Usage
Add usage instructions here.
`;
  
  await fs.writeFile(path.join(moduleDir, 'README.md'), readmeContent);

  // Generate selected features
  if (features.features.includes('model')) {
    await generateModel(moduleDir, moduleName);
  }
  
  if (features.features.includes('migration')) {
    await generateMigration(moduleDir, moduleName);
  }
  
  if (features.features.includes('seeder')) {
    await generateSeeder(moduleDir, moduleName);
  }
  
  if (features.features.includes('server')) {
    await generateServerService(moduleDir, moduleName);
  }
  
  await generateClientLayout(moduleDir, moduleName, features.features, { namespace: 'module' });

  if (features.features.includes('vue')) {
    await makeWebAsset.createWebAsset({
      kind: 'page', name: moduleName, targetType: 'module', targetName: moduleName,
      root: process.cwd(),
    });
  }
  
  if (features.features.includes('actions')) {
    await fs.ensureDir(path.join(moduleDir, 'server', 'actions'));
    await fs.writeFile(
      path.join(moduleDir, 'server', 'actions', 'Example.lua'),
      `-- Example action for ${moduleName}\nActionService.register('module_${moduleName.toLowerCase()}_example', function(player, data)\n    if not player or type(player.getSource) ~= 'function' then return false, 'Player not found' end\n    local source = player:getSource()\n    print('[${moduleName}] Example action triggered by player ' .. tostring(source))\n    -- Add module action logic here.\n    return true\nend, { label = 'Example' })\n`
    );
  }
  
  console.log(chalk.green(`\n✓ Module ${moduleName} created successfully!`));
  console.log(chalk.gray(`\n  Location: ${moduleDir}`));
  console.log(chalk.yellow(`  Run \`obelisk registry:generate\` before starting the server so core picks it up.\n`));
}

async function generateModel(moduleDir, moduleName) {
  await fs.ensureDir(path.join(moduleDir, 'server', 'models'));
  
  const modelContent = `--- ${moduleName} Model
${moduleName} = BaseModel:new()
${moduleName}.table = '${moduleName.toLowerCase()}s'
${moduleName}.primaryKey = 'id'
${moduleName}.timestamps = true
${moduleName}.fillable = {'data'}
${moduleName}.hidden = {}
${moduleName}.casts = {data = 'json'}

--- Define relationships here
-- Example: function ${moduleName}:user()
--     return self:belongsTo(User, 'user_id')
-- end

return ${moduleName}
`;
  
  await fs.writeFile(path.join(moduleDir, 'server', 'models', `${moduleName}.lua`), modelContent);
  console.log(chalk.gray(`  ✓ Created model: ${moduleName}.lua`));
}

async function generateMigration(moduleDir, moduleName) {
  const migrationsDir = path.join(moduleDir, 'server', 'migrations');
  await fs.ensureDir(migrationsDir);

  const tableName = `${moduleName.toLowerCase()}s`;
  const migrationName = `${buildMigrationTimestamp()}_create_${tableName}_table`;
  const migrationContent = `--- Migration: Create ${tableName} table
return {
    up = function()
        Schema.create('${tableName}', function(table)
            table:id()
            table:json('data')
            table:timestamps()
        end)

        print('[Migration] Created ${tableName} table')
    end,

    down = function()
        Schema.drop('${tableName}')
        print('[Migration] Dropped ${tableName} table')
    end
}
`;

  await fs.writeFile(path.join(migrationsDir, `${migrationName}.lua`), migrationContent);
  await registerMigration(path.join(moduleDir, 'server', 'migrations.json'), migrationName);
  console.log(chalk.gray(`  ✓ Created migration for ${moduleName}`));
}

async function generateSeeder(moduleDir, moduleName) {
  await fs.ensureDir(path.join(moduleDir, 'server', 'seeders'));
  
  const seederContent = `--- Seeder: ${moduleName} Data
return {
    run = function()
        print('[Seeder] Seeding ${moduleName} data...')
        
        -- Example seed data
        local items = {
            {data = json.encode({example = 1})},
            {data = json.encode({example = 2})}
        }

        for _, item in ipairs(items) do
            Database.insertSync(
                'INSERT INTO ${moduleName.toLowerCase()}s (data, created_at, updated_at) VALUES (?, ?, ?)',
                {item.data, os.time(), os.time()}
            )
        end
        
        print('[Seeder] Seeded ' .. #items .. ' ${moduleName.toLowerCase()}s')
    end
}
`;
  
  await fs.writeFile(path.join(moduleDir, 'server', 'seeders', `${moduleName}Seeder.lua`), seederContent);
  console.log(chalk.gray(`  ✓ Created seeder for ${moduleName}`));
}

async function generateServerService(moduleDir, moduleName) {
  await fs.ensureDir(path.join(moduleDir, 'server', 'services'));
  
  const serviceContent = `--- ${moduleName}Service - Server-side business logic
${moduleName}Service = {}

function ${moduleName}Service.initialize()
    print('[${moduleName}Service] Initialized')
end

--- Add your service methods here

return ${moduleName}Service
`;
  
  await fs.writeFile(path.join(moduleDir, 'server', 'services', `${moduleName}Service.lua`), serviceContent);
  console.log(chalk.gray(`  ✓ Created server service for ${moduleName}`));
}

module.exports = makeModule;
