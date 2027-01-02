import {
  VerticalAlignBottomRounded,
  VerticalAlignTopRounded,
} from '@mui/icons-material'
import { Box, Button, List, TextField } from '@mui/material'
import { useCallback, useEffect, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'

import { ProxyItem } from '@/components/profile/proxy-item'
import { readProfileFile } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import parseUri from '@/utils/uri-parser'
import {
  parseYamlSafe,
  isProxyRow,
  type ProxyRow,
  rowSequences,
  yamlList,
} from '@/utils/yaml'

import { type GroupedVirtualItem, useGroupedItems } from './grouped-items'
import { GroupedVirtualList } from './grouped-virtual-list'
import { SequenceEditorDialog } from './sequence-editor-dialog'
import { SequenceField as Item } from './sequence-field'
import { useSequenceDraft } from './use-sequence-draft'

interface Props {
  profileUid: string
  property: string
  open: boolean
  onClose: () => void
  onSave?: (prev?: string, curr?: string) => void
}

const hasName = (
  row: ProxyRow | string | null,
): row is ProxyRow & { name: string } =>
  row !== null &&
  typeof row !== 'string' &&
  typeof row.name === 'string' &&
  row.name.length > 0

const isProxyEntry = (value: unknown): value is ProxyRow | string =>
  typeof value === 'string' || isProxyRow(value)

const normalizeProxies = (config: Record<string, unknown> | null) => {
  const rows = rowSequences(config, isProxyEntry)
  const removed = yamlList(config?.delete)
  return rows &&
    removed.every((item) => item === null || typeof item === 'string')
    ? { ...rows, delete: removed }
    : undefined
}

export const ProxiesEditorViewer = ({ open, ...props }: Props) =>
  open ? <ProxiesEditor key={props.property} {...props} /> : null

const ProxiesEditor = (props: Omit<Props, 'open'>) => {
  const { profileUid, property, onClose, onSave } = props
  const { t } = useTranslation()
  const [match, setMatch] = useState(() => (_: string) => true)
  const [proxyUri, setProxyUri] = useState<string>('')
  const parseTimerRef = useRef<number | undefined>(undefined)
  const [parsing, setParsing] = useState(false)

  const [proxyList, setProxyList] = useState<ProxyRow[]>([])
  const draft = useSequenceDraft<ProxyRow | string | null>(
    property,
    normalizeProxies,
  )
  const {
    prependSeq,
    appendSeq,
    deleteSeq,
    setPrependSeq,
    setAppendSeq,
    setDeleteSeq,
  } = draft

  const items = useGroupedItems(
    prependSeq,
    proxyList,
    appendSeq,
    useCallback(
      (proxy: ProxyRow | string | null) => hasName(proxy) && match(proxy.name),
      [match],
    ),
  )

  const renderItem = (entry: GroupedVirtualItem<ProxyRow | string | null>) => {
    const { category, item } = entry
    if (!hasName(item)) return null

    if (category === 'original') {
      const isDeleted = deleteSeq.includes(item.name)
      return (
        <ProxyItem
          type={isDeleted ? 'delete' : 'original'}
          proxy={item}
          onDelete={() => {
            if (isDeleted) {
              setDeleteSeq((prev) => prev.filter((v) => v !== item.name))
            } else {
              setDeleteSeq((prev) => [...prev, item.name])
            }
          }}
        />
      )
    }

    if (category === 'prepend') {
      return (
        <ProxyItem
          type="prepend"
          proxy={item}
          onDelete={() => {
            setPrependSeq((prev) =>
              prev.filter((v) => !hasName(v) || v.name !== item.name),
            )
          }}
        />
      )
    }

    return (
      <ProxyItem
        type="append"
        proxy={item}
        onDelete={() => {
          setAppendSeq((prev) =>
            prev.filter((v) => !hasName(v) || v.name !== item.name),
          )
        }}
      />
    )
  }

  const handleParseAsync = (cb: (proxies: IProxyConfig[]) => void) => {
    const proxies: IProxyConfig[] = []
    const names = new Set<ProxyRow['name']>()
    let uris: string
    try {
      uris = atob(proxyUri)
    } catch {
      uris = proxyUri
    }
    const lines = uris.trim().split('\n')
    let idx = 0
    const batchSize = 50
    if (lines.length > batchSize) setParsing(true)

    const parseBatch = () => {
      const end = Math.min(idx + batchSize, lines.length)
      for (; idx < end; idx++) {
        const uri = lines[idx]
        try {
          const proxy = parseUri(uri.trim())
          if (!names.has(proxy.name)) {
            proxies.push(proxy)
            names.add(proxy.name)
          }
        } catch (err) {
          console.warn(
            '[ProxiesEditorViewer] parseUri failed for line:',
            uri,
            err,
          )
        }
      }
      if (idx < lines.length) {
        parseTimerRef.current = window.setTimeout(parseBatch, 0)
      } else {
        if (proxies.length) cb(proxies)
        parseTimerRef.current = undefined
        setParsing(false)
      }
    }
    parseBatch()
  }
  useEffect(() => {
    const loadProfile = async () => {
      const data = await readProfileFile(profileUid)
      const profile = parseYamlSafe(data)
      setProxyList(yamlList(profile?.proxies).filter(isProxyRow))
    }
    void loadProfile().catch(showNotice.error)
  }, [profileUid])

  useEffect(() => {
    return () => {
      window.clearTimeout(parseTimerRef.current)
    }
  }, [])

  return (
    <SequenceEditorDialog
      title={t('profiles.modals.proxiesEditor.title')}
      property={property}
      draft={draft}
      parsing={parsing}
      onClose={onClose}
      onSave={onSave}
    >
      {() => (
        <>
          <List
            sx={{
              width: '50%',
              padding: '0 10px',
            }}
          >
            <Box
              sx={{
                height: 'calc(100% - 80px)',
                overflowY: 'auto',
              }}
            >
              <Item>
                <TextField
                  autoComplete="new-password"
                  placeholder={t(
                    'profiles.modals.proxiesEditor.placeholders.multiUri',
                  )}
                  fullWidth
                  rows={9}
                  multiline
                  size="small"
                  onChange={(e) => setProxyUri(e.target.value)}
                />
              </Item>
            </Box>
            <Item>
              <Button
                fullWidth
                variant="contained"
                disabled={parsing}
                startIcon={<VerticalAlignTopRounded />}
                onClick={() => {
                  handleParseAsync((proxies) => {
                    setPrependSeq((prev) => [...proxies, ...prev])
                  })
                }}
              >
                {t('profiles.modals.proxiesEditor.actions.prepend')}
              </Button>
            </Item>
            <Item>
              <Button
                fullWidth
                variant="contained"
                disabled={parsing}
                startIcon={<VerticalAlignBottomRounded />}
                onClick={() => {
                  handleParseAsync((proxies) => {
                    setAppendSeq((prev) => [...prev, ...proxies])
                  })
                }}
              >
                {t('profiles.modals.proxiesEditor.actions.append')}
              </Button>
            </Item>
          </List>

          <GroupedVirtualList
            onSearch={(match) => setMatch(() => match)}
            items={items}
            renderItem={renderItem}
            onReorder={{ prepend: setPrependSeq, append: setAppendSeq }}
          />
        </>
      )}
    </SequenceEditorDialog>
  )
}
