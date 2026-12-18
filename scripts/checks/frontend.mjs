const isFrontendApp = (path) =>
  (/^(src|tests)\//.test(path) && !/\.mdx?$/.test(path)) ||
  path === '.github/workflows/frontend-check.yml' ||
  /^(package\.json|pnpm-(lock|workspace)\.yaml|\.npmrc)$/.test(path) ||
  /^(biome|knip|tsconfig(\.[^/]+)?)\.jsonc?$/.test(path) ||
  /^(eslint|vite|vitest)\.config\.[^/]+$/.test(path) ||
  /^scripts\/i18n\/(generate|cleanup)\.mjs$/.test(path) ||
  path === 'scripts/checks/architecture.mjs' ||
  path === 'scripts/contract/generate.mjs'
const isFrontendScript = (path) =>
  path === '.githooks/setup.mjs' ||
  path === 'makefiles/frontend.toml' ||
  /^scripts\/.*\.(jsx?|tsx?|[mc][jt]s|json|s?css|sass|html)$/.test(path)
export const isFrontend = (path) =>
  isFrontendApp(path) || isFrontendScript(path)

export function frontendScope(paths) {
  if (paths.some(isFrontendApp)) return 'full'
  return paths.some(isFrontendScript) ? 'scripts' : null
}
