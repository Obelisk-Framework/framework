const inquirer = require('inquirer');
const fs = require('fs-extra');
const path = require('path');
const chalk = require('chalk');

const TARGETS = [
  { value: 'module', label: 'Module' },
  { value: 'plugin', label: 'Plugin' },
];

function normalizeName(value) {
  const normalized = String(value || '').trim();
  if (!/^[A-Za-z][A-Za-z0-9]*(?:[\s_-]+[A-Za-z0-9]+)*$/.test(normalized)) {
    throw new Error('Name must start with a letter and contain only letters, numbers, spaces, hyphens, or underscores');
  }
  const words = normalized.match(/[A-Za-z0-9]+/g);
  const pascal = words.map((word) => word[0].toUpperCase() + word.slice(1)).join('');
  return { pascal, slug: words.join('-').toLowerCase() };
}

function assertTargetName(name) {
  if (!/^[A-Za-z0-9][A-Za-z0-9 _-]*$/.test(name || '') || name !== name.trim()) {
    throw new Error('Target name must be a single module or plugin directory name');
  }
  normalizeName(name);
}

function targetDirectory(root, targetType, targetName) {
  if (!TARGETS.some((target) => target.value === targetType)) {
    throw new Error('Choose either a module or a plugin target');
  }
  assertTargetName(targetName);
  return path.join(root, `${targetType}s`, targetName);
}

async function resolveTarget(options, root) {
  const moduleName = options.module;
  const pluginName = options.plugin;
  if (moduleName && pluginName) throw new Error('Choose --module or --plugin, not both');
  if (moduleName || pluginName) {
    return {
      targetType: moduleName ? 'module' : 'plugin',
      targetName: moduleName || pluginName,
    };
  }

  const { targetType } = await inquirer.prompt([{
    type: 'list',
    name: 'targetType',
    message: 'Create this in a module or plugin?',
    choices: TARGETS.map(({ value, label }) => ({ name: label, value })),
  }]);
  const directories = await fs.readdir(path.join(root, `${targetType}s`), { withFileTypes: true }).catch(() => []);
  const choices = directories.filter((entry) => entry.isDirectory()).map((entry) => entry.name).sort();
  if (choices.length === 0) throw new Error(`No ${targetType}s found in ${path.join(root, `${targetType}s`)}`);
  const { targetName } = await inquirer.prompt([{
    type: 'list',
    name: 'targetName',
    message: `Select ${targetType}:`,
    choices,
  }]);
  return { targetType, targetName };
}

function componentSource(name) {
  return `<template>\n  <div class="p-4">\n    <h2 class="text-lg font-semibold">${name}</h2>\n  </div>\n</template>\n`;
}

function assetFiles(kind, name, targetType, targetName, routePath) {
  const { pascal, slug } = normalizeName(name);
  const targetSlug = normalizeName(targetName).slug;
  const component = componentSource(pascal);
  const componentPath = `web/components/${pascal}.vue`;

  if (kind === 'page') {
    const resolvedPath = routePath || `/${targetType}/${targetSlug}/${slug}`;
    if (!resolvedPath.startsWith('/') || /[\s?#]/.test(resolvedPath)) {
      throw new Error('Route path must start with / and may not contain spaces, ? or #');
    }
    const routeName = `${targetType}:${targetSlug}:${slug}`;
    return [
      [`web/pages/${pascal}.vue`, component],
      [`web/routes/${pascal}.js`, `export default [{\n  path: ${JSON.stringify(resolvedPath)},\n  name: ${JSON.stringify(routeName)},\n  component: () => import('../pages/${pascal}.vue'),\n}]\n`],
    ];
  }

  if (kind === 'component') return [[componentPath, component]];

  if (kind === 'element') {
    return [
      [componentPath, component],
      [`web/globalElements/${pascal}.js`, `import { defineAsyncComponent } from 'vue'\n\nexport default [{\n  name: ${JSON.stringify(`${targetType}:${targetSlug}:${slug}`)},\n  component: defineAsyncComponent(() => import('../components/${pascal}.vue')),\n  defaultVisible: false,\n  positionable: false,\n}]\n`],
    ];
  }

  if (kind === 'store') {
    return [[`web/stores/use${pascal}Store.js`, `import { reactive } from 'vue'\n\nconst state = reactive({ value: null })\n\nexport function use${pascal}Store() {\n  return {\n    state,\n    set(value) { state.value = value },\n    reset() { state.value = null },\n  }\n}\n`]];
  }

  throw new Error(`Unsupported web asset: ${kind}`);
}

async function createWebAsset({ kind, name, targetType, targetName, routePath, root = process.cwd() }) {
  const targetRoot = targetDirectory(root, targetType, targetName);
  const targetStat = await fs.stat(targetRoot).catch(() => null);
  if (!targetStat || !targetStat.isDirectory()) throw new Error(`Target directory does not exist: ${targetRoot}`);

  const files = assetFiles(kind, name, targetType, targetName, routePath)
    .map(([relative, content]) => [path.join(targetRoot, relative), content]);
  for (const [filePath] of files) {
    if (await fs.pathExists(filePath)) throw new Error(`File already exists: ${filePath}`);
  }

  const written = [];
  try {
    for (const [filePath, content] of files) {
      await fs.ensureDir(path.dirname(filePath));
      await fs.writeFile(filePath, content, { flag: 'wx' });
      written.push(filePath);
    }
  } catch (error) {
    await Promise.all(written.map((filePath) => fs.remove(filePath)));
    throw error;
  }
  return files.map(([filePath]) => filePath);
}

async function makeWebAsset(kind, name, options = {}) {
  const root = options.root || process.cwd();
  try {
    if (!name) {
      const answer = await inquirer.prompt([{
        type: 'input',
        name: 'name',
        message: `${kind[0].toUpperCase()}${kind.slice(1)} name:`,
        validate: (value) => value.trim().length > 0 || `${kind} name is required`,
      }]);
      name = answer.name;
    }
    const { targetType, targetName } = await resolveTarget(options, root);
    const files = await createWebAsset({
      kind,
      name,
      targetType,
      targetName,
      routePath: options.path,
      root,
    });
    console.log(chalk.green(`\n✓ Created ${kind}: ${files.join(', ')}\n`));
    return files;
  } catch (error) {
    console.error(chalk.red(`✗ ${error.message}`));
    process.exitCode = 1;
    return null;
  }
}

makeWebAsset.createWebAsset = createWebAsset;
makeWebAsset.assertTargetName = assertTargetName;
module.exports = makeWebAsset;
