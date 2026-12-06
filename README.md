# Mac-hound · 哮天犬 (Erlang's Hound)

> A lightweight, zero-dependency native macOS guardian inspired by **Erlang's Hound (哮天犬)** -- keeping your core workflow responsive and preventing watchdog freezes.

兼容 Intel x86_64 与 Apple Silicon 的纯原生单进程 Swift macOS 菜单栏防卡死与核心应用弹性让路工具。零第三方运行时依赖，仅需系统自带 `swiftc` 即可本地编译运行，常驻内存约 30--40 MB。

<p align="center">
  <img src="assets/screenshot.png" alt="Mac-hound 面板截图" width="360" />
</p>

## 核心特性

- **双频自适应与混合事件驱动**：面板关闭时每 5 秒低耗巡检，展开面板自动切至 2 秒实时刷新；同时接入内核 `DispatchSourceMemoryPressure` 内存压力事件与 `NSWorkspace` 前台/休眠/唤醒钩子。
- **核心应用保护与三态滞回弹性让路**：
  - 支持动态配置核心应用名单与 **PPID 进程树继承**（`node -> npm -> esbuild` 等子进程自动豁免）；
  - 非核心后台应用切后台满 30 秒后通过 Darwin 原生 `setpriority(PRIO_DARWIN_BG)` 降级 CPU 与 I/O 优先级，切回前台毫秒恢复；
  - 核心工作流高负载、内存高压或换页风暴时，按持续秒数滞回防抖并分批暂冻非核心后台，负载回落错峰解冻；
  - `P=1` 内存压力滞后兜底：在 Swap >= 7 GB 且换页抖动 >= 20000/s 时依然触发定向保护，防止磁盘 I/O 被写死。
- **不可绕过的安全门禁与冻结账本**：
  - 全工程所有 `kill()` / `setpriority()` 调用唯一收口于 `ProcessActuator`；
  - `SafetyGate` 强制拦截对 `pid <= 1`、自身进程、系统核心底座、Chrome 主进程、核心应用子树及前台应用的自动暂停/终止指令；
  - `FreezeLedger` 持久化冻结记录，支持休眠前自动全量解冻、优雅退出恢复及异常重启防孤儿恢复。
- **黑匣子取证与离线单测**：滚动记录最近 10 分钟系统快照与主线程 UI 卡顿微快照，内置独立 `swiftc` 离线单测套件（`Tests/run-tests.sh`）。

## 快速开始

运行前提：macOS 13.0+，已安装 Xcode Command Line Tools（如未安装请先执行 `xcode-select --install`）。

```zsh
git clone https://github.com/msunh-dev/Mac-hound.git
cd Mac-hound
chmod +x install.sh uninstall.sh Tests/run-tests.sh
./install.sh
```

运行离线单测：

```zsh
./Tests/run-tests.sh
```

卸载：

```zsh
./uninstall.sh
```

## 配置文件

首次启动会自动在 `~/.local/share/mac-hound/config.json` 生成配置（支持热重载），完整字段参考 [config.example.json](config.example.json)。

## 安全边界与免责声明

本工具会使用标准 POSIX / Darwin 系统调用（`SIGSTOP`、`SIGCONT`、`SIGTERM`、`setpriority`）对非核心后台进程进行降级或暂冻。尽管内置了 `SafetyGate` 安全门禁、休眠前自动全量解冻与启动防孤儿恢复机制，但仍建议在使用前了解相关行为；本软件按 MIT 协议以「现状」提供，使用风险由使用者自行承担。

## License

[MIT](LICENSE) © [msunh-dev](https://github.com/msunh-dev)
