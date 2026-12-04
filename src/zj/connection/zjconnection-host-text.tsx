// ZJ 定制：主机文字，主域名部分加粗
export const ZjHostText = ({
  prefix,
  core,
  suffix,
}: {
  prefix: string
  core: string
  suffix: string
}) => (
  <span
    title={`${prefix}${core}${suffix}`}
    style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}
  >
    {prefix}
    {core && <b style={{ fontWeight: 700 }}>{core}</b>}
    {suffix}
  </span>
)
