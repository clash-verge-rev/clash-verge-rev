# Clash Verge for macOS

Clash Verge 的 macOS 原生重写版：界面完全由 **SwiftUI + AppKit** 构建，使用 Swift Concurrency、Swift Charts、CoreImage、Security（钥匙串）、ServiceManagement、JavaScriptCore 等 Apple 系统框架。项目不再包含 Tauri、React、HTML/CSS/TypeScript 前端，也不使用 `WKWebView` / `WebKit`，且没有任何第三方 Swift Package 依赖。

mihomo 内核以当前用户的本地子进程方式运行（Sidecar），应用通过回环 HTTP / WebSocket 控制器管理它。数据目录与旧版 Clash Verge 保持一致，已有的配置、订阅和规则可以直接继续使用。

## 功能

- **主页**：当前配置与订阅用量、当前节点、系统代理 / TUN 开关、代理模式、实时流量图表（下载 / 上传）、活动连接与内存、自定义网站测试速测、公网 IP 信息、内核与系统信息、卡片显示设置。
- **代理**：按代理组浏览节点、在 Selector 组中切换节点、单个 / 整组 / 全部延迟测试、延迟排序与筛选、代理提供者更新与健康检查。
- **配置**：订阅链接导入、本地 YAML 导入、创建本地配置、启用 / 更新 / 全部更新、通过代理更新、用量与到期信息、二维码分享、排序、删除确认。
- **配置编辑**：内置编辑器用于订阅 YAML、扩展配置（Merge）、扩展脚本（JavaScript，由独立辅助进程中的 JavaScriptCore 执行，带 5 秒超时）、规则 / 代理 / 代理组序列覆盖，以及全局 Merge / Script；并支持查看运行时配置。
- **连接**：实时连接列表、搜索、排序、暂停刷新、单条 / 全部关闭（带确认）、连接详情（规则、链路、进程、目标等）。
- **规则**：规则搜索、按类型 / 策略筛选、规则提供者列表与更新。
- **日志**：应用日志与内核日志、级别过滤、搜索、新旧排序、清空、打开日志目录。
- **测试**：内置 Netflix / YouTube / Disney+ / ChatGPT / Claude / Gemini / Spotify / TikTok / Bilibili / Bahamut / Prime Video / Muse 解锁检测与自定义 URL 测试。
- **设置**：系统代理与 TUN、开机启动、静默启动、Clash 运行时开关（局域网、DNS 覆写、IPv6、统一延迟、日志级别）、端口、外部控制器、Web UI（内置三个默认面板）、GeoData 更新、网络接口、隧道、主题强调色、布局、延迟测试参数、备份（本地 zip 与 WebDAV）、诊断导出、更新检查、菜单栏常驻、搜索。
- **菜单栏与深链**：菜单栏图标显示状态 / 可选实时网速，快速切换模式、配置、系统代理 / TUN、停止 / 重启内核；支持 `clash://`、`clash-verge://` 订阅链接（保留订阅 URL 自带的 `&` 参数并支持二次编码）与 YAML 文件打开。
- **多语言**：复用原项目的 15 套界面翻译资源，新增文案提供中文与英文，其余语言回退到英文。

## 环境要求

- macOS 13 Ventura 或更新版本（Apple Silicon 或 Intel，按当前主机架构构建）
- Swift 6.1 工具链（Xcode 或 Command Line Tools 均可，`swift build` 不需要完整 Xcode 工程）
- 可选的 mihomo 内核可执行文件

> 仅安装 Command Line Tools 时系统不提供 `XCTest` 模块，裸 `swift test` 会失败；`make test` / `./scripts/run-tests.sh` 会自动检测并在临时 SwiftPM 包中用内置的兼容测试宿主运行同一套测试。安装 Xcode 或完整 Swift 工具链后则直接走 `swift test`。

## 准备内核

本仓库不内置 mihomo 二进制，应用会按以下顺序查找内核：

1. 环境变量 `CLASH_VERGE_CORE`
2. 应用包内可执行文件同目录的 `verge-mihomo` / `mihomo`，或 `Contents/Resources/` 下的同名文件
3. 应用数据目录下的 `cores/mihomo`（设置页“选择内核文件”会以原子替换方式复制并赋予可执行权限，优先于已下载版本）
4. `~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev-cores/` 中对应版本的已下载内核
5. Homebrew / PATH / 仓库开发目录中的 `mihomo`

推荐直接安装：

```shell
brew install mihomo
```

或者在打包时把内核嵌入应用包：

```shell
MIHOMO_BINARY=/path/to/mihomo make app
```

也可以把可执行文件放到 `Resources/verge-mihomo` 或 `bin/verge-mihomo` 后执行 `make app`（这些路径已加入 `.gitignore`）。

## 构建与运行

```shell
make build         # 构建应用与脚本辅助进程（Debug）
make test          # 运行全部核心单元测试（自动适配 CLT / Xcode）
make run           # 使用独立 .dev 数据目录启动应用
make app           # 生成 build/ClashVerge.app（release，ad-hoc 签名并通过 codesign --verify）
open build/ClashVerge.app
```

等价的 Swift 命令：

```shell
swift build
swift build --product ClashVergeScriptRunner
./scripts/run-tests.sh
swift build -c release --product ClashVerge
./scripts/build-app.sh release
```

`make run` / 裸二进制运行使用独立的开发数据目录（`io.github.clash-verge-rev.clash-verge-rev.dev`）；正式 `.app` 使用原版目录 `~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev`。

`build-app.sh` 会把脚本辅助进程嵌入 `Contents/MacOS/`、把 SwiftPM 资源包放入 `Contents/Resources/`，先签名嵌套可执行文件再签名应用本身，并执行 `codesign --verify --deep --strict`。当前只做本地 ad-hoc 签名；公开发布仍需配置 Developer ID、Hardened Runtime 与公证。

### 环境变量

| 变量 | 作用 |
| --- | --- |
| `CLASH_VERGE_HOME` | 覆盖应用数据目录（调试 / 测试时常用，同时视为开发模式） |
| `CLASH_VERGE_DEV=1` | 使用 `.dev` 数据目录 |
| `CLASH_VERGE_CORE` | 指定 mihomo 可执行文件路径 |
| `CLASH_VERGE_SCRIPT_RUNNER` | 覆盖脚本辅助进程路径（测试 / 调试用） |

## 项目结构

```text
Package.swift                     SwiftPM 描述：Core 库、应用、脚本辅助进程、测试目标
Sources/
  ClashVergeCore/                 无 UI 的核心逻辑
    Models.swift                  Verge / Clash / 配置订阅数据模型
    YAML.swift                    纯 Swift、带深度与大小限制的 YAML 解析 / 序列化与 JSON 桥接
    AppPaths.swift                数据目录与内核查找
    ConfigStore.swift             YAML 文件安全读写、默认配置初始化与异步轮转 FileLogger
    ConfigRenderer.swift          运行时配置渲染、Merge 与隔离的 JavaScriptCore 扩展脚本
    Subscription.swift            订阅下载、响应头解析、Base64 / 分享链接解码
    DeepLinkParser.swift          `clash://` / `clash-verge://` 深链解析
    ProfileService.swift          配置 CRUD、扩展文件、自动更新调度
    MihomoAPI.swift               REST 客户端、响应模型与有界缓冲 WebSocket 流
    CoreManager.swift             mihomo 子进程生命周期管理
    SystemProxy.swift             networksetup 系统代理控制（必要时管理员授权）
    NetworkInfo.swift             网卡信息与公网 IP 查询
    LaunchAtLogin.swift           SMAppService / LaunchAgent 开机启动
    BackupService.swift           本地 zip 备份与 WebDAV 备份（解压前校验符号链接与大小）
    MediaUnlock.swift             流媒体 / AI 服务解锁检测
    UpdateService.swift           GitHub Release 更新检查与版本比较
    Diagnostics.swift             诊断信息导出与脱敏
    KeychainStore.swift           钥匙串密码保存
  ClashVergeScriptRunner/         独立 JavaScriptCore 脚本宿主（父进程 5 秒超时后终止）
  ClashVerge/                     SwiftUI + AppKit 应用层
    ClashVergeApp.swift           应用入口、菜单栏、命令菜单、AppDelegate
    AppResources.swift            在 `swift run` 与 .app 中定位 SwiftPM 资源包
    AppModel*.swift               主状态管理与业务动作
    RootView.swift                导航分栏、侧边栏与状态栏
    HomeView / ProxiesView / ProfilesView / ConnectionsView /
    RulesView / LogsView / UnlockView / SettingsView / SettingsSheets
    Components.swift / Theme.swift / Localization.swift
    Resources/locales/            15 种语言的 JSON 翻译资源
Tests/ClashVergeCoreTests/        YAML、订阅、渲染、深链、配置、API、备份、系统服务等单元测试
scripts/build-app.sh             零 Xcode 依赖的 .app 打包脚本
scripts/run-tests.sh             XCTest / 独立测试宿主自动切换
assets/icon.icns                 应用图标
```

## 数据与兼容性

应用读写原有文件布局：

```text
~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/
├── verge.yaml            应用设置
├── config.yaml           Clash / mihomo 控制面配置（端口、控制器密钥、TUN 等）
├── profiles.yaml         配置列表、扩展关联、订阅用量与已选节点
├── clash-verge.yaml      每次生成的运行时配置
├── dns_config.yaml       可选的 DNS 覆写配置
├── profiles/             订阅 YAML、扩展脚本与规则覆盖文件
├── logs/                 应用与内核日志
└── clash-verge-rev-backup/  本地备份 zip
```

- 保留 `verge.yaml` 的顶层未知键与 `profiles.yaml` 条目的未知键（例如旧版 `proxy_chains`）。
- 已有文件解析失败时应用不会覆盖原文件：启动时跳过自动启动内核并提示修复，退出时也不会写回默认配置。
- 配置文件中的 `file` 字段仅允许位于 `profiles/` 下的纯文件名，拒绝路径穿越。
- WebDAV 密码存储在 macOS 钥匙串中，不再写入 `verge.yaml`；新建备份会剥离 WebDAV 地址与用户名，恢复备份不会把钥匙串密码发送到备份中指定的其他主机。旧版加密保存的 WebDAV 字段不会自动解密，升级后需要重新填写 WebDAV 设置。
- 配置扩展脚本在独立进程 `ClashVergeScriptRunner` 中通过系统 JavaScriptCore 执行，入口为 `main(config, profileName)`，支持 `console.log/info/warn/error/debug/table`；脚本超过 5 秒会被终止并按异常处理（保留原配置）。

## 说明与限制

- **TUN 需要内核权限**：本版本没有内置旧版的 root Service 辅助程序，mihomo 以当前用户 Sidecar 方式运行。普通用户开启 TUN 时内核通常因无法创建 `utun` 而失败，应用会提示并回滚到之前的配置；若启动时保留了 `enable_tun_mode: true` 且失败，会自动关闭 TUN 后重试普通启动。系统代理本身无需 root，但修改时可能弹出由 `osascript` 触发的管理员授权对话框。
- **WebDAV 与备份归档**：出于凭据安全考虑，WebDAV 仅允许 HTTPS，或本机回环地址上的 HTTP；旧版位于 `<base>/clash-verge-rev-backup/` 子目录的远端备份不会被自动发现，需要将应用指向对应目录。恢复的 zip 备份必须是 Unix 格式（由 macOS `ditto` / `zip` 等生成），包含符号链接、非常规文件、路径穿越或非 Unix 来源条目的归档会被拒绝。
- **脚本辅助进程**：`.app` 与 `make run` 始终包含 `ClashVergeScriptRunner` 并强制执行 5 秒超时；若绕过 `make build` 直接对单个 `ClashVerge` 目标执行 `swift run`，脚本会回退到进程内 JavaScriptCore 执行。
- **更新检查**：只提示并打开发布页面，不包含自动下载安装。
- **未迁移的旧版功能**：全局快捷键、PAC 模式、代理守卫、自动延迟检测、自动切换选择组、Tailscale 集成、内核服务安装/修复与自动更新安装未在本次原生化中实现；相关配置键会保留在文件中但不会生效。
- **架构**：默认仅构建当前主机架构（本机为 arm64），未提供 universal binary 打包参数。
- 应用完全不含 WebKit：界面渲染只使用 SwiftUI / AppKit / CoreAnimation / Swift Charts，没有嵌入浏览器或网页视图。

## 许可证

GPL-3.0，详见 [LICENSE](./LICENSE)。
