# TouchToCode

[English](README.md) | **简体中文**

> **尚未打磨的实验性项目。** 这是一个快速做出来、测试有限的业余项目。可能有不少粗糙之处和缺失的功能，
> 也可能随时变动。它使用 macOS 的私有 API 来控制触控栏，并读取 Claude Code 和 Codex 未公开的数据，
> 因此任何一方更新都可能让它失效。使用风险自负，并请保留各工具自带的权限确认作为最后一道防线。

在 MacBook Pro 的触控栏上显示 Claude Code 和 Codex 的用量：上下文占用百分比，以及 5 小时和每周限额与
重置倒计时，覆盖这些工具运行的所有地方（本机、Docker、SSH 主机）。它还可以在触控栏上回应权限确认。

状态：已在真实的 Claude Code 和 Codex 会话中，在实体触控栏（运行 Ventura 的 Intel MacBook Pro）以及
Xcode 触控栏模拟器上测试过。远程机器已用 Docker Desktop 测试过。

与 Anthropic 或 OpenAI 无关，也未获其认可。Claude Code 和 Codex 是它们各自的产品。

## 系统要求

- 运行于 macOS 12 Monterey 或更高版本（Intel 或 Apple 芯片）。触控栏需要 2016–2020 年的 MacBook Pro；
  其他 Mac 上可以使用 Xcode 的触控栏模拟器。
- 构建需要 Xcode 15 或更高版本（Swift 5.9），Ventura 上也可以构建。
- 从其他 Mac 拷贝过来的版本只有临时（ad-hoc）签名，所以 macOS 第一次会阻止打开：在应用上点右键 ▸ 打开，
  或运行 `xattr -dr com.apple.quarantine TouchToCode.app`。权限切换所需的辅助功能权限，在每台 Mac 上
  以及每次重新构建后都要重新授权。

## 构建与运行

```sh
make            # 通用二进制（arm64 + x86_64）build/TouchToCode.app
make test       # 单元测试
make run        # 构建并打开
```

应用没有程序坞图标。它会在菜单栏添加一个图标，并在控制条中添加一个项目：Claude 的星芒 `✻`，空闲时为
灰色，有会话需要你处理时为琥珀色，有会话在工作时会转动，并按 Codex 的 2 秒节奏在灰色和白色之间呼吸。
轻点它即可展开完整的触控栏：

- **概览：** 每个来源一个按钮；放不下时可以滑动。轻点某个来源即可打开它的页面。
- **来源页面：** 滑动或轻点 › 在来源之间切换。✕ 返回概览；在概览上点 ✕ 会收起触控栏。

数字的显示方式在“设置 ▸ 通用”中设置（`~/.touchtocode/config.json` 里的 `usageDisplay`）：

| 值 | 显示 |
|---|---|
| `"agent"`（默认） | 按各工具习惯：Claude 页面显示**已用**，Codex 页面显示**剩余**（`80% 剩余`） |
| `"remaining"` | 全部显示剩余 |
| `"used"` | 全部显示已用 |

它也决定数值何时变成黄色或红色：

| 规则 | 黄色 | 红色 | 适用于 |
|---|---|---|---|
| Claude 自己的规则 | 已用 75% | 已用 90% | `"agent"` 下的 Claude 页面；`"used"` 下的全部页面 |
| Codex 自己的规则 | 剩余 15% | 剩余低于 15% | `"agent"` 下的 Codex 页面 |
| 剩余规则 | 剩余 20% | 剩余 10% | `"remaining"` 下的全部页面 |

更改会立即生效。

这台 Mac 没有触控栏？可以使用 Xcode 的模拟器：**Xcode ▸ Window ▸ Touch Bar ▸ Show Touch Bar**。

## 桌面窗口

没有触控栏，或者想在屏幕上也看到？桌面窗口以一个浮动的半透明面板（macOS 26 及以上为液态玻璃）
呈现与触控栏相同的内容，默认位于右上角：

- 点按菜单栏图标（右键打开菜单）、按 **⌃⌥Space**，或在触控栏概览中打开。需要手动关闭：☰ 进入概览，
  在概览中点 ✕ 关闭。
- › 切换来源（点按窗口后也可用 ← →）。可以拖到任意位置，并会记住位置。
- 收到权限确认时，窗口会展开显示请求以及“拒绝 / 终端 / 允许”，并跳到发出请求的会话。如果窗口原本是关闭的，
  它会从一个小小的 ✻ 气泡展开出现，作答后再收起。
- 按键（可在“设置 ▸ 桌面”中自定义，支持组合键）：按住 **Return** 5 秒批准，按住 **Esc** 2 秒拒绝；
  没有请求时按 Esc 隐藏窗口。显示请求时，这些按键在**任何应用**中都有效，在回答之前其他应用收不到它们。
  按住的要求让你在别处打字时不会误答：快速按一下 Return，或在 vim 里 `:wq` 之前按的 Esc，都不会生效。
  两者各有自己的按住时长（批准：立即 / 3 / 5 秒，拒绝：立即 / 1 / 2 / 3 秒）；设为“立即”的操作是单次按键，
  并且只在窗口获得焦点时有效。
- 窗口关闭时收到请求的**弹出样式**：气泡（✻ 展开成窗口）、流畅（先是 ✻，然后是“Asking…”横幅，最后是窗口）、
  通知和下拉（从最近的屏幕边缘滑入）、淡入、立即。窗口会从你拖到的屏幕角落向外展开（右上角：先向左，再向下）。
  开启“减弱动态效果”时，所有样式都改为淡入。
- 设置 ▸ 桌面：背景（玻璃的深浅）、弹出样式、气泡停留时间、快捷键、按住时长、重置位置。

## 发布

GitHub Actions（`.github/workflows/build.yml`）会针对版本标签、拉取请求以及手动触发（Actions ▸ Build ▸
Run workflow）运行测试并构建通用版本，压缩好的应用会附在每次运行上。推送版本标签会发布一个 GitHub Release，附带
`TouchToCode-<版本>.zip` 及其 SHA-256：

```sh
git tag v0.2.0 && git push origin v0.2.0
```

在本地，`make zip VERSION=0.2.0` 会在 `build/` 中生成同样的压缩包。

## 设置

菜单栏图标 ▸ **设置…**（⌘,），无需手动编辑任何文件：

- **通用：** 用量数字、语言、[增强显示](#增强显示实验性)、Claude 缓存倒计时、Claude 动词。
- **桌面：** [桌面窗口](#桌面窗口)的不透明度、快捷键、按住时长。
- **权限：** 实验性的权限切换，以及辅助功能授权状态。
- **钩子：** 为 Claude Code 和/或 Codex 安装或移除钩子，可选择**全局**或**单个项目**（选择其文件夹）。
  项目安装只对你生效：Claude 的 `.claude/settings.local.json` 和 Codex 的 `.codex/hooks.json`，都会加入
  仓库的 `.git/info/exclude`。你自己的钩子会保留，现有的 Claude 状态栏会继续工作（串联调用），每个文件
  会备份一次（`.ttc-backup`）。另外还可以安装 `ttc`（应用自带一份）以及拷贝配置片段。
- **设备：** 应用收到过报告的所有地方：可以改显示名称、调整页面顺序、隐藏或忘记。
- **远程：** [SSH 机器和 Docker 容器](#远程机器和-docker)，可编辑机器的名称、端口或容器地址。
- **连接：** 端口和令牌（重新启动后生效）。
- **清理：** 移除 TouchToCode 添加的内容：钩子（全局和项目中）、远程机器、`ttc`、备份以及应用数据，可逐项或一次全部移除。
  文件会被移到废纸篓。

更改会保存到 `~/.touchtocode/config.json` 并立即生效。

## 不安装 Claude Code 或 Codex 也能试用

```sh
scripts/mock-feed.sh demo    # 4 个模拟来源
scripts/mock-feed.sh grow    # Claude 的上下文逐渐升到琥珀色和红色
scripts/mock-feed.sh idle    # 停止动画
scripts/mock-feed.sh state   # 以 JSON 显示应用当前会展示的内容
scripts/mock-feed.sh end     # 结束模拟会话
```

下面这些会经过真实的采集器（`collectors/ttc`），和钩子一样；请先运行 `demo`：

```sh
scripts/mock-feed.sh tool claude Bash "npm test"   # 开始一个工具调用（增强显示）
scripts/mock-feed.sh tasks codex 2 5               # 一个任务列表，完成 2/5
scripts/mock-feed.sh agents claude 2               # 启动两个子代理（0 表示停止）
scripts/mock-feed.sh compact claude                # 开始压缩
scripts/mock-feed.sh ask long                      # 一个权限请求（bash、long、edit、plan、codex）
scripts/mock-feed.sh answer allow                  # 作答（应用需以 TTC_DEBUG=1 启动）
scripts/mock-feed.sh story codex                   # 约 30 秒的一整轮
```

## 连接 Claude Code 和 Codex

最简单的方式：设置 ▸ **钩子** ▸ 安装钩子（全局或单个项目）。手动方式：

1. 设置 ▸ **安装 ttc**（或 `make collectors`），会安装 `~/.touchtocode/bin/ttc`。
2. 菜单栏图标 ▸ **拷贝 Claude Code 配置**，合并到 `~/.claude/settings.json`。
   如果你已经有 `statusLine`，把它的命令设为 `TTC_CHAIN_STATUSLINE` 即可保留。
3. 菜单栏图标 ▸ **拷贝 Codex 配置**，放入 `~/.codex/hooks.json`。然后在 Codex 中批准一次新的钩子。

Docker 或 SSH：参见[远程机器和 Docker](#远程机器和-docker)，应用会替你完成设置。

## 远程机器和 Docker

设置 ▸ **远程**保存一个列表，列出除本机外运行 Claude Code 或 Codex 的地方：

- **SSH：** `~/.ssh/config` 中的主机，或 `user@host`。使用你自己的 SSH 密钥和配置（`BatchMode`），
  从不询问或保存密码。**设置**会把 `ttc` 拷贝过去并在那里安装钩子（和本机一样的合并方式与一次性备份）。
  **连接**会保持一条反向隧道，让钩子能连回这台 Mac，断开后会自动重连。
- **Docker：** 这台 Mac 上正在运行的容器（从列表中选择，或输入 `user@container` 以该用户运行）。
  设置和移除通过 `docker exec` 执行相同的步骤；不需要隧道，因为容器可以通过 `host.docker.internal`
  连到 Mac（Docker Desktop）。**检查**会在容器内测试，并告诉你它是否还没设置（重新创建的容器会从头开始）、
  是否缺少 `ttc` 需要的 `curl`，或是否连不到应用。
- 如果容器的 `~/.claude` 或 `~/.codex` 是从这台 Mac 挂载进去的文件夹，设置会跳过它：请改在本机设置该工具。
- **移除**会再把钩子和 `ttc` 删掉。页面以机器名称命名。
- 尚未支持：每台机器单独的令牌（应用自己的令牌不会传过去，所以使用远程时请不要设置令牌），以及
  Colima/Lima（它们连不到应用在 `127.0.0.1` 上的监听）。

也可以手动设置：把 `collectors/ttc` 拷贝过去，并设置 `TTC_URL`（`http://host.docker.internal:47800`，
或使用 `ssh -R 47800:127.0.0.1:47800`）和 `TTC_ORIGIN`。

## 增强显示（实验性）

设置 ▸ 通用 ▸ **增强显示**会显示更多正在发生的事：

- 正在使用的工具：触控栏显示动作（“✻ Editing…”、“Running”）；轻点它可以在几秒内只显示对象
  （“TouchBarController.swift”、“npm test”）。桌面窗口两者都显示（“正在编辑 Store.swift”）。
- 子代理（“+2 个代理”）、来自 Claude 待办列表或 Codex 计划的任务进度（“3/7 项任务”）、
  “Compacting…”，以及上一轮用了多久（“Cooked 用时 2m 10s”）。
- 触控栏空间不够时，会先省略重置时间。

它需要更多钩子（工具调用、子代理、压缩），所以开启后请**重新安装钩子**（远程机器请重新“设置”），
并在 Codex 中再批准一次。只会发送工具名和一个简短的对象：不含路径的文件名、命令的前一两个词、网站主机名；
任务列表只发送数量。

## 权限确认

当 Claude Code 或 Codex 请求权限（Bash 命令、文件编辑、Claude 的计划批准）时，触控栏会显示该请求：

```
[拒绝]  ⚠ 💻 Claude · 本机  运行： git push --force origin main        [终端] [允许]
[继续规划]  ⚠ 💻 Claude · 本机  计划： Add OAuth login              [终端] [批准]
```

- 按钮出现后的 0.7 秒内不响应轻点，避免误触数字键附近的触控栏时直接作答。
- 很长的命令会自动滚动（到末尾再回来），也可以滑动查看；请求来源和按钮保持不动。
- 轻点**终端**、20 秒内未作答（`TTC_ASK_TIMEOUT`）或应用未运行时：工具会照常显示自己的确认提示。
  多个请求会依次排队。
- 它使用两个工具都有的 `PermissionRequest` 钩子（包含在拷贝的配置片段中），该钩子在工具自己的提示之前
  运行。等待期间，终端会显示“Waiting for Touch Bar…”。
- 请求中会带上要批准的命令或文件路径，以便在触控栏上显示。不会保存任何内容。

## 权限模式

每个页面会在会话名称后显示其权限模式（`default`、`edits`、`plan`、`auto`；`bypass` 和 `don't ask`
显示为红色），取自最近一次钩子的上报，因此会在下一次提问或工具调用时更新。它仅用于显示。

**权限切换（实验性，默认关闭）。** 在“设置 ▸ 权限”中开启（`~/.touchtocode/config.json` 里的
`"permissionSwitch": true`）后，模式标签会变成 `⇧⇥ plan` 按钮，向该会话的终端发送 Shift+Tab，
效果和你自己按下一样：

- Claude Code 会轮换权限模式；Codex 只会在 Default 和 Plan 之间切换。Codex 的权限级别
  （Read Only / Default / Full Access）仍然在它的 `/permissions` 菜单中设置。
- 只有当会话在本机运行（不是 Docker 或 SSH）、其终端是最前面的应用，并且是本机上该工具唯一的会话时，
  它才是按钮；否则仅用于显示。
- 第一次轻点时会请求 macOS 的辅助功能权限（发送按键需要）。
- 在钩子上报新的模式之前（最多 10 秒），标签显示 `…`。

如果你启动 Claude 时允许了 `bypass`，Claude 的轮换中可能会包含它；请留意标签。

## Claude 缓存倒计时

Claude 的一轮对话结束后，它的页面会显示 Claude 的提示缓存还能保留多久：`缓存 58m`，最后 5 分钟显示为
琥珀色，过期后显示 `缓存已过期`。在缓存有效期内继续对话更便宜也更快。Claude 重新开始工作时会重置。
时长在“设置 ▸ 通用”中设置（`claudeCacheMinutes`）：60 分钟（默认，Claude 账户）、5 分钟（API 密钥）、
自定义或关闭。

## Claude 动词

Claude 页面在工作时显示一个动词（`✻ Clauding…`），需要你处理时显示 `✻ 询问中…`，空闲时显示该动词的
过去式（`✻ Clauded`）。动词的来源依次为：

1. `~/.claude/settings.json` 中 Claude Code 自己的 `spinnerVerbs`（如果设置了）。
2. 否则使用在“设置 ▸ 通用”中设置的 TouchToCode 自己的动词（追加到内置动词之后，或替换它们）。
3. 否则使用内置动词：Clauding、Working、Cooking。

在设置中修改的动词会立即生效；修改 `~/.claude/settings.json` 后需要重新启动应用。

## 语言

应用跟随 macOS 的语言，目前支持英文和简体中文。也可以在“设置 ▸ 通用 ▸ 语言”中指定，不受 macOS 影响，
重新启动后生效。与各工具终端一致的用词会保留原文：Claude 的动词（`Clauding…`）、Codex 的 `Working`，
以及权限模式名称。翻译位于 `packaging/Localization/<语言>.lproj/Localizable.strings`；有一个测试会检查
应用中的每一条文字都有中文翻译。

## 隐私

采集器只发送白名单中的字段：运行环境名称、钩子事件名称、会话 ID、工作目录、模型，以及工具自己的用量
JSON（开启增强显示时，还有工具名、简短对象、子代理 ID 和任务数量）。它从不发送提示词、工具输出、完整命令，
或账户邮箱、令牌等环境变量。权限请求会把工具的输入（要批准的命令或文件）发给应用以便显示，不会保存任何内容。应用默认只在 `127.0.0.1` 上监听。
