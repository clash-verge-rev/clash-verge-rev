import { StorageOutlined } from '@mui/icons-material'
import {
  Box,
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  LinearProgress,
  List,
  Typography,
} from '@mui/material'
import dayjs from 'dayjs'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'

import { ProviderRow } from '@/components/shared/provider-row'
import { TypeBox } from '@/components/shared/provider-type-box'
import { useProviderUpdates } from '@/hooks/use-provider-updates'
import { useProxiesData } from '@/providers/app-data-context'
import parseTraffic from '@/utils/parse-traffic'

const parseExpire = (expire?: number) => {
  if (!expire) return '-'
  return dayjs(expire * 1000).format('YYYY-MM-DD')
}

export const ProviderButton = () => {
  const { t } = useTranslation()
  const [open, setOpen] = useState(false)
  const { proxyView } = useProxiesData()
  const providers = proxyView?.providers ?? []
  const providerUnavailable = proxyView?.providerState === 'unavailable'

  const { updating, updateProvider, updateAllProviders } = useProviderUpdates(
    'proxy',
    () => providers.map(({ name }) => name),
  )

  const handleClose = () => {
    setOpen(false)
  }

  if (providers.length === 0 && !providerUnavailable) return null

  return (
    <>
      <Button
        variant="outlined"
        size="small"
        startIcon={<StorageOutlined />}
        onClick={() => setOpen(true)}
        disabled={providerUnavailable}
        color={providerUnavailable ? 'warning' : 'primary'}
        sx={{
          mr: 1,
          ...(providerUnavailable && {
            '&.Mui-disabled': {
              color: 'warning.main',
              borderColor: 'warning.main',
            },
          }),
        }}
      >
        {t('proxies.page.provider.title')}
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
              {t('proxies.page.provider.title')}
            </Typography>
            <Box>
              <Button
                variant="contained"
                size="small"
                onClick={updateAllProviders}
                aria-label={t('proxies.page.provider.actions.updateAll')}
              >
                {t('proxies.page.provider.actions.updateAll')}
              </Button>
            </Box>
          </Box>
        </DialogTitle>

        <DialogContent>
          <List sx={{ py: 0, minHeight: 250 }}>
            {providers.map((provider) => {
              const key = provider.name
              const updatedAt = provider.updatedAt
                ? dayjs(provider.updatedAt)
                : null
              const isUpdating = updating.has(key)

              const sub = provider.subscriptionInfo
              const hasSubInfo = !!sub
              const upload = sub?.upload || 0
              const download = sub?.download || 0
              const total = sub?.total || 0
              const expire = sub?.expire || 0

              const progress =
                total > 0
                  ? Math.min(
                      Math.round(((download + upload) * 100) / total) + 1,
                      100,
                    )
                  : 0

              return (
                <ProviderRow
                  key={key}
                  name={key}
                  updatedAt={updatedAt?.fromNow() ?? '-'}
                  updatedAtLabel={t('shared.labels.updateAt')}
                  updating={isUpdating}
                  updateLabel={t('proxies.page.provider.actions.update')}
                  onUpdate={() => {
                    void updateProvider(key)
                  }}
                  badges={
                    <>
                      <TypeBox component="span">
                        {provider.proxyRecordIds.length}
                      </TypeBox>
                      <TypeBox component="span">{provider.vehicleType}</TypeBox>
                    </>
                  }
                >
                  <>
                    {hasSubInfo && (
                      <>
                        <Box
                          sx={{
                            mb: 1,
                            display: 'flex',
                            alignItems: 'center',
                            justifyContent: 'space-between',
                          }}
                        >
                          <span title={t('shared.labels.usedTotal')}>
                            {parseTraffic(upload + download)} /{' '}
                            {parseTraffic(total)}
                          </span>
                          <span title={t('shared.labels.expireTime')}>
                            {parseExpire(expire)}
                          </span>
                        </Box>

                        <LinearProgress
                          variant="determinate"
                          value={progress}
                          sx={{
                            height: 6,
                            borderRadius: 3,
                            opacity: total > 0 ? 1 : 0,
                          }}
                        />
                      </>
                    )}
                  </>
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
