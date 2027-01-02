const fs = require('fs-extra');
const path = require('path');

function clientFileContent(kind, name, commandName, namespace) {
  if (kind === 'clientActions') {
    return `-- Client actions for ${name}. This file loads from client/actions.\n-- Add client-side interaction handlers here.\n`;
  }
  if (kind === 'clientCommands') {
    return `RegisterCommand('${commandName}', function()\n    print('[${name}] client command ran')\nend, false)\n`;
  }
  if (kind === 'clientEvents') {
    return `AddEventHandler('onClientResourceStart', function(resourceName)\n    if resourceName ~= GetCurrentResourceName() then return end\n    print('[${name}] client event handlers loaded')\nend)\n`;
  }
  if (kind === 'clientNui') {
    return `WebView.on('${commandName}:example', function(data)\n    return { ok = true }\nend)\n`;
  }
  if (kind === 'clientServices') {
    const namePart = (name.match(/[A-Za-z0-9]+/g) || [])
      .map((part) => part[0].toUpperCase() + part.slice(1))
      .join('') || 'Generated';
    const serviceName = `${namespace[0].toUpperCase()}${namespace.slice(1)}${namePart}`;
    return `${serviceName}ClientService = {}\n\nfunction ${serviceName}ClientService.initialize()\n    print('[${serviceName}ClientService] Initialized')\nend\n\nreturn ${serviceName}ClientService\n`;
  }
  return `-- Loaded before core/client/bootstrap.lua.\nprint('[${name}] Client main loaded')\n`;
}

const CLIENT_PATHS = {
  clientActions: ['actions', 'ExampleAction.lua'],
  clientCommands: ['commands', 'ExampleCommand.lua'],
  clientEvents: ['events', 'Events.lua'],
  clientNui: ['nui', 'Callbacks.lua'],
  clientServices: ['services', 'ClientService.lua'],
};

async function generateClientLayout(targetDir, name, features, { clientMainContent, namespace = 'client' } = {}) {
  const selected = new Set(features);
  const nameSlug = name
    .replace(/([a-z])([A-Z])/g, '$1_$2')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '');
  const commandName = `${namespace}_${nameSlug}`;
  const output = [];
  for (const feature of Object.keys(CLIENT_PATHS)) {
    if (!selected.has(feature)) continue;
    const [directory, fileName] = CLIENT_PATHS[feature];
    output.push([
      path.join(targetDir, 'client', directory, fileName),
      clientFileContent(feature, name, commandName, namespace),
    ]);
  }
  if (selected.has('clientMain')) {
    output.push([
      path.join(targetDir, 'client', 'main.lua'),
      clientMainContent || clientFileContent('clientMain', name, commandName, namespace),
    ]);
  }

  for (const [filePath] of output) {
    if (await fs.pathExists(filePath)) throw new Error(`Client scaffold file already exists: ${filePath}`);
  }

  for (const [filePath, content] of output) {
    await fs.ensureDir(path.dirname(filePath));
    await fs.writeFile(filePath, content, { flag: 'wx' });
  }
  return output.map(([filePath]) => filePath);
}

module.exports = generateClientLayout;
