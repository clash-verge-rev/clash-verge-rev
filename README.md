# Clash Verge

A Clash Meta GUI based on [Tauri](https://tauri.app).

## Development

Install the prerequisites for Tauri first, then run:

```shell
pnpm i
pnpm run prebuild
pnpm dev
```

`pnpm dev` runs the desktop app in debug mode against the single Service
channel: an installed service is reused, and an uninstalled one keeps the app
in Sidecar mode. Debug sessions keep their profiles and settings in the
isolated `.dev` application data directory.

## License

GPL-3.0. See [LICENSE](./LICENSE).
