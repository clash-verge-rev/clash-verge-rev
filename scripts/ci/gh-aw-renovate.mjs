import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const setup = '.github/workflows/copilot-setup-steps.yml'
const action =
  /^(\s*uses: github\/gh-aw-actions\/setup-cli@)([a-f0-9]{40})( # (v\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?))$/

export function inspectUpdate(files, before, after) {
  if (files.length !== 1 || files[0] !== setup) {
    throw new Error('Expected only the gh-aw setup action to change')
  }
  const oldLines = before.split('\n')
  const newLines = after.split('\n')
  const changed = oldLines.flatMap((line, i) =>
    line === newLines[i] ? [] : [i],
  )
  if (oldLines.length !== newLines.length || changed.length !== 1) {
    throw new Error('Expected exactly one changed action pin')
  }
  const oldPin = oldLines[changed[0]].match(action)
  const newPin = newLines[changed[0]].match(action)
  if (!oldPin || !newPin || oldPin[1] !== newPin[1]) {
    throw new Error('Expected a pinned gh-aw setup action update')
  }
  return { sha: newPin[2], version: newPin[4] }
}

export function updateVersion(content, version) {
  const lines = content.split('\n')
  const matches = lines.flatMap((line, i) => (action.test(line) ? [i] : []))
  if (matches.length !== 1) throw new Error('Expected one gh-aw setup action')
  const i = matches[0]
  if (
    !/^\s+with:\s*$/.test(lines[i + 1] ?? '') ||
    !/^\s+version: v\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?\s*$/.test(
      lines[i + 2] ?? '',
    )
  ) {
    throw new Error(
      'Expected a pinned gh-aw CLI version after the setup action',
    )
  }
  lines[i + 2] = lines[i + 2].replace(/version: .*/, `version: ${version}`)
  return lines.join('\n')
}

export function verifySetup(content, version, sha) {
  const pins = content.split('\n').flatMap((line) => {
    const match = line.match(action)
    return match ? [match] : []
  })
  if (
    pins.length !== 1 ||
    pins[0][2] !== sha ||
    pins[0][4] !== version ||
    updateVersion(content, version) !== content
  ) {
    throw new Error(
      'gh-aw setup action and CLI version do not match the Renovate update',
    )
  }
}

function git(...args) {
  return execFileSync('git', args, { encoding: 'utf8' })
}

function requireCommit(sha) {
  if (!/^[a-f0-9]{40}$/i.test(sha)) {
    throw new Error(`Invalid commit SHA: ${sha}`)
  }
  try {
    git('cat-file', '-e', `${sha}^{commit}`)
  } catch {
    throw new Error(
      `Commit ${sha} is not available locally; fetch the base and pull request history before inspecting the update`,
    )
  }
}

function commitPayload(repository, branch, head) {
  const entries = git('diff', '--cached', '--name-status', '--no-renames', '-z')
    .split('\0')
    .filter(Boolean)
  const additions = []
  const deletions = []
  for (let i = 0; i < entries.length; i += 2) {
    const [status, path] = entries.slice(i, i + 2)
    if (status === 'D') {
      deletions.push({ path })
    } else if (status === 'A' || status === 'M') {
      if (!git('ls-files', '--stage', '--', path).startsWith('100644 ')) {
        throw new Error(`Cannot commit a non-regular file: ${path}`)
      }
      const contents = execFileSync('git', ['show', `:${path}`]).toString(
        'base64',
      )
      additions.push({ path, contents })
    } else {
      throw new Error(`Unsupported staged change: ${status} ${path}`)
    }
  }
  return {
    query:
      'mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }',
    variables: {
      input: {
        branch: { repositoryNameWithOwner: repository, branchName: branch },
        expectedHeadOid: head,
        message: { headline: 'chore: upgrade agentic workflows' },
        fileChanges: { additions, deletions },
      },
    },
  }
}

if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(process.argv[1]).href
) {
  const [command, base, head] = process.argv.slice(2)
  if (command === 'inspect') {
    requireCommit(base)
    requireCommit(head)
    const mergeResult = spawnSync('git', ['merge-base', '--all', base, head], {
      encoding: 'utf8',
    })
    if (mergeResult.error) throw mergeResult.error
    if (mergeResult.status === 1 && !mergeResult.stdout) {
      throw new Error(
        `Could not find a merge base between ${base} and ${head}; the histories are unrelated`,
      )
    }
    if (mergeResult.status !== 0) {
      throw new Error(
        mergeResult.stderr ||
          `git merge-base failed with status ${mergeResult.status}`,
      )
    }
    const mergeBases = mergeResult.stdout.trim().split(/\r?\n/).filter(Boolean)
    if (mergeBases.length === 0) {
      throw new Error(
        `Could not find a merge base between ${base} and ${head}; the histories are unrelated`,
      )
    }
    if (mergeBases.length > 1) {
      throw new Error(
        `Found multiple merge bases between ${base} and ${head}; refusing to inspect an ambiguous history`,
      )
    }
    const [mergeBase] = mergeBases
    const files = git('diff', '--name-only', '-z', mergeBase, head)
      .split('\0')
      .filter(Boolean)
    const result = inspectUpdate(
      files,
      git('show', `${mergeBase}:${setup}`),
      git('show', `${head}:${setup}`),
    )
    console.log(`sha=${result.sha}\nversion=${result.version}`)
  } else if (
    command === 'update' &&
    /^v\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(base ?? '')
  ) {
    writeFileSync(setup, updateVersion(readFileSync(setup, 'utf8'), base))
  } else if (command === 'verify' && base && head) {
    verifySetup(readFileSync(setup, 'utf8'), base, head)
  } else if (
    command === 'commit-payload' &&
    process.env.GITHUB_REPOSITORY &&
    base &&
    head
  ) {
    console.log(
      JSON.stringify(commitPayload(process.env.GITHUB_REPOSITORY, base, head)),
    )
  } else {
    throw new Error(
      'Expected inspect BASE HEAD, update VERSION, verify VERSION SHA, or commit-payload BRANCH HEAD',
    )
  }
}
