import {
  DeleteOutlineRounded,
  ExpandMoreRounded,
  LanOutlined,
  LanRounded,
} from '@mui/icons-material'
import {
  Badge,
  Box,
  Button,
  ButtonGroup,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  IconButton,
  ListItemButton,
  ListItemText,
  Popover,
  Typography,
} from '@mui/material'
import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'

import { BaseDialog } from '@/components/base'
import { removeStorageItem } from '@/hooks/use-local-storage'
import { useProxiesData } from '@/providers/app-data-context'
import type { ChainAction } from '@/services/bindings'
import { setProxyChain } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { chainDraftKey, isChainActive } from '@/types/proxy-view'

interface Props {
  profile?: IProfileItem
  editing: boolean
  onToggle: (enabled: boolean) => void
  onOpenGroup: (group: string) => void
}

export function ProxyChainButton({
  profile,
  editing,
  onToggle,
  onOpenGroup,
}: Props) {
  const { t } = useTranslation()
  const { proxyView } = useProxiesData()
  const [confirmOpen, setConfirmOpen] = useState(false)
  const [anchor, setAnchor] = useState<HTMLElement | null>(null)
  const [pending, setPending] = useState(false)
  const [toClear, setToClear] = useState<string[]>([])
  const chains = profile?.proxy_chains
  const entries = useMemo(() => {
    if (!chains || !proxyView) return []
    const groups = new Map(proxyView.groups.map((group) => [group.name, group]))
    if (proxyView.global) groups.set(proxyView.global.name, proxyView.global)
    return Object.entries(chains).map(([name, chain]) => {
      const group = groups.get(name)
      return {
        name,
        nodes: chain.nodes,
        active: isChainActive(group, chain),
        editable: group?.type === 'Selector' || group?.type === 'URLTest',
      }
    })
  }, [chains, proxyView])
  const enabled = entries.filter((entry) => entry.active)
  const saved = entries.filter((entry) => !entry.active)

  const apply = (groups: string[], action: ChainAction) => {
    const uid = profile?.uid
    if (!uid || pending) return
    setPending(true)
    void mutate(() => setProxyChain(uid, groups, action), {
      id:
        groups.length === 1
          ? `select-proxy-node:${groups[0]}`
          : `proxy-chains:${uid}`,
      onFulfilled: (deleted) => {
        if (action === 'delete' || action === 'clearUnused') {
          for (const name of deleted) {
            removeStorageItem(chainDraftKey(uid, name, chains?.[name]))
          }
          if (deleted.length === entries.length) setAnchor(null)
        }
      },
    })
      .catch(() => {})
      .finally(() => setPending(false))
  }
  const disconnectAll = () =>
    apply(
      enabled.map(({ name }) => name),
      'disconnect',
    )

  const overview = t('proxies.page.chain.overview')
  const clearUnused = t('proxies.page.chain.clearUnused')

  const section = (label: string, list: typeof entries) =>
    list.length > 0 && (
      <Box sx={{ pb: 1 }}>
        <Typography
          variant="body2"
          sx={{
            px: 2,
            color: list[0].active ? 'primary.main' : 'text.secondary',
          }}
        >
          {label} ({list.length})
        </Typography>
        {list.map(({ name, nodes, editable, active }) => {
          const path = nodes.join(' → ')
          return (
            <Box
              key={name}
              sx={{ display: 'flex', alignItems: 'center', pr: 1 }}
            >
              <ListItemButton
                dense
                disabled={!editable || pending}
                onClick={() => {
                  setAnchor(null)
                  onOpenGroup(name)
                }}
              >
                <ListItemText
                  primary={name}
                  secondary={path}
                  slotProps={{
                    primary: { noWrap: true, title: name },
                    secondary: { noWrap: true, title: path },
                  }}
                />
              </ListItemButton>
              <Button
                size="small"
                disabled={pending || !editable}
                onClick={() =>
                  apply([name], active ? 'disconnect' : { connect: nodes })
                }
              >
                {active
                  ? t('proxies.page.actions.disconnect')
                  : t('proxies.page.actions.connect')}
              </Button>
              <IconButton
                size="small"
                title={t('shared.actions.delete')}
                disabled={pending}
                onClick={() => apply([name], 'delete')}
              >
                <DeleteOutlineRounded fontSize="small" />
              </IconButton>
            </Box>
          )
        })}
      </Box>
    )

  return (
    <>
      <Badge
        badgeContent={enabled.length}
        max={entries.length}
        color="primary"
        sx={{ ml: 1 }}
      >
        <ButtonGroup size="small" variant={editing ? 'contained' : 'outlined'}>
          <Button
            onClick={() => {
              if (editing || enabled.length > 0) onToggle(!editing)
              else setConfirmOpen(true)
            }}
            startIcon={editing ? <LanRounded /> : <LanOutlined />}
          >
            {t('proxies.page.actions.toggleChain')}
          </Button>
          {entries.length > 0 && (
            <Button
              aria-label={overview}
              title={overview}
              aria-expanded={!!anchor}
              onClick={(event) => setAnchor(event.currentTarget)}
              sx={{ px: 0.5 }}
            >
              <ExpandMoreRounded fontSize="small" />
            </Button>
          )}
        </ButtonGroup>
      </Badge>

      <Dialog
        open={confirmOpen}
        onClose={() => setConfirmOpen(false)}
        maxWidth="xs"
        fullWidth
      >
        <DialogTitle>{t('proxies.page.actions.toggleChain')}</DialogTitle>
        <DialogContent>
          <Typography variant="body2">
            {t('proxies.page.chain.warning')}
          </Typography>
        </DialogContent>
        <DialogActions>
          <Button variant="contained" onClick={() => setConfirmOpen(false)}>
            {t('proxies.page.chain.keepDisabled')}
          </Button>
          <Button
            variant="outlined"
            onClick={() => {
              setConfirmOpen(false)
              onToggle(true)
            }}
          >
            {t('proxies.page.chain.confirmEnable')}
          </Button>
        </DialogActions>
      </Dialog>

      {anchor && (
        <Popover
          open
          anchorEl={anchor}
          onClose={() => setAnchor(null)}
          anchorOrigin={{ vertical: 'bottom', horizontal: 'right' }}
          transformOrigin={{ vertical: 'top', horizontal: 'right' }}
          slotProps={{
            paper: {
              sx: {
                mt: 1,
                display: 'flex',
                flexDirection: 'column',
                width: 400,
                maxHeight: '65vh',
              },
            },
          }}
        >
          <Typography
            variant="subtitle1"
            sx={{ px: 2, py: 1, fontWeight: 600 }}
          >
            {overview}
          </Typography>
          <Box sx={{ overflowY: 'auto' }}>
            {section(t('shared.statuses.enabled'), enabled)}
            {section(t('proxies.page.chain.saved'), saved)}
          </Box>
          <Box
            sx={{
              display: 'flex',
              justifyContent: 'flex-end',
              gap: 1,
              p: 1,
              borderTop: 1,
              borderColor: 'divider',
            }}
          >
            {enabled.length > 0 && (
              <Button size="small" disabled={pending} onClick={disconnectAll}>
                {t('proxies.page.chain.disconnectAll')}
              </Button>
            )}
            {saved.length > 0 && (
              <Button
                size="small"
                disabled={pending}
                onClick={() => setToClear(saved.map(({ name }) => name))}
              >
                {clearUnused}
              </Button>
            )}
          </Box>
        </Popover>
      )}
      {toClear.length > 0 && (
        <BaseDialog
          open
          title={clearUnused}
          okBtn={t('shared.actions.delete')}
          cancelBtn={t('shared.actions.cancel')}
          onCancel={() => setToClear([])}
          onClose={() => setToClear([])}
          onOk={() => {
            apply(toClear, 'clearUnused')
            setToClear([])
          }}
        >
          {t('proxies.page.chain.confirmClear', { count: toClear.length })}
        </BaseDialog>
      )}
    </>
  )
}
