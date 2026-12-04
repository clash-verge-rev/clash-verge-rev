// ZJ 定制：把被 REJECT 的请求补进 ZJ连接页的「已关闭」列表。
//
// 为什么连接列表里看不到 REJECT：mihomo 匹配到 REJECT 后，拒绝适配器返回一个立刻读到 EOF 的空连接，
// 连接在微秒级就结束了；而连接列表是 /connections 每秒一次的快照，「已关闭」是比较前后两次快照算出来的，
// 两次快照之间出生又结束的连接根本不会出现。（REJECT-DROP 会挂住一段时间，所以有时能看到。）
// 但 mihomo 每条连接匹配规则后都会发一条 info 日志：
//   [TCP] 192.168.1.2:52345(Safari) --> ads.example.com:443 match DomainSuffix(example.com) using REJECT
// 这里只为 ZJ连接页单独订阅日志流（不影响官方日志页），把最终节点是 REJECT* 的条目转成一条“已关闭连接”。
//
// 出错的连接同理：拨号失败（代理连不上、DNS 解析失败等）时 mihomo 根本不会建立连接记录，只发一条 warning 日志：
//   [TCP] dial Proxy (match DomainSuffix/x.com) 1.2.3.4:5678(Safari) --> x.com:443 error: connect failed
// 这些也转成“出错”条目（mihomo 会重试，同一个请求的多次失败合并成一条，提示里显示最后一次的错误）。
import { useSyncExternalStore } from 'react'
import { MihomoWebSocket } from 'tauri-plugin-mihomo-api'

const MAX_ITEMS = 500
const RECONNECT_DELAY_MS = 2_000
export const ZJ_REJECT_ID_PREFIX = 'zjlog-reject-'
export const ZJ_ERROR_ID_PREFIX = 'zjlog-error-'
/** 同一个请求重试失败的日志，这段时间内合并成一条 */
const ERROR_MERGE_MS = 60_000

const LINE_RE =
  /^\[(TCP|UDP)\] (.+?) --> (\S+) (?:match (.+?) using (.+)|doesn't match any rule using (.+)|using (.+))$/

/** "Group[REJECT]" → ['REJECT', 'Group']（和连接里的 chains 一样：最终节点在前） */
const parseChain = (text: string) => {
  const m = /^(.*)\[(.*)\]$/.exec(text.trim())
  return m ? [m[2], m[1]] : [text.trim()]
}

const splitHostPort = (address: string) => {
  const index = address.lastIndexOf(':')
  if (index < 0) return { host: address, port: '' }
  return {
    host: address.slice(0, index).replace(/^\[(.*)\]$/, '$1'),
    port: address.slice(index + 1),
  }
}

let seq = 0

const isIPLike = (host: string) => /^[\d.]+$/.test(host) || host.includes(':')

const ERROR_RE =
  /^\[(TCP|UDP)\] dial (.+?) (?:\(match ([^/]*)\/(.*?)\) )?((?:\[[0-9a-fA-F:.]+\]|[\d.]+):\d+)(?:\(([^)]*)\))? --> (\S+) error: (.*)$/

const processOf = (detail: string | undefined) =>
  (detail ?? '')
    .split(',')
    .map((part) => part.trim())
    .find((part) => part && !part.startsWith('uid=')) ?? ''

const logItem = (
  idPrefix: string,
  now: Date,
  network: string,
  sourceAddress: string,
  process: string,
  remote: string,
  chains: string[],
  rule: string,
  rulePayload: string,
): IConnectionsItem => {
  const source = splitHostPort(sourceAddress)
  const dest = splitHostPort(remote)
  const ip = isIPLike(dest.host)
  seq += 1
  return {
    id: `${idPrefix}${now.getTime().toString(36)}-${seq}`,
    metadata: {
      network: network.toLowerCase(),
      type: '',
      host: ip ? '' : dest.host,
      sourceIP: source.host,
      sourcePort: source.port,
      destinationPort: dest.port,
      destinationIP: ip ? dest.host : '',
      remoteDestination: '',
      process,
      processPath: '',
    },
    upload: 0,
    download: 0,
    start: now.toISOString(),
    chains,
    rule,
    rulePayload,
    curUpload: 0,
    curDownload: 0,
  }
}

/** 解析一条拨号失败日志；不是的返回 null。message 是 error: 后面的错误说明 */
export const parseErrorLog = (
  payload: string,
  now = new Date(),
): { item: IConnectionsItem; message: string } | null => {
  const m = ERROR_RE.exec(payload.trim())
  if (!m) return null
  const [, network, proxy, ruleType, rulePayload, source, detail, remote, message] = m
  return {
    item: logItem(
      ZJ_ERROR_ID_PREFIX,
      now,
      network,
      source,
      processOf(detail),
      remote,
      [proxy],
      ruleType ?? '',
      rulePayload ?? '',
    ),
    message,
  }
}


/** 解析一条 mihomo 规则匹配日志；不是 REJECT 的返回 null */
export const parseRejectLog = (
  payload: string,
  now = new Date(),
): IConnectionsItem | null => {
  const m = LINE_RE.exec(payload.trim())
  if (!m) return null
  const [, network, sourceDetail, remote, ruleText, ruleUsing, noMatchUsing, plainUsing] = m
  const chains = parseChain(ruleUsing ?? noMatchUsing ?? plainUsing ?? '')
  if (!chains[0].toUpperCase().startsWith('REJECT')) return null

  // 来源："1.2.3.4:5678(进程名)" / "1.2.3.4:5678(进程名, uid=501)" / "1.2.3.4:5678(uid=501)"
  const src = /^(.*?)(?:\((.*)\))?$/.exec(sourceDetail) ?? []

  let rule = ''
  let rulePayload = ''
  if (ruleText) {
    const r = /^([^(]+)(?:\((.*)\))?$/.exec(ruleText)
    rule = r?.[1] ?? ruleText
    rulePayload = r?.[2] ?? ''
  } else if (noMatchUsing) {
    rule = 'Match'
  }

  return logItem(
    ZJ_REJECT_ID_PREFIX,
    now,
    network,
    src[1] ?? sourceDetail,
    processOf(src[2]),
    remote,
    chains,
    rule,
    rulePayload,
  )
}

// ---------- 日志订阅（有页面在用时才连） ----------

let items: IConnectionsItem[] = []
/** 出错条目的错误说明（按 id） */
const errorMessages = new Map<string, string>()
const errorKeys = new Map<string, { id: string; at: number }>()
const listeners = new Set<() => void>()
let socket: MihomoWebSocket | null = null
let connecting = false
let reconnectTimer: ReturnType<typeof setTimeout> | null = null

const notify = () => listeners.forEach((listener) => listener())

const push = (item: IConnectionsItem) => {
  if (items.length >= MAX_ITEMS) {
    const dropped = items.slice(0, items.length - MAX_ITEMS + 1)
    dropped.forEach((old) => errorMessages.delete(old.id))
    items = [...items.slice(1 - MAX_ITEMS), item]
  } else {
    items = [...items, item]
  }
  notify()
}

const keyOf = (c: IConnectionsItem) =>
  `${c.metadata.sourceIP}:${c.metadata.sourcePort}>${c.metadata.host || c.metadata.destinationIP}:${c.metadata.destinationPort}`

const pushError = (item: IConnectionsItem, message: string) => {
  const key = keyOf(item)
  const now = Date.now()
  const previous = errorKeys.get(key)
  if (previous && now - previous.at < ERROR_MERGE_MS && errorMessages.has(previous.id)) {
    // 同一个请求的重试：只更新错误说明
    errorMessages.set(previous.id, message)
    errorKeys.set(key, { id: previous.id, at: now })
    items = [...items]
    notify()
    return
  }
  errorMessages.set(item.id, message)
  errorKeys.set(key, { id: item.id, at: now })
  push(item)
}

/** 日志条目的状态：被拒绝 / 出错（带错误说明）；不是日志条目返回 null */
export const getZjLogEntryInfo = (
  id: string,
): { status: 'rejected' | 'error'; message?: string } | null => {
  if (id.startsWith(ZJ_REJECT_ID_PREFIX)) return { status: 'rejected' }
  if (id.startsWith(ZJ_ERROR_ID_PREFIX))
    return { status: 'error', message: errorMessages.get(id) }
  return null
}

const scheduleReconnect = () => {
  if (reconnectTimer || listeners.size === 0) return
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null
    void connect()
  }, RECONNECT_DELAY_MS)
}

const closeSocket = async () => {
  const current = socket
  socket = null
  if (current) await current.close().catch(() => undefined)
}

const connect = async () => {
  if (socket || connecting || listeners.size === 0) return
  connecting = true
  try {
    const ws = await MihomoWebSocket.connect_logs('INFO')
    if (listeners.size === 0) {
      await ws.close().catch(() => undefined)
      return
    }
    socket = ws
    ws.addListener((message) => {
      if (socket !== ws || message.type !== 'Text') return
      if (message.data.startsWith('Websocket error')) {
        void closeSocket().then(scheduleReconnect)
        return
      }
      try {
        const log = JSON.parse(message.data) as { type?: string; payload?: string }
        if (!log.payload) return
        if (log.type === 'info') {
          const item = parseRejectLog(log.payload)
          if (item) push(item)
        } else if (log.type === 'warning') {
          const parsed = parseErrorLog(log.payload)
          if (parsed) pushError(parsed.item, parsed.message)
        }
      } catch {
        // 不是 JSON，忽略
      }
    })
  } catch (err) {
    console.warn('[ZJ] 订阅 mihomo 日志失败', err)
    scheduleReconnect()
  } finally {
    connecting = false
  }
}

const subscribe = (listener: () => void) => {
  listeners.add(listener)
  void connect()
  return () => {
    listeners.delete(listener)
    if (listeners.size > 0) return
    if (reconnectTimer) {
      clearTimeout(reconnectTimer)
      reconnectTimer = null
    }
    void closeSocket()
  }
}

const EMPTY: IConnectionsItem[] = []
const subscribeNoop = () => () => undefined

/** 从日志补出来的请求：被 REJECT 的和拨号出错的（旧的在前）；enabled 为 false 时不订阅日志 */
export const useZjRejectedConnections = (enabled: boolean) =>
  useSyncExternalStore(
    enabled ? subscribe : subscribeNoop,
    () => (enabled ? items : EMPTY),
    () => EMPTY,
  )


export const clearZjRejectedConnections = () => {
  items = []
  errorMessages.clear()
  errorKeys.clear()
  notify()
}

/**
 * 把 REJECT 条目并进「已关闭」列表（按开始时间排，旧的在前，和已关闭列表一致）。
 * 如果同一个请求也被连接快照抓到了（来源端口和目标都一样），就不重复显示。
 */
export const mergeRejectedIntoClosed = (
  closed: IConnectionsItem[],
  rejected: IConnectionsItem[],
  active: IConnectionsItem[] = [],
) => {
  if (rejected.length === 0) return closed
  const seen = new Set([...closed, ...active].map(keyOf))
  const extra = rejected.filter((c) => !seen.has(keyOf(c)))
  if (extra.length === 0) return closed
  const startOf = (c: IConnectionsItem) => Date.parse(c.start || '') || 0
  return [...closed, ...extra].sort((a, b) => startOf(a) - startOf(b))
}
