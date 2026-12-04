const SERVICE_URL_PREFIX =
  'https://github.com/clash-verge-rev/clash-verge-service-ipc/releases/download'

export function resolveServiceBundle(metadata, host, platform) {
  const app = metadata.packages.find(
    (pkg) =>
      pkg.name === 'clash-verge' && metadata.workspace_members.includes(pkg.id),
  )
  const dependency = app?.dependencies.find(
    (dep) => dep.name === 'clash_verge_service_ipc',
  )
  const edge = metadata.resolve.nodes
    .find((node) => node.id === app?.id)
    ?.deps.find((dep) => dep.name === 'clash_verge_service_ipc')
  const service = metadata.packages.find((pkg) => pkg.id === edge?.pkg)
  if (!service || !dependency) {
    throw new Error('Cargo did not resolve the desktop IPC client dependency')
  }
  if (!service.source || new URL(service.source).searchParams.has('rev')) {
    return { manifest: service.manifest_path }
  }

  const declared = dependency.req.replace(/^[=^]/, '')
  if (declared !== service.version) {
    throw new Error(
      `Service release version ${declared} differs from the resolved IPC client ${service.version}`,
    )
  }
  const version = `v${declared}`
  const archiveExt = platform === 'win32' ? 'zip' : 'tar.gz'
  const archiveFile = `clash-verge-service-ipc-${version}-${host}.${archiveExt}`
  return {
    archiveFile,
    downloadURL: `${SERVICE_URL_PREFIX}/${version}/${archiveFile}`,
  }
}
