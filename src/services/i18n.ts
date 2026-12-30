import i18n from 'i18next'
import { initReactI18next } from 'react-i18next'

import {
  isLocalStorageDefined,
  readStorageItem,
  writeStorageItem,
} from '@/hooks/use-local-storage'

export const supportedLanguages = [
  'en',
  'ru',
  'zh',
  'fa',
  'tt',
  'id',
  'ar',
  'ko',
  'tr',
  'de',
  'es',
  'jp',
  'zhtw',
  'pt',
  'vi',
]

export const FALLBACK_LANGUAGE = 'zh'
const LANGUAGE_STORAGE_KEY = 'verge-language'

const normalizeLanguage = (language?: string) =>
  language?.toLowerCase().replace(/_/g, '-')

const languageAliases = new Map([
  ['ja', 'jp'],
  ['zh-tw', 'zhtw'],
  ['zh-hk', 'zhtw'],
  ['zh-hant', 'zhtw'],
  ['zh-mo', 'zhtw'],
  ['zh-cht', 'zhtw'],
])
const maxLanguageTagLength = Math.max(
  ...[...supportedLanguages, ...languageAliases.keys()].map(
    (tag) => tag.length,
  ),
)

export const resolveSupportedLanguage = (language?: string) => {
  const normalized = normalizeLanguage(language)
  if (!normalized) return undefined

  let end =
    normalized.length <= maxLanguageTagLength
      ? normalized.length
      : normalized.lastIndexOf('-', maxLanguageTagLength)
  while (end > 0) {
    const prefix = normalized.slice(0, end)
    const alias = languageAliases.get(prefix)
    if (alias) return alias
    if (supportedLanguages.includes(prefix)) return prefix
    end = normalized.lastIndexOf('-', end - 1)
  }
  return undefined
}

export const resolveLanguage = (language?: string) =>
  resolveSupportedLanguage(language) ?? FALLBACK_LANGUAGE

const canUseStorage = () => {
  if (typeof window === 'undefined') return false
  try {
    return isLocalStorageDefined()
  } catch {
    return false
  }
}

const cacheLanguage = (language: string) => {
  if (!canUseStorage()) return

  try {
    writeStorageItem(LANGUAGE_STORAGE_KEY, resolveLanguage(language))
  } catch (error) {
    console.warn('[i18n] Failed to cache language:', error)
  }
}

export const getCachedLanguage = () => {
  if (!canUseStorage()) return undefined

  try {
    const cached = readStorageItem(LANGUAGE_STORAGE_KEY)
    return cached ? resolveLanguage(cached) : undefined
  } catch (error) {
    console.warn('[i18n] Failed to read cached language:', error)
    return undefined
  }
}

type LocaleModule = {
  default: Record<string, unknown>
}

const STARTUP_LANGUAGE_SECTIONS = [
  'layout',
  'home',
  'shared',
  'settings',
  'profiles',
  'proxies',
  'tests',
  'rules',
  'connections',
  'logs',
] as const

const localeModules = import.meta.glob<LocaleModule>('@/locales/*/*.json')

const localeLoaders = Object.entries(localeModules).reduce<
  Partial<Record<string, Partial<Record<string, () => Promise<LocaleModule>>>>>
>((acc, [path, loader]) => {
  const match = path.match(/[/\\]locales[/\\]([^/\\]+)[/\\]([^/\\]+)\.json$/)
  if (match) {
    const [, language, section] = match
    acc[language] ??= {}
    acc[language][section] = loader
  }
  return acc
}, {})

const loadLanguageSections = async (
  language: string,
  sections: readonly string[],
) => {
  try {
    const entries = await Promise.all(
      sections.map(async (section) => {
        const loader = localeLoaders[language]?.[section]
        if (!loader) {
          throw new Error(
            `Locale loader not found for language "${language}" section "${section}"`,
          )
        }

        const module = await loader()
        return [section, module.default] as const
      }),
    )

    return Object.fromEntries(entries)
  } catch (error) {
    if (language !== FALLBACK_LANGUAGE) {
      console.warn(
        `Failed to load language ${language}, fallback to ${FALLBACK_LANGUAGE}, ${error}`,
      )
      return loadLanguageSections(FALLBACK_LANGUAGE, sections)
    }
    throw error
  }
}

const getLoadedLanguageSections = (language: string) => {
  const bundle: unknown = i18n.getResourceBundle(language, 'translation')
  return bundle && typeof bundle === 'object' ? Object.keys(bundle) : []
}

i18n
  .use(initReactI18next)
  .init({
    resources: {},
    lng: FALLBACK_LANGUAGE,
    fallbackLng: FALLBACK_LANGUAGE,
    interpolation: {
      escapeValue: false,
    },
  })
  .catch(console.error)

const ensureLanguageSections = async (
  sections: string | readonly string[],
  language: string = i18n.language || FALLBACK_LANGUAGE,
) => {
  const targetLanguage = resolveLanguage(language)
  const sectionList = typeof sections === 'string' ? [sections] : sections
  const loadedSections = new Set(getLoadedLanguageSections(targetLanguage))
  const missingSections = sectionList.filter(
    (section) => !loadedSections.has(section),
  )

  if (!missingSections.length) {
    return
  }

  const resources = await loadLanguageSections(targetLanguage, missingSections)
  i18n.addResourceBundle(targetLanguage, 'translation', resources, true, true)
}

export const changeLanguage = async (language: string) => {
  const targetLanguage = resolveLanguage(language)
  const loadedSections = getLoadedLanguageSections(
    i18n.language || FALLBACK_LANGUAGE,
  )

  await ensureLanguageSections(
    [...new Set([...loadedSections, ...STARTUP_LANGUAGE_SECTIONS])],
    targetLanguage,
  )

  await i18n.changeLanguage(targetLanguage)
  cacheLanguage(targetLanguage)
}

export const initializeLanguage = async (
  initialLanguage: string = FALLBACK_LANGUAGE,
) => {
  await changeLanguage(initialLanguage)
}
