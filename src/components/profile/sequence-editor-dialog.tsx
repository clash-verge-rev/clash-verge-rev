import {
  Box,
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import type { ReactNode } from 'react'
import { useTranslation } from 'react-i18next'

import { MonacoEditor } from '@/components/base'
import { saveProfileFile } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'
import { useThemeMode } from '@/services/states'
import { MONACO_FONT_FAMILY } from '@/utils/font-family'

import type { useSequenceDraft } from './use-sequence-draft'

interface Props<T> {
  title: string
  property: string
  draft: ReturnType<typeof useSequenceDraft<T>>
  parsing?: boolean
  onClose: () => void
  onSave?: (prev?: string, curr?: string) => void
  children: () => ReactNode
}

export function SequenceEditorDialog<T>({
  title,
  property,
  draft,
  parsing = false,
  onClose,
  onSave,
  children,
}: Props<T>) {
  const { t } = useTranslation()
  const themeMode = useThemeMode()
  const { ready, visualization } = draft
  const disabled = !ready || parsing

  const handleSave = useLockFn(async () => {
    try {
      const nextData = draft.getDraftText()
      const result = await mutate(() => saveProfileFile(property, nextData), {
        id: `save-profile-file:${property}`,
        errorNotice: false,
      })
      if (result.ok && result.value === true) {
        showNotice.success('shared.feedback.notifications.saved')
        onSave?.(draft.prevData, nextData)
      }
      onClose()
    } catch (err) {
      showNotice.error(err)
    }
  })

  return (
    <Dialog
      open
      onClose={onClose}
      maxWidth="xl"
      fullWidth
      disableEnforceFocus={!visualization}
    >
      <DialogTitle>
        <Box sx={{ display: 'flex', justifyContent: 'space-between' }}>
          {title}
          <Box>
            <Button
              variant="contained"
              size="small"
              disabled={disabled}
              onClick={draft.handleVisualizationToggle}
            >
              {visualization
                ? t('shared.editorModes.advanced')
                : t('shared.editorModes.visualization')}
            </Button>
          </Box>
        </Box>
      </DialogTitle>

      <DialogContent
        sx={{ display: 'flex', width: 'auto', height: 'calc(100vh - 185px)' }}
      >
        {!ready ? null : visualization ? (
          children()
        ) : (
          <MonacoEditor
            height="100%"
            language="yaml"
            value={draft.currData}
            theme={themeMode === 'light' ? 'light' : 'vs-dark'}
            options={{
              tabSize: 2,
              minimap: {
                enabled: document.documentElement.clientWidth >= 1500,
              },
              mouseWheelZoom: true,
              quickSuggestions: {
                strings: true,
                comments: true,
                other: true,
              },
              padding: {
                top: 33,
              },
              fontFamily: MONACO_FONT_FAMILY,
              fontLigatures: false,
              smoothScrolling: true,
            }}
            onChange={(value) => draft.setCurrData(value ?? '')}
          />
        )}
      </DialogContent>

      <DialogActions>
        <Button onClick={onClose} variant="outlined">
          {t('shared.actions.cancel')}
        </Button>
        <Button disabled={disabled} onClick={handleSave} variant="contained">
          {t('shared.actions.save')}
        </Button>
      </DialogActions>
    </Dialog>
  )
}
