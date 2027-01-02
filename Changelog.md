<!-- Release-notes skeleton. Entries accumulate in ./Changelog.md as PRs land;
     before publishing a release, distill them:
     - user-visible changes only — no dev tooling, CI fixes, or refactors whose
       effect is already covered by another entry
     - describe outcomes, not internals: no internal module names, IPC or
       protocol details, or implementation mechanics — write what the user
       observes, not how the code achieves it
     - one line per theme: merge entries that share a root cause
     - each entry fits a single readable line (about 60 CJK characters); if it
       overflows, it is packing multiple themes or detail that belongs in the
       linked issue/PR — split it or drop the detail
     - line grammar: open with a verb (修复/新增/优化), with the platform
       first (Windows/macOS/Linux) when the change is platform-specific;
       merge sub-symptoms as 主题：症状、症状; full-width punctuation,
       「」 for UI labels, backticks for config keys and commands
     - omit the redundant suffix 「的问题」; end with the concrete symptom
       or outcome instead
     - platform entries sit under their platform heading (bold, emoji
       prefixed, ordered Windows/macOS/Linux, combined for pairs like
       macOS/Linux) at the end of their section;
       scripts/release/group-platforms.sh regroups, --check verifies
     HTML comments are stripped by the update dialog's sanitizer and hidden on
     GitHub, so they never reach users. -->
## v2.6.1

> [!IMPORTANT]
> **macOS**：TUN 模式下，Clash Verge 不再主动修改网卡 DNS 或写入占位地址，DNS 接管交由 Mihomo 管理。
> Fake-IP 下「Auto」默认使用 `native`，自定义内核需 Mihomo v1.19.33 或更高版本。

- **Mihomo 内核升级至 v1.19.36**

<details>
<summary><strong> 🐞 修复问题 </strong></summary>

- 修复扩展脚本计算的监听端口可能导致配置校验失败
- 修复扩展脚本改变 DNS 策略优先级及 Hosts 配置顺序
- 修复 DNS 覆写中「Fallback」示例包含国内 DNS，避免后备解析配置错误

**🍎 macOS**

- 修复 macOS 关闭主窗口时系统菜单栏上下跳动
- 修复 macOS 托盘图标过大
- 修复 macOS 开启 TUN 后浏览器自动升级至 DoH，导致访问缓慢或域名分流失效

</details>

<details>
<summary><strong> ✨ 新增功能 </strong></summary>

- 新增按订阅和代理组保存的代理链，可像普通节点一样切换并直接替换链中节点
- 新增「代理链概览」，可查看已启用的分组、全部断开或清理未使用的代理链
- 新增「连接」页按链路中的代理组名或节点名搜索连接
- 新增 Tailscale 支持，可在「流量隧道管理」中配置专网分流，也可让出口节点接管兜底流量或全部流量

**🖥️ Windows**

- Windows 新增「当前节点」悬浮窗，隐藏主窗口后仍可查看节点、延迟和实时网速

</details>

<details>
<summary><strong> 🚀 优化改进 </strong></summary>

- 优化订阅下载：响应大小上限由 4 MiB 提高至 8 MiB
- 优化「链式代理」风险提示，已有代理链连接时再次进入不再弹窗
- 优化代理链，断开后自动移除运行配置中的对应节点，保留已保存的链路
- 优化「连接」页表格排序：切换页面或重启后保留排序列和方向
- 优化安装包体积：不再内置 Mihomo Alpha 内核，首次切换时提示下载并显示进度

</details>
