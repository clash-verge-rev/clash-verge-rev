import { useCallback } from 'react'
import { useTranslation } from 'react-i18next'

import { changeLanguage, resolveSupportedLanguage } from '@/services/i18n'

export const useI18n = () => {
  const { i18n } = useTranslation()

  const switchLanguage = useCallback(
    async (language: string) => {
      const targetLanguage = resolveSupportedLanguage(language)

      if (!targetLanguage) {
        console.warn(`Unsupported language: ${language}`)
        return
      }

      if (i18n.language === targetLanguage) {
        return
      }

      try {
        await changeLanguage(targetLanguage)
      } catch (error) {
        console.error('Failed to change language:', error)
      }
    },
    [i18n.language],
  )

  return { switchLanguage }
}
