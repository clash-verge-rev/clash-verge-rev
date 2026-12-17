import { arrayMove } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  KeyboardSensor,
  PointerSensor,
  type DragEndEvent,
} from '@dnd-kit/react'
import { isSortable, useSortable } from '@dnd-kit/react/sortable'
import {
  ArrowDownward,
  Delete as DeleteIcon,
  DragIndicator,
  Link,
  LinkOff,
  WarningRounded,
} from '@mui/icons-material'
import {
  Alert,
  Autocomplete,
  Box,
  Button,
  Chip,
  IconButton,
  Paper,
  TextField,
  Typography,
  keyframes,
  useTheme,
} from '@mui/material'
import { type Ref, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'

import { TooltipIcon } from '@/components/base'
import type { ChainAction } from '@/services/bindings'
import type { ProxyNodeView } from '@/types/proxy-view'

const chainPointerSensor = PointerSensor.configure({
  activationConstraints: () => undefined,
})

const CHAIN_SENSORS = [chainPointerSensor, KeyboardSensor]

interface ProxyChainProps {
  nodes: string[]
  candidates: Map<string, ProxyNodeView>
  onUpdateChain: (nodes: string[]) => void
  onApply: (action: ChainAction) => void
  pending: boolean
  saved: boolean
  activeNodes?: string[]
  changed: boolean
  unavailable: boolean
  onExitChainMode: () => void
}

interface ProxyChainItemProps {
  name: string
  node?: ProxyNodeView
  index: number
  isFirst: boolean
  isLast: boolean
  options: string[]
  onReplace: (name: string) => void
  onRemove: () => void
}

const arrowFadeIn = keyframes`
  from {
    opacity: 0;
    transform: translateY(4px);
  }
  to {
    opacity: 1;
    transform: translateY(0);
  }
`

interface ChainCardProps extends ProxyChainItemProps {
  isDragging?: boolean
  isDropping?: boolean
  handleRef?: Ref<HTMLElement> | null
}

const ChainCard = ({
  name,
  node,
  options,
  onReplace,
  index,
  isFirst,
  isLast,
  isDragging,
  isDropping,
  handleRef,
  onRemove,
}: ChainCardProps) => {
  const theme = useTheme()
  const { t } = useTranslation()

  const [query, setQuery] = useState<string | null>(null)
  const delay = node?.history.at(-1)?.delay
  const roleLabel = isFirst
    ? t('proxies.page.chain.entryNode')
    : isLast
      ? t('proxies.page.chain.exitNode')
      : undefined

  const roleColor = isFirst
    ? theme.palette.success.main
    : isLast
      ? theme.palette.warning.main
      : undefined

  return (
    <Box
      sx={{
        mb: 0,
        display: 'flex',
        alignItems: 'center',
        p: 1,
        backgroundColor: theme.palette.background.default,
        borderRadius: 1,
        border: roleColor
          ? `1.5px solid ${roleColor}`
          : `1px solid ${theme.palette.divider}`,
        transition: 'box-shadow 0.2s, background-color 0.2s',
        boxShadow: isDropping
          ? `0 0 0 2px ${theme.palette.primary.main}66`
          : undefined,
      }}
    >
      <Box
        ref={handleRef}
        sx={{
          display: 'flex',
          alignItems: 'center',
          mr: 1,
          color: theme.palette.text.secondary,
          cursor: isDragging ? 'grabbing' : 'grab',
        }}
      >
        <DragIndicator />
      </Box>

      {roleLabel ? (
        <Chip
          label={roleLabel}
          size="small"
          sx={{
            mr: 1,
            fontWeight: 700,
            color: '#fff',
            backgroundColor: roleColor,
          }}
        />
      ) : (
        <Chip
          label={`${index + 1}`}
          size="small"
          color="primary"
          sx={{ mr: 1, minWidth: 32 }}
        />
      )}

      <Box sx={{ flex: 1, minWidth: 0, mr: 1 }}>
        <Autocomplete
          size="small"
          disableClearable
          value={name}
          inputValue={query ?? name}
          onInputChange={(_, value, reason) =>
            setQuery(reason === 'input' ? value : null)
          }
          onClose={() => setQuery(null)}
          options={options}
          onChange={(_, value) => onReplace(value)}
          sx={{ '& input': { fontSize: 14, fontWeight: 500 } }}
          renderInput={(params) => (
            <TextField
              {...params}
              variant="standard"
              error={!node}
              title={name}
            />
          )}
        />

        {node && (
          <Typography variant="caption" color="text.secondary">
            {node.type}
          </Typography>
        )}
      </Box>

      {delay !== undefined && (
        <Chip
          label={delay > 0 ? `${delay}ms` : t('shared.labels.timeout')}
          size="small"
          color={
            delay > 0 && delay < 200
              ? 'success'
              : delay > 0 && delay < 800
                ? 'warning'
                : 'error'
          }
          sx={{ mr: 1, fontSize: '0.7rem', minWidth: 50 }}
        />
      )}

      <IconButton
        size="small"
        onClick={onRemove}
        aria-label={t('shared.actions.delete')}
        sx={{
          color: theme.palette.error.main,
          '&:hover': {
            backgroundColor: theme.palette.error.light + '20',
          },
        }}
      >
        <DeleteIcon fontSize="small" />
      </IconButton>
    </Box>
  )
}

const SortableProxyChainItem = (props: ProxyChainItemProps) => {
  const { name, index, isLast } = props
  const theme = useTheme()
  const [element, setElement] = useState<Element | null>(null)
  const handleRef = useRef<HTMLElement | null>(null)
  const { isDragging, isDropping } = useSortable({
    id: name,
    index,
    element,
    handle: handleRef,
  })

  return (
    <Box
      ref={setElement}
      sx={{
        width: '100%',
        '&[data-dnd-dragging]': {
          height: 'auto',
          boxShadow: 'none !important',
          '.proxy-chain-arrow': {
            display: 'none',
          },
        },
        '& .proxy-chain-arrow': {
          animation: `${arrowFadeIn} 0.25s ease`,
        },
      }}
    >
      <ChainCard
        {...props}
        isDragging={isDragging}
        isDropping={isDropping}
        handleRef={handleRef}
      />
      {!isLast && (
        <Box
          className="proxy-chain-arrow"
          sx={{
            display: 'flex',
            justifyContent: 'center',
            py: 0.25,
          }}
        >
          <ArrowDownward
            sx={{
              fontSize: 20,
              color: theme.palette.primary.main,
              opacity: 0.7,
            }}
          />
        </Box>
      )}
    </Box>
  )
}

export const ProxyChain = ({
  nodes,
  candidates,
  onUpdateChain,
  onApply,
  pending,
  activeNodes,
  changed,
  saved,
  unavailable,
  onExitChainMode,
}: ProxyChainProps) => {
  const theme = useTheme()
  const { t } = useTranslation()
  const connected = !!activeNodes
  const chainWarning = t('proxies.page.chain.warning')
  const replacements = Array.from(candidates.keys()).filter(
    (name) => !nodes.includes(name),
  )
  const handleDragEnd = ({ operation, canceled }: DragEndEvent) => {
    const { source, target } = operation
    if (canceled || !target || !isSortable(source)) return
    const { index, initialIndex } = source.sortable
    if (index !== initialIndex)
      onUpdateChain(arrayMove(nodes, initialIndex, index))
  }
  const replace = (index: number, name: string) => {
    if (nodes[index] === name) return
    const next = nodes.map((item, i) => (i === index ? name : item))
    if (connected && !changed && next.every((node) => candidates.has(node))) {
      onApply({ connect: next })
    } else {
      onUpdateChain(next)
    }
  }

  return (
    <Paper
      elevation={1}
      sx={{
        height: '100%',
        p: 2,
        display: 'flex',
        flexDirection: 'column',
      }}
    >
      <Box
        sx={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          mb: 2,
        }}
      >
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75 }}>
          <Typography variant="h6">{t('proxies.page.chain.header')}</Typography>
          <TooltipIcon
            title={chainWarning}
            icon={WarningRounded}
            color="warning"
            sx={{ p: 0.25 }}
          />
        </Box>
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 1 }}>
          {(saved || nodes.length > 0) && (
            <IconButton
              size="small"
              disabled={pending}
              onClick={() => onApply('delete')}
              sx={{
                color: theme.palette.error.main,
                '&:hover': {
                  backgroundColor: theme.palette.error.light + '20',
                },
              }}
              title={t('proxies.page.actions.clearChainConfig')}
            >
              <DeleteIcon fontSize="small" />
            </IconButton>
          )}
          {connected && changed && (
            <Button
              size="small"
              disabled={pending || nodes.length < 2 || unavailable}
              onClick={() => onApply({ connect: nodes })}
            >
              {t('shared.actions.save')}
            </Button>
          )}
          <Button
            size="small"
            variant="contained"
            startIcon={connected ? <LinkOff /> : <Link />}
            onClick={() =>
              onApply(connected ? 'disconnect' : { connect: nodes })
            }
            disabled={
              pending || (!connected && (nodes.length < 2 || unavailable))
            }
            color={connected ? 'error' : 'success'}
            sx={{
              minWidth: 90,
            }}
            title={
              !connected && nodes.length < 2
                ? t('proxies.page.chain.minimumNodes')
                : undefined
            }
          >
            {pending
              ? t('proxies.page.actions.connecting')
              : connected
                ? t('proxies.page.actions.disconnect')
                : t('proxies.page.actions.connect')}
          </Button>
        </Box>
      </Box>

      {connected && changed && (
        <Typography
          variant="body2"
          noWrap
          title={activeNodes.join(' → ')}
          sx={{ mb: 1 }}
        >
          {t('shared.statuses.enabled')} · {activeNodes.join(' → ')}
        </Typography>
      )}
      <Alert
        severity={
          unavailable ? 'error' : nodes.length === 1 ? 'warning' : 'info'
        }
        sx={{ mb: 2 }}
      >
        {unavailable
          ? t('proxies.page.chain.unavailable')
          : nodes.length === 1
            ? t('proxies.page.chain.minimumNodesHint')
            : t('proxies.page.chain.instruction')}
      </Alert>

      <Box inert={pending} sx={{ flex: 1, overflow: 'auto' }}>
        {nodes.length === 0 ? (
          <Box
            sx={{
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'center',
              justifyContent: 'center',
              gap: 2,
              height: '100%',
              color: theme.palette.text.secondary,
            }}
          >
            <Typography>{t('proxies.page.chain.empty')}</Typography>
            <Button size="small" variant="outlined" onClick={onExitChainMode}>
              {t('shared.actions.close')}
            </Button>
          </Box>
        ) : (
          <DragDropProvider sensors={CHAIN_SENSORS} onDragEnd={handleDragEnd}>
            <Box sx={{ borderRadius: 1, minHeight: 60, p: 1 }}>
              {nodes.map((name, index) => (
                <SortableProxyChainItem
                  key={name}
                  name={name}
                  node={candidates.get(name)}
                  index={index}
                  isFirst={index === 0}
                  isLast={index === nodes.length - 1 && nodes.length > 1}
                  options={[name, ...replacements]}
                  onReplace={(value) => replace(index, value)}
                  onRemove={() =>
                    onUpdateChain(nodes.filter((item) => item !== name))
                  }
                />
              ))}
            </Box>
          </DragDropProvider>
        )}
      </Box>
    </Paper>
  )
}
