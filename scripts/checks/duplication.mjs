import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { runJscpd } from 'jscpd'

import { sourceDiff } from './hooks.mjs'

const lines = 10
const scopes = {
  frontend: ['ts', 'tsx', 'mts', 'js', 'mjs', 'scss'],
  backend: ['rs', 'sh', 'nsi'],
}
const excluded = [
  '**/generated/**',
  '**/fixtures/**',
  '**/vendor/**',
  'src/services/bindings.ts',
  '**/target/**',
  '**/node_modules/**',
  '**/dist/**',
]

function additions(base, extensions) {
  const patches = sourceDiff(base, lines - 1, [
    ...extensions.map((ext) => `*.${ext}`),
    ...excluded.map((path) => `:(exclude,glob)${path}`),
  ])
  const counts = new Map()
  const candidates = []
  for (const { file, body } of patches) {
    let start
    let lastAdded
    let before = []
    let after = []
    for (const row of body.split('\n')) {
      if (row.startsWith('@@ ')) {
        start = Number(row.match(/ \+(\d+)/)[1])
        lastAdded = -lines
        before = []
        after = []
      } else if (start !== undefined && [' ', '+', '-'].includes(row[0])) {
        const text = row.slice(1).trim()
        if (row[0] === '+') lastAdded = after.length
        for (const [buffer, delta] of [
          [before, -1],
          [after, 1],
        ]) {
          if (row[0] === (delta === 1 ? '-' : '+')) continue
          buffer.push(text)
          if (buffer.length < lines) continue
          const key = buffer.slice(-lines).join('\n')
          counts.set(key, (counts.get(key) ?? 0) + delta)
          if (delta === 1 && lastAdded >= buffer.length - lines)
            candidates.push({ file, line: start + buffer.length - lines, key })
        }
      }
    }
  }
  const added = candidates.filter(({ key }) => counts.get(key) > 0)
  return ({ name, start, end }) =>
    added.some(
      ({ file, line }) =>
        file === name && line >= start && line + lines - 1 <= end,
    )
}

function scan(extensions) {
  const output = mkdtempSync(join(tmpdir(), 'duplication-'))
  try {
    const result = runJscpd(
      [
        '.',
        '--reporters',
        'json',
        '--output',
        output,
        '--pattern',
        `**/*.{${extensions.join(',')}}`,
        '--ignore',
        excluded.join(','),
        '--mode',
        'mild',
        '--min-lines',
        String(lines),
        '--min-tokens',
        '80',
        '--similarity=0.8',
        '--min-nodes',
        '60',
      ],
      { encoding: 'utf8' },
    )
    if (result.error) throw result.error
    if (result.status !== 0)
      throw new Error(
        `jscpd failed (${result.signal ?? result.status}): ${result.stderr || result.stdout}`,
      )
    return JSON.parse(readFileSync(join(output, 'jscpd-report.json'), 'utf8'))
  } finally {
    rmSync(output, { recursive: true, force: true })
  }
}

export function report({ base, scope }) {
  if (scope !== undefined && !Object.hasOwn(scopes, scope))
    throw new Error(`Unknown duplication scope: ${scope}`)
  const extensions = scope ? scopes[scope] : Object.values(scopes).flat()
  const changed = base === undefined ? null : additions(base, extensions)
  const {
    statistics: { total },
    duplicates,
  } = scan(extensions)
  if (!total.sources) throw new Error('No sources scanned')
  const matches = duplicates.filter(
    ({ firstFile, secondFile }) =>
      !changed || changed(firstFile) || changed(secondFile),
  )
  console.log(
    `${scope ?? 'all'}: ${total.sources} sources, ${total.clones} clone pairs, ${total.duplicatedLines} duplicated lines (${total.percentage.toFixed(2)}%)`,
  )
  console.log(
    `${matches.length} ${changed ? 'incremental ' : ''}pairs to review`,
  )
  const location = ({ name, start, end }) => `${name}:${start}-${end}`
  for (const { firstFile, secondFile, method, similarity } of matches) {
    const score = method === 'ast' ? ` (AST ${similarity.toFixed(2)})` : ''
    console.log(`${location(firstFile)} ~ ${location(secondFile)}${score}`)
  }
}
