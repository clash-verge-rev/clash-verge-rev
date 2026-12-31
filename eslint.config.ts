import eslintJS from '@eslint/js'
import eslintReact from '@eslint-react/eslint-plugin'
import { defineConfig } from 'eslint/config'
import { createTypeScriptImportResolver } from 'eslint-import-resolver-typescript'
import pluginESx from 'eslint-plugin-es-x'
import pluginImportX from 'eslint-plugin-import-x'
import pluginReactCompiler from 'eslint-plugin-react-compiler'
import pluginReactHooks from 'eslint-plugin-react-hooks'
import pluginReactRefresh from 'eslint-plugin-react-refresh'
import pluginUnusedImports from 'eslint-plugin-unused-imports'
import globals from 'globals'
import tseslint from 'typescript-eslint'

const nodeScripts = [
  'scripts-workflow/release.mjs',
  '.githooks/setup.mjs',
  'scripts/{build,checks,ci,contract,i18n,lib,moderation,release}/*.mjs',
]
const localStorageRestriction = {
  globals: ['localStorage'],
  checkGlobalObject: true,
}
const localStorageDestructuringMessage =
  'Keep the localStorage reference in the storage implementation (src/hooks/use-local-storage.ts).'

const serviceBoundary = {
  target: './src/services',
  from: './src/components',
  message: 'Services must not depend on UI components.',
}
const storeBoundary = {
  target: './src/store',
  from: './src/hooks/use-local-storage.ts',
  message: 'Keep persistence outside the event store.',
}
const storageHook = {
  regex: '^ahooks/(es|lib)/useLocalStorageState(/|$)',
  message: storeBoundary.message,
}

const boundaryRules = (
  layer?: 'services' | 'store',
  {
    allowCommands = false,
    allowInvoke = false,
    allowEvents = false,
    logTransport = false,
  } = {},
) => {
  const staticImport = (value: string) =>
    layer
      ? `ImportExpression[source.value=${value}]`
      : `ImportExpression:matches([source.value=${value}], [source.expressions.length=0][source.quasis.0.value.cooked=${value}])`
  const paths = [
    ...(!allowInvoke && !logTransport
      ? [
          {
            name: '@tauri-apps/api/core',
            importNames: ['invoke'],
            allowTypeImports: true,
            message: 'Invoke backend commands through services/cmds.',
          },
        ]
      : []),
    ...(!allowEvents
      ? [
          {
            name: '@tauri-apps/api/event',
            importNames: ['listen', 'emit', 'emitTo', 'once'],
            allowTypeImports: true,
            message:
              'The event bus owns Tauri event subscriptions and emissions.',
          },
        ]
      : []),
  ]
  const patterns = allowCommands
    ? []
    : [
        {
          regex: '(^|/)bindings(\\.ts)?$',
          importNames: ['commands'],
          allowTypeImports: true,
          message:
            'Only services/cmds may import generated command implementations.',
        },
      ]
  const modules = [
    ...(!allowInvoke ? ['@tauri-apps/api/core'] : []),
    ...(!allowEvents ? ['@tauri-apps/api/event'] : []),
  ]
  const syntax = modules.flatMap((name) => [
    {
      selector: staticImport(`'${name}'`),
      message:
        'Use the owned IPC service boundary instead of dynamically importing Tauri APIs.',
    },
    {
      selector: `CallExpression[callee.name='require'][arguments.0.value='${name}']`,
      message:
        'Use the owned IPC service boundary instead of requiring Tauri APIs.',
    },
    {
      selector: `TSImportEqualsDeclaration[moduleReference.expression.value='${name}']`,
      message: 'Use the owned IPC service boundary for Tauri APIs.',
    },
  ])
  if (logTransport) {
    const allowed = ['plugin:mihomo|ws_logs', 'plugin:mihomo|ws_disconnect']
      .map(
        (command) => `CallExpression[arguments.0.value="${command}"] > .callee`,
      )
      .join(', ')
    syntax.push(
      {
        selector: `Identifier[name="invoke"]:not(ImportSpecifier > Identifier):not(:matches(${allowed}))`,
        message:
          'The log transport may only open or close a Mihomo log stream.',
      },
      {
        selector: `ImportDeclaration[source.value="@tauri-apps/api/core"] > :matches(ImportNamespaceSpecifier, ImportSpecifier[imported.name="invoke"]:not([local.name="invoke"]))`,
        message:
          'Import the log transport invoke function by its original name.',
      },
      {
        selector: 'ExportAllDeclaration[source.value="@tauri-apps/api/core"]',
        message: 'The log transport may not re-export the Tauri IPC module.',
      },
    )
  }
  if (!allowCommands) {
    syntax.push(
      {
        selector: staticImport('/bindings(\\.ts)?$/'),
        message:
          'Only services/cmds may load generated command implementations.',
      },
      {
        selector:
          "CallExpression[callee.name='require'][arguments.0.value=/bindings(\\.ts)?$/]",
        message:
          'Only services/cmds may load generated command implementations.',
      },
      {
        selector:
          'TSImportEqualsDeclaration[moduleReference.expression.value=/bindings(\\.ts)?$/]',
        message:
          'Only services/cmds may load generated command implementations.',
      },
    )
  }
  if (layer) {
    syntax.push({
      selector:
        'ImportExpression[source.type="TemplateLiteral"][source.expressions.length=0]',
      message:
        'Use quotes for static import paths so import-x can check module boundaries.',
    })
  }
  syntax.push({
    selector:
      'VariableDeclarator[init.name=/^(window|self|globalThis)$/] > ObjectPattern > Property:matches([key.name="localStorage"], [key.value="localStorage"])',
    message: localStorageDestructuringMessage,
  })
  if (layer === 'store') {
    paths.push({
      name: 'ahooks',
      importNames: ['useLocalStorageState'],
      allowTypeImports: true,
      message: storeBoundary.message,
    })
    const hook = storageHook.regex.replaceAll('/', '\\/')
    syntax.push(
      { selector: staticImport(`/${hook}/`), message: storeBoundary.message },
      {
        selector: `CallExpression[callee.name='require'][arguments.0.value=/${hook}/]`,
        message: storeBoundary.message,
      },
    )
  }
  return {
    'no-restricted-imports': [
      'error',
      {
        paths,
        patterns: layer === 'store' ? [...patterns, storageHook] : patterns,
      },
    ],
    'no-restricted-syntax': ['error', ...syntax],
  }
}

export default defineConfig([
  pluginESx.configs['flat/restrict-to-es2022'],
  {
    files: ['**/*.{js,mjs,cjs,ts,mts,cts,jsx,tsx}'],
    ignores: nodeScripts,

    plugins: {
      js: eslintJS,
      // @ts-expect-error -- https://github.com/typescript-eslint/typescript-eslint/issues/11543
      'react-hooks': pluginReactHooks,
      'react-compiler': pluginReactCompiler,
      'es-x': pluginESx,
      'import-x': pluginImportX,
      'react-refresh': pluginReactRefresh,
      'unused-imports': pluginUnusedImports,
    },

    extends: [
      eslintJS.configs.recommended,
      tseslint.configs.recommended,
      eslintReact.configs['recommended-typescript'],
    ],

    languageOptions: {
      parserOptions: {
        projectService: {
          allowDefaultProject: [
            'eslint.config.ts',
            `vite.config.mts`,
            'tests/*.ts',
            'src/polyfills/*.js',
            'tests/*.mjs',
          ],
        },
      },
    },

    settings: {
      react: {
        version: 'detect',
      },
      'import-x/resolver-next': [
        createTypeScriptImportResolver({
          project: './tsconfig.json',
        }),
      ],
    },

    rules: {
      // React
      'react-hooks/rules-of-hooks': 'error',
      'react-hooks/exhaustive-deps': 'error',
      'react-compiler/react-compiler': 'error',
      'react-refresh/only-export-components': [
        'warn',
        { allowConstantExport: true },
      ],

      '@eslint-react/no-forward-ref': 'off',

      // React performance and production quality rules
      '@eslint-react/no-array-index-key': 'warn',
      '@eslint-react/no-children-count': 'error',
      '@eslint-react/no-children-for-each': 'error',
      '@eslint-react/no-children-map': 'error',
      '@eslint-react/no-children-only': 'error',
      '@eslint-react/jsx-no-children-prop': 'error',
      '@eslint-react/no-children-to-array': 'error',
      '@eslint-react/no-class-component': 'error',
      '@eslint-react/no-clone-element': 'error',
      '@eslint-react/no-create-ref': 'error',
      '@eslint-react/no-direct-mutation-state': 'error',
      '@eslint-react/no-implicit-key': 'error',
      '@eslint-react/no-set-state-in-component-did-mount': 'error',
      '@eslint-react/no-set-state-in-component-did-update': 'error',
      '@eslint-react/no-set-state-in-component-will-update': 'error',
      '@eslint-react/no-unstable-context-value': 'warn',
      '@eslint-react/no-unstable-default-props': 'warn',
      '@eslint-react/no-unused-class-component-members': 'error',
      '@eslint-react/no-unused-state': 'error',
      '@eslint-react/jsx-no-useless-fragment': 'warn',

      // TypeScript
      '@typescript-eslint/no-explicit-any': 'off',

      // unused-imports 代替 no-unused-vars
      '@typescript-eslint/no-unused-vars': 'off',
      'unused-imports/no-unused-imports': 'error',
      'unused-imports/no-unused-vars': [
        'warn',
        {
          vars: 'all',
          varsIgnorePattern: '^_',
          args: 'after-used',
          argsIgnorePattern: '^_',
          caughtErrorsIgnorePattern: '^ignore',
        },
      ],

      // Import
      'import-x/no-unresolved': 'error',
      'import-x/order': [
        'warn',
        {
          groups: [
            'builtin',
            'external',
            'internal',
            'parent',
            'sibling',
            'index',
          ],
          'newlines-between': 'always',
          alphabetize: {
            order: 'asc',
            caseInsensitive: true,
          },
        },
      ],

      // 其他常见
      'prefer-const': 'warn',
      'no-case-declarations': 'error',
      'no-fallthrough': 'error',
      'no-empty': ['warn', { allowEmptyCatch: true }],
    },
  },
  {
    files: ['**/*.{js,mjs,cjs,ts,mts,cts,jsx,tsx}'],
    ignores: [
      ...nodeScripts,
      'scripts/perf/*.{mjs,mts}',
      'eslint.config.ts',
      'vite.config.mts',
    ],
    languageOptions: { globals: globals.browser },
  },
  {
    files: ['eslint.config.ts', 'vite.config.mts'],
    languageOptions: { globals: globals.node },
  },
  {
    files: nodeScripts,
    extends: [eslintJS.configs.recommended],
    languageOptions: { globals: globals.node },
    rules: {
      'es-x/no-hashbang': 'off',
      'no-empty': ['warn', { allowEmptyCatch: true }],
      'no-unused-vars': [
        'warn',
        {
          varsIgnorePattern: '^_',
          args: 'after-used',
          argsIgnorePattern: '^_',
          caughtErrorsIgnorePattern: '^ignore',
        },
      ],
    },
  },
  {
    files: ['scripts/release/release.mjs'],
    rules: { 'es-x/no-object-groupby': 'off' },
  },
  {
    files: ['scripts/perf/*.{mjs,mts}'],
    languageOptions: {
      globals: globals.node,
      parserOptions: {
        projectService: false,
        project: './scripts/perf/tsconfig.node.json',
      },
    },
  },
  {
    files: ['src/**/*.{ts,tsx,js,jsx,mts,mjs}'],
    rules: {
      ...boundaryRules(),
      'no-restricted-globals': ['error', localStorageRestriction],
    },
  },
  {
    files: ['src/**/*.{ts,tsx}'],
    rules: {
      '@typescript-eslint/await-thenable': 'error',
      '@typescript-eslint/no-misused-promises': [
        'error',
        { checksVoidReturn: { attributes: false } },
      ],
      '@typescript-eslint/no-floating-promises': [
        'error',
        { ignoreVoid: true },
      ],
      '@typescript-eslint/no-base-to-string': 'error',
      '@typescript-eslint/no-misused-spread': 'error',
      '@typescript-eslint/no-for-in-array': 'error',
      '@typescript-eslint/no-array-delete': 'error',
      '@typescript-eslint/prefer-find': 'error',
      'no-useless-concat': 'error',
      '@typescript-eslint/switch-exhaustiveness-check': [
        'error',
        { considerDefaultExhaustiveForUnions: true },
      ],
      '@typescript-eslint/no-unsafe-argument': 'error',
      '@typescript-eslint/no-unnecessary-type-assertion': 'error',
      '@typescript-eslint/no-unsafe-type-assertion': 'error',
      '@typescript-eslint/no-unnecessary-condition': 'error',
      '@typescript-eslint/no-explicit-any': 'error',
      'react-hooks/set-state-in-effect': 'error',
    },
  },
  {
    files: ['src/{services,store}/**/*.{ts,tsx,js,jsx,mts,mjs}'],
    rules: {
      'import-x/no-restricted-paths': [
        'error',
        { zones: [serviceBoundary, storeBoundary] },
      ],
    },
  },
  {
    files: ['src/store/**/*.{ts,tsx,js,jsx,mts,mjs}'],
    rules: {
      ...boundaryRules('store'),
    },
  },
  {
    files: ['src/services/**/*.{ts,tsx,js,jsx,mts,mjs}'],
    rules: boundaryRules('services'),
  },
  {
    files: ['src/services/cmds.ts'],
    rules: boundaryRules('services', { allowCommands: true }),
  },
  {
    files: ['src/services/log-stream.ts'],
    rules: boundaryRules('services', { logTransport: true }),
  },
  {
    files: ['src/services/bindings.ts'],
    rules: boundaryRules('services', {
      allowCommands: true,
      allowInvoke: true,
    }),
  },
  {
    files: ['src/services/bus/**/*.{ts,tsx}'],
    rules: boundaryRules('services', { allowEvents: true }),
  },
  {
    files: [
      'src/components/proxy/proxy-chain.tsx',
      'src/components/proxy/proxy-groups-chain.tsx',
      'src/pages/proxies.tsx',
    ],
    rules: {
      '@typescript-eslint/no-floating-promises': [
        'error',
        { ignoreVoid: false },
      ],
    },
  },
  {
    // The storage implementation is the sole owner of direct localStorage access.
    files: ['src/hooks/use-local-storage.ts'],
    rules: {
      'no-restricted-globals': 'off',
    },
  },
])
