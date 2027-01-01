export async function getSignature(url) {
  const response = await fetch(url, {
    method: 'GET',
    headers: { 'Content-Type': 'application/octet-stream' },
  })

  return response.text()
}

export function prepareUpdaterData(updateData) {
  for (const [key, platform] of Object.entries(updateData.platforms)) {
    if (!platform.url) {
      console.log(`[Error]: failed to parse release for "${key}"`)
      delete updateData.platforms[key]
    }
  }

  const proxyData = JSON.parse(JSON.stringify(updateData))
  for (const platform of Object.values(proxyData.platforms)) {
    platform.url = `https://update.hwdns.net/${platform.url}`
  }
  return proxyData
}

export async function replaceUpdaterAssets(
  repos,
  options,
  release,
  primary,
  proxy,
) {
  for (const asset of release.assets) {
    if (asset.name === primary.name) {
      await repos.deleteReleaseAsset({ ...options, asset_id: asset.id })
    }

    if (asset.name === proxy.name) {
      await repos
        .deleteReleaseAsset({ ...options, asset_id: asset.id })
        .catch(console.error)
    }
  }

  for (const { name, data } of [primary, proxy]) {
    await repos.uploadReleaseAsset({
      ...options,
      release_id: release.id,
      name,
      data: JSON.stringify(data, null, 2),
    })
  }
}
