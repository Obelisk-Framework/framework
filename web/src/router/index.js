import { createRouter, createWebHistory } from 'vue-router';
import coreRoutes from './coreRoutes';

// Contributors may keep a hand-authored routes.js array and add generated
// pages as independent fragments without rewriting that registry.
const contributedRouteModules = import.meta.glob(
  [
    '../../../modules/*/web/routes.js',
    '../../../modules/*/web/routes/**/*.js',
    '../../../plugins/*/web/routes.js',
    '../../../plugins/*/web/routes/**/*.js',
  ],
  { eager: true }
);

const contributedRoutes = [];
for (const mod of Object.values(contributedRouteModules)) {
  if (Array.isArray(mod.default)) {
    contributedRoutes.push(...mod.default);
  }
}

const routes = [
  ...coreRoutes,
  ...contributedRoutes
];

const router = createRouter({
  history: createWebHistory(),
  routes,
});

export default router;
