import { Alert, Stack, TextField } from '@mui/material'
import { useLockFn } from 'ahooks'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'

import { BaseDialog } from '@/components/base'
import { useLocalStorage } from '@/hooks/use-local-storage'
import { createGithubBackup, importGithubBackup } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { errorDetail } from '@/services/notice-service'

interface Props {
  mode: 'upload' | 'import'
  onClose: () => void
  onImport: () => void
}

export function BackupGithubDialog({ mode, onClose, onImport }: Props) {
  const { t } = useTranslation()
  const [saved, save] = useLocalStorage('github-backup-destination', {
    repository: '',
    branch: '',
    folder: '',
  })
  const [repository, setRepository] = useState(saved.repository)
  const [branch, setBranch] = useState(saved.branch)
  const [folder, setFolder] = useState(saved.folder)
  const [token, setToken] = useState('')
  const [passphrase, setPassphrase] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const upload = mode === 'upload'
  const action = upload
    ? t('settings.modals.backup.actions.backup')
    : t('settings.modals.backup.actions.importBackup')

  const submit = useLockFn(async () => {
    if (upload && passphrase !== confirmation) {
      setError(t('settings.modals.backup.github.mismatch'))
      return
    }
    setError('')
    setBusy(true)
    const destination = {
      repository: repository.trim(),
      branch: branch.trim(),
      folder: folder.trim(),
    }
    const operation = upload ? createGithubBackup : importGithubBackup
    try {
      await mutate(() => operation({ ...destination, token, passphrase }), {
        id: 'github-backup',
        errorNotice: false,
        successNotice: upload
          ? 'settings.modals.backup.messages.backupCreated'
          : 'settings.modals.backup.messages.localBackupImported',
      })
      save(destination)
      onClose()
      if (!upload) onImport()
    } catch (cause) {
      setError(errorDetail(cause))
    } finally {
      setBusy(false)
    }
  })

  return (
    <BaseDialog
      open
      title={`GitHub · ${action}`}
      contentSx={{ width: { xs: 360, sm: 520 } }}
      okBtn={action}
      cancelBtn={t('shared.actions.cancel')}
      loading={busy}
      disableCancel={busy}
      onClose={busy ? undefined : onClose}
      onCancel={onClose}
      onOk={submit}
    >
      <Stack spacing={2} sx={{ pt: 1 }}>
        <TextField
          size="small"
          required
          disabled={busy}
          label={t('settings.modals.backup.github.repository')}
          placeholder="owner/repo"
          value={repository}
          onChange={(event) => setRepository(event.target.value)}
        />
        <Stack direction={{ xs: 'column', sm: 'row' }} spacing={2}>
          <TextField
            size="small"
            fullWidth
            disabled={busy}
            label={t('settings.modals.backup.github.branch')}
            value={branch}
            onChange={(event) => setBranch(event.target.value)}
          />
          <TextField
            size="small"
            fullWidth
            disabled={busy}
            label={t('settings.modals.backup.github.folder')}
            value={folder}
            onChange={(event) => setFolder(event.target.value)}
          />
        </Stack>
        <TextField
          size="small"
          required
          disabled={busy}
          label={t('settings.modals.backup.github.token')}
          helperText={t('settings.modals.backup.github.permissions')}
          type="password"
          autoComplete="off"
          value={token}
          onChange={(event) => setToken(event.target.value)}
        />
        <TextField
          size="small"
          required
          disabled={busy}
          label={t('settings.modals.backup.github.passphrase')}
          helperText={t('settings.modals.backup.github.secrets')}
          type="password"
          autoComplete="new-password"
          value={passphrase}
          onChange={(event) => setPassphrase(event.target.value)}
        />
        {upload && (
          <TextField
            size="small"
            required
            disabled={busy}
            label={t('settings.modals.backup.github.confirm')}
            type="password"
            autoComplete="new-password"
            value={confirmation}
            onChange={(event) => setConfirmation(event.target.value)}
          />
        )}
        {error && <Alert severity="error">{error}</Alert>}
      </Stack>
    </BaseDialog>
  )
}
