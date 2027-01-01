import { StorageOutlined } from '@mui/icons-material'
import {
  Box,
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  List,
  Typography,
  alpha,
} from '@mui/material'
import dayjs from 'dayjs'
import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'

import { ProviderRow } from '@/components/shared/provider-row'
import { TypeBox } from '@/components/shared/provider-type-box'
import { useProviderUpdates } from '@/hooks/use-provider-updates'
import { useRulesData } from '@/providers/app-data-context'

export const ProviderButton = () => {
  const { t } = useTranslation()
  const [open, setOpen] = useState(false)
  const { ruleProviders } = useRulesData()

  const sortedProviderEntries = useMemo(
    () =>
      Object.entries(ruleProviders)
        .filter(
          (entry): entry is [string, NonNullable<(typeof entry)[1]>] =>
            entry[1] !== undefined,
        )
        .sort(),
    [ruleProviders],
  )

  const hasProviders = Object.keys(ruleProviders).length > 0

  const { updating, updateProvider, updateAllProviders } = useProviderUpdates(
    'rule',
    () => Object.keys(ruleProviders),
  )

  const handleClose = () => {
    setOpen(false)
  }

  if (!hasProviders) return null

  return (
    <>
      <Button
        variant="outlined"
        size="small"
        startIcon={<StorageOutlined />}
        onClick={() => setOpen(true)}
      >
        {t('rules.page.provider.trigger')}
      </Button>

      <Dialog open={open} onClose={handleClose} maxWidth="sm" fullWidth>
        <DialogTitle>
          <Box
            sx={{
              display: 'flex',
              justifyContent: 'space-between',
              alignItems: 'center',
            }}
          >
            <Typography variant="h6">
              {t('rules.page.provider.dialogTitle')}
            </Typography>
            <Button
              variant="contained"
              size="small"
              onClick={updateAllProviders}
            >
              {t('rules.page.provider.actions.updateAll')}
            </Button>
          </Box>
        </DialogTitle>

        <DialogContent>
          <List sx={{ py: 0, minHeight: 250 }}>
            {sortedProviderEntries.map(([key, provider]) => {
              const time = dayjs(provider.updatedAt)
              const isUpdating = updating.has(key)

              return (
                <ProviderRow
                  key={key}
                  name={key}
                  updatedAt={time.fromNow()}
                  updatedAtLabel={t('shared.labels.updateAt')}
                  updating={isUpdating}
                  updateLabel={t('rules.page.provider.actions.update')}
                  onUpdate={() => updateProvider(key)}
                  hoverBorder={({ palette }) =>
                    alpha(palette.primary.main, 0.3)
                  }
                  badges={
                    <TypeBox component="span">{provider.ruleCount}</TypeBox>
                  }
                >
                  <Box sx={{ display: 'flex' }}>
                    <TypeBox component="span">
                      {typeof provider.vehicleType === 'string'
                        ? provider.vehicleType
                        : provider.vehicleType.Unknown}
                    </TypeBox>
                    <TypeBox component="span">
                      {typeof provider.behavior === 'string'
                        ? provider.behavior
                        : provider.behavior.Unknown}
                    </TypeBox>
                  </Box>
                </ProviderRow>
              )
            })}
          </List>
        </DialogContent>

        <DialogActions>
          <Button onClick={handleClose} variant="outlined">
            {t('shared.actions.close')}
          </Button>
        </DialogActions>
      </Dialog>
    </>
  )
}
