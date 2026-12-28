const fs = require('fs-extra');

async function getDirectories(source) {
  try {
    const items = await fs.readdir(source, { withFileTypes: true });
    return items.filter(item => item.isDirectory()).map(item => item.name);
  } catch (error) {
    return [];
  }
}

function buildMigrationTimestamp(now = new Date()) {
  const year = now.getFullYear();
  const month = String(now.getMonth() + 1).padStart(2, '0');
  const day = String(now.getDate()).padStart(2, '0');
  const hours = String(now.getHours()).padStart(2, '0');
  const minutes = String(now.getMinutes()).padStart(2, '0');
  const seconds = String(now.getSeconds()).padStart(2, '0');
  return `${year}_${month}_${day}_${hours}${minutes}${seconds}`;
}

async function registerMigration(migrationsJsonPath, migrationName) {
  let migrationsData = { migrations: [] };

  if (await fs.pathExists(migrationsJsonPath)) {
    migrationsData = await fs.readJson(migrationsJsonPath);
  }

  if (!migrationsData.migrations) {
    migrationsData.migrations = [];
  }

  if (!migrationsData.migrations.includes(migrationName)) {
    migrationsData.migrations.push(migrationName);
  }

  await fs.writeJson(migrationsJsonPath, migrationsData, { spaces: 2 });
}

module.exports = { buildMigrationTimestamp, getDirectories, registerMigration };
