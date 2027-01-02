import {
  applyHttpOrSocksOptions,
  decodeAndTrim,
  parsePortOrDefault,
  parseUrlLike,
  stripUriScheme,
} from './helpers'

export function URI_HTTP(line: string) {
  return parseHttpOrSocks(line, ['http', 'https'], 'Invalid http uri')
}

export function URI_SOCKS(line: string) {
  return parseHttpOrSocks(line, ['socks5', 'socks'], 'Invalid socks uri')
}

function parseHttpOrSocks(
  line: string,
  schemes: ['http', 'https'] | ['socks5', 'socks'],
  errorMessage: string,
) {
  const [type] = schemes
  const input = stripUriScheme(line, schemes, errorMessage)
  if (!input) throw new Error(errorMessage)
  const parts = parseUrlLike(input, { errorMessage })
  const port = parsePortOrDefault(parts.port, 443)
  const proxy: IProxyHttpConfig | IProxySocks5Config = {
    type,
    name:
      decodeAndTrim(parts.fragment) ??
      `${type.toUpperCase()} ${parts.host}:${port}`,
    server: parts.host,
    port,
  }
  applyHttpOrSocksOptions(proxy, parts)
  return proxy
}
