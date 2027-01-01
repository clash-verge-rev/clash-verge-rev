export type SearchMatcherOptions = {
  matchCase?: boolean
  matchWholeWord?: boolean
  useRegularExpression?: boolean
}

export type CompileStringMatcherResult = {
  matcher: (content: string) => boolean
  isValid: boolean
}

const escapeRegex = (value: string) => {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

const buildRegex = (pattern: string, flags: string) => {
  try {
    return new RegExp(pattern, flags)
  } catch {
    return null
  }
}

export const buildSearchRegex = (
  query: string,
  { matchCase, matchWholeWord, useRegularExpression }: SearchMatcherOptions,
  global = false,
) => {
  let pattern = query
  if (!useRegularExpression) {
    pattern = escapeRegex(query)
    if (matchWholeWord) pattern = `\\b${pattern}\\b`
  }
  return buildRegex(pattern, `${global ? 'g' : ''}${matchCase ? '' : 'i'}`)
}

export const compileStringMatcher = (
  query: string,
  options: SearchMatcherOptions = {},
): CompileStringMatcherResult => {
  if (!query) return { matcher: () => true, isValid: true }

  if (options.useRegularExpression || options.matchWholeWord) {
    const regex = buildSearchRegex(query, options)
    if (!regex) return { matcher: () => false, isValid: false }
    return { matcher: (content: string) => regex.test(content), isValid: true }
  }

  if (options.matchCase) {
    return {
      matcher: (content: string) => content.includes(query),
      isValid: true,
    }
  }

  const target = query.toLowerCase()
  return {
    matcher: (content: string) => content.toLowerCase().includes(target),
    isValid: true,
  }
}
