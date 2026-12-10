# 回听 ReEng（beta）

Omarchy 顶栏插件：回溯另一台 Windows 电脑上 [Screenpipe](https://screenpi.pe) 录下的声音。按日期和时间找到一段，听原声、看转写，点一句就从那句播。

*Omarchy bar plugin for browsing and replaying audio that Screenpipe recorded on another (Windows) machine over SSH: timeline by date and time, transcripts, click a sentence to play from it.*

![完整回溯（演示数据）](docs/main.png)

> 这是 beta 版（0.2.0-beta.1）。截图里的转写全部是虚构的演示数据。

## 能做什么

- **顶栏图标**：左键打开紧凑面板（今天两路概览、搜索近 7 天、最近片段、迷你播放条）；右键打开完整回溯；中键播放 / 暂停；播放中滚轮前后跳 5 秒。关掉面板或窗口后继续播放。
- **完整回溯**：
  - **时间线**：左栏月历；上方全天条，麦克风与系统声分两路；下方可放大到 1 小时的时间线；空档用斜纹表示，可以压缩长空档。
  - **列表与转写**：同一时段的两路合并成一张卡；转写当前句高亮并跟随，点句跳播。
  - **播放控制**：倍速 0.5×–2× 七档，变速不变调；连续播放。
  - **搜索与筛选**：先在本机缓存里即时匹配，再请 WIN 端全文检索；可按日期范围和来源筛选。
- **两路混播**：同一时段麦克风和系统声都录到时，默认混在一起播（通话能听到双方）。只选一种来源时只播那一路。
- **键盘**：
  - Tab 按顺序走 8 个区域：搜索、日期、来源与筛选、日历、时间线、片段、转写、播放条。区域内用方向键，↵ 执行。按 `?` 看速查。
  - 常用键：Space 播放，← → 5 秒，[ ] 上一段 / 下一段，- = 调速，/ 搜索，PgUp / PgDn 换天，Esc 逐级退出。
- **状态**：WIN 离线时只看缓存、只播已缓存的部分；转写服务出错时原声照常；原声已被清理时转写仍可读。
- **深链**：`omarchy-shell shell summon io.github.zzhan111.reeng '{"date":"2026-11-26","at":"14:32:08"}'` 直接打开到那一刻。

![紧凑面板（演示数据）](docs/panel.png)

## 依赖

本机（Omarchy）：
- Omarchy 4 的 Quickshell 桌面
- `python3`、`ssh`、`mpv`、`ffmpeg`

录音的 Windows 电脑：
- Screenpipe 在运行（本机 API 默认 `127.0.0.1:3030`），开启了音频录制
- OpenSSH 服务端，能用密钥免密登录（本插件用 `BatchMode=yes`、`StrictHostKeyChecking=yes`，请先手动 `ssh` 一次确认主机指纹）
- 该用户的 `PATH` 里有 `node`（Node.js 18+）

## 安装

```bash
omarchy plugin add https://github.com/zzhan111/reeng-omaplugin
omarchy plugin enable io.github.zzhan111.reeng --section right
```

## 配置

WIN 连接设置写在本机文件 `~/.config/io.github.zzhan111.reeng/reeng.conf`（`$XDG_CONFIG_HOME` 优先；也可以用环境变量 `REENG_CONFIG` 指到别处）。这个文件只在你自己的电脑上，不属于插件仓库。进程环境变量里同名的设置优先于文件。

```ini
# 必填：ssh 目标（~/.ssh/config 里的主机别名，或 user@host）
REENG_SSH_HOST=my-windows-box
# 可选：直连的地址（例如 Tailscale IP）。设了就不经过 ssh 配置里的 ProxyCommand
REENG_SSH_HOSTNAME=
# 可选：Screenpipe 数据目录（默认 %USERPROFILE%\.screenpipe）
REENG_WIN_DATA_DIR=
# 可选：screenpipe 可执行文件（默认在 PATH 里找 screenpipe）
REENG_WIN_EXE=
# 可选：Screenpipe API 端口（默认 3030）
REENG_WIN_PORT=3030
```

没配置时，面板和窗口会显示“未配置 WIN 连接”。改完点“重试”即可，不用重启 Shell。

自检（只打印状态、数量和时间，不打印转写）：

```bash
~/.config/omarchy/plugins/io.github.zzhan111.reeng/bin/reeng-bridge status
~/.config/omarchy/plugins/io.github.zzhan111.reeng/bin/reeng-bridge days 2026-11-20 2026-11-26
```

## 数据与隐私

- **不常驻**：登录时不启动任何后台进程。打开面板或窗口时才拉起一个小的数据桥进程，空闲 15 分钟自行退出。它不监听网络端口，只在 `$XDG_RUNTIME_DIR/io.github.zzhan111.reeng/` 下开一个仅本人可访问的 Unix 套接字。
- **令牌不出 WIN**：每次请求经 SSH 在 WIN 上运行一个只读脚本。它列录音目录、经本机回环取转写、按白名单读音频块，路径严格限制在 Screenpipe 录音目录内。Screenpipe 的 API 令牌只在 WIN 上的那个进程里使用，不传回本机，也不写进任何文件或日志。
- **本机缓存**：放在 `~/.cache/io.github.zzhan111.reeng/`，目录 700、文件 600。
  - 原声块：上限 1 GB，按最近使用淘汰。
  - 混好的两路窗口：上限 256 MB。
  - 索引与转写：保留 30 天。
- **界面安全**：所有转写按纯文本显示；搜索高亮先转义再加标记。
- **截图脱敏**：设 `REENG_REDACT=1` 时，数据桥把发给界面的转写、标题和说话人都换成圆点，适合截图或录屏。

## 已知限制（beta）

- 界面只有简体中文和英文，其他语言回退到英文。
- 搜索走 Screenpipe 的本机 HTTP API（经 SSH），不是 MCP。
- 完整回溯是普通窗口，默认按 Hyprland 规则平铺；想默认浮动需要自己加窗口规则。
- 两路混音只用 ffmpeg 测过电平和时间对齐，还没有大量真实通话的听感反馈。
- 每个 WIN 请求都新建一次 SSH 连接（不复用连接，因为复用时并发请求偶尔会卡住），所以单个请求会慢约 0.3–1 秒。

## 许可

MIT，见 [LICENSE](LICENSE)。
