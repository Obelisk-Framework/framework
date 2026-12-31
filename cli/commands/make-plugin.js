const inquirer = require('inquirer');
const fs = require('fs-extra');
const path = require('path');
const chalk = require('chalk');
const { buildMigrationTimestamp, registerMigration } = require('../utils');
const makeWebAsset = require('./make-web-asset');
const generateClientLayout = require('./client-layout');

async function makePlugin(name) {
  console.log(chalk.blue('\n🔌 Obelisk Plugin Generator\n'));
  
  // Prompt for plugin name if not provided
  if (!name) {
    const answer = await inquirer.prompt([
      {
        type: 'input',
        name: 'name',
        message: 'Plugin name:',
        validate: (input) => input.length > 0 || 'Plugin name is required'
      }
    ]);
    name = answer.name;
  }
  
  // Convert to PascalCase
  const pluginName = name.charAt(0).toUpperCase() + name.slice(1);
  const pluginDir = path.join(process.cwd(), 'plugins', pluginName);
  
  // Check if plugin already exists
  if (await fs.pathExists(pluginDir)) {
    console.log(chalk.red(`✗ Plugin ${pluginName} already exists`));
    return;
  }

  const frameworkMajor = await getFrameworkMajor();
  if (frameworkMajor === null) {
    console.log(chalk.red('✗ Could not read a semantic version from fxmanifest.lua'));
    return;
  }
  
  // Ask for plugin details
  const details = await inquirer.prompt([
    {
      type: 'input',
      name: 'description',
      message: 'Plugin description:',
      default: `${pluginName} plugin for Obelisk`
    },
    {
      type: 'input',
      name: 'author',
      message: 'Author name:',
      default: 'Your Name'
    },
    {
      type: 'checkbox',
      name: 'features',
      message: 'Select features to include:',
      choices: [
        { name: 'Database Tables', value: 'database', checked: true },
        { name: 'Actions', value: 'actions', checked: true },
        { name: 'Interactions', value: 'interactions' },
        { name: 'Keybinds', value: 'keybinds' },
        { name: 'Commands', value: 'commands' },
        { name: 'Vue UI Page', value: 'vue', checked: true },
        { name: 'Client Actions', value: 'clientActions' },
        { name: 'Client Commands', value: 'clientCommands' },
        { name: 'Client Events', value: 'clientEvents' },
        { name: 'Client NUI Callbacks', value: 'clientNui' },
        { name: 'Client Services', value: 'clientServices' },
        { name: 'Client Main', value: 'clientMain', checked: true },
        { name: 'API Endpoints', value: 'api' }
      ]
    }
  ]);

  if (details.features.includes('vue')) {
    makeWebAsset.assertTargetName(pluginName);
  }
  
  console.log(chalk.cyan(`\n📦 Creating plugin: ${pluginName}...\n`));
  
  // Create plugin directory structure
  await fs.ensureDir(pluginDir);
  await fs.ensureDir(path.join(pluginDir, 'server'));
  await fs.ensureDir(path.join(pluginDir, 'shared'));
  
  // Create config file
  const configContent = `Config = {}

Config.Debug = false

-- Add your plugin configuration here

return Config
`;
  
  await fs.writeFile(path.join(pluginDir, 'shared', 'config.lua'), configContent);
  await fs.writeJson(path.join(pluginDir, 'plugin.json'), {
    name: pluginName,
    frameworkMajor,
    dependencies: { modules: [], plugins: [] },
    optionalDependencies: { modules: [], plugins: [] }
  }, { spaces: 2 });
  
  // Generate selected features
  if (details.features.includes('database')) {
    await generatePluginMigration(pluginDir, pluginName);
  }
  
  if (details.features.includes('actions')) {
    await generatePluginActions(pluginDir, pluginName);
  }
  
  if (details.features.includes('commands')) {
    await generatePluginCommands(pluginDir, pluginName);
  }
  
  if (details.features.includes('vue')) {
    await generatePluginVue(pluginName);
  }
  
  // Create main server file
  await generatePluginServer(pluginDir, pluginName);
  
  await generateClientLayout(pluginDir, pluginName, details.features, {
    namespace: 'plugin',
    clientMainContent: `--- ${pluginName} Plugin - Client Main
print('[${pluginName}] Client loading...')

-- Initialize client-side logic
Citizen.CreateThread(function()
    print('[${pluginName}] Client loaded successfully!')
end)
`,
  });
  
  // Create README
  const readmeContent = `# ${pluginName} Plugin

## Description
${details.description}

## Author
${details.author}

## Features
${details.features.map(f => `- ${f}`).join('\n')}

## Installation
This plugin loads as part of the \`core\` resource. Place it in the \`plugins/\` directory and restart \`core\` (or the whole server) to pick it up.

## Client and web files
Selected client Lua files live under \`client/\`; the framework recursively loads them before client bootstrap. Vue pages use the shared framework web build and are registered by generated fragments under \`web/routes/\` or arrays in \`web/routes.js\`. Global overlays use generated fragments under \`web/globalElements/\` or arrays in \`web/globalElements.js\`. Add components, stores, and composables under \`web/components/\`, \`web/stores/\`, and \`web/composables/\`. No plugin-local web package is needed.

## Configuration
Edit \`shared/config.lua\` to configure the plugin.

## Dependencies
Declare hard and optional module/plugin dependencies in \`plugin.json\`.

## Usage
Add usage instructions here.
`;
  
  await fs.writeFile(path.join(pluginDir, 'README.md'), readmeContent);

  console.log(chalk.green(`\n✓ Plugin ${pluginName} created successfully!`));
  console.log(chalk.gray(`\n  Location: ${pluginDir}`));

  console.log(chalk.yellow(`  Run \`obelisk registry:generate\` before starting the server so core picks it up.\n`));
}

async function getFrameworkMajor() {
  for (const file of [path.join(process.cwd(), 'fxmanifest.lua'), path.join(__dirname, '..', '..', 'fxmanifest.lua')]) {
    let manifest;
    try {
      manifest = await fs.readFile(file, 'utf8');
    } catch (_) {
      continue;
    }
    const match = manifest.match(/^\s*version\s+['"](\d+)\.\d+\.\d+['"]/m);
    return match ? Number(match[1]) : null;
  }
  return null;
}

async function generatePluginMigration(pluginDir, pluginName) {
  const migrationsDir = path.join(pluginDir, 'server', 'migrations');
  await fs.ensureDir(migrationsDir);

  const tableName = `${pluginName.toLowerCase()}_data`;
  const migrationName = `${buildMigrationTimestamp()}_create_${tableName}_table`;
  const migrationContent = `--- Migration: Create ${tableName} table
return {
    up = function()
        Schema.create('${tableName}', function(table)
            table:id()
            table:json('data')
            table:timestamps()
        end)

        print('[${pluginName}] Created ${tableName} table')
    end,

    down = function()
        Schema.drop('${tableName}')
        print('[${pluginName}] Dropped ${tableName} table')
    end
}
`;

  await fs.writeFile(path.join(migrationsDir, `${migrationName}.lua`), migrationContent);
  await registerMigration(path.join(pluginDir, 'server', 'migrations.json'), migrationName);
  console.log(chalk.gray(`  ✓ Created migration`));
}

async function generatePluginActions(pluginDir, pluginName) {
  await fs.ensureDir(path.join(pluginDir, 'server', 'actions'));
  
  const actionContent = `-- Example action for ${pluginName}
ActionService.register('plugin_${pluginName.toLowerCase()}_example', function(player, data)
    if not player or type(player.getSource) ~= 'function' then return false, 'Player not found' end
    local source = player:getSource()
    print('[${pluginName}] Example action triggered by player ' .. tostring(source))
    
    -- Add your action logic here
    return true
end, { label = 'Example' })
`;
  
  await fs.writeFile(path.join(pluginDir, 'server', 'actions', 'ExampleAction.lua'), actionContent);
  console.log(chalk.gray(`  ✓ Created example action`));
}

async function generatePluginCommands(pluginDir, pluginName) {
  await fs.ensureDir(path.join(pluginDir, 'server', 'commands'));
  
  const commandContent = `-- Example command for ${pluginName}
Obelisk.registerCommand('${pluginName.toLowerCase()}', function(player, args, rawCommand)
    -- Add your command logic here
    NotificationService.info(player, '${pluginName}', 'Command executed!')
end, false)
`;
  
  await fs.writeFile(path.join(pluginDir, 'server', 'commands', 'ExampleCommand.lua'), commandContent);
  console.log(chalk.gray(`  ✓ Created example command`));
}

async function generatePluginVue(pluginName) {
  await makeWebAsset.createWebAsset({
    kind: 'page',
    name: pluginName,
    targetType: 'plugin',
    targetName: pluginName,
    root: process.cwd(),
  });
}

async function generatePluginServer(pluginDir, pluginName) {
  await fs.ensureDir(path.join(pluginDir, 'server'));
  
  const serverContent = `--- ${pluginName} Plugin - Server Main
print('[${pluginName}] Loading...')

-- Initialize plugin
Citizen.CreateThread(function()
    print('[${pluginName}] Loaded successfully!')
end)

`;
  
  await fs.writeFile(path.join(pluginDir, 'server', 'main.lua'), serverContent);
  console.log(chalk.gray(`  ✓ Created server main file`));
}

module.exports = makePlugin;
