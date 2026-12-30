# Token喵 · TokenMeow

[**下载 v1.0.0 安装包 · GitHub Releases**](https://github.com/jangle33/TokenMeow-macOS/releases)　**macOS 15 或更新版本 · Apple Silicon（M 系列芯片）**

Token喵在菜单栏汇总这台 Mac 上 Codex 和 Claude Code 的 Token 用量。点一下猫头，就能看到今天用了多少、哪个时段最忙，以及各模型的用量占比。

## 下载安装

1. 在本项目 [GitHub Releases](https://github.com/jangle33/TokenMeow-macOS/releases) 的 **v1.0.0** 下展开 **Assets**，下载 `TokenMeow-1.0.0-macOS-arm64.dmg` 和同名校验文件 `TokenMeow-1.0.0-macOS-arm64.dmg.sha256`。安装包无需编译，无需安装 Xcode、Homebrew 或其他运行库。Intel Mac 不适用。
2. 按下方[校验下载文件](#校验下载文件)的说明核对安装包。升级前，先点菜单栏猫头，再从齿轮菜单选择「退出 Token喵」。如需保留旧版，请先另存旧应用。
3. 双击 DMG，把左侧的 `TokenMeow.app` 拖到右侧「应用程序」文件夹。升级时确认替换旧版。等复制完成后，推出磁盘映像。

## 首次打开

v1.0.0（构建 9）使用本机临时签名（ad hoc），没有 Developer ID 签名，未经 Apple 公证。macOS 可能会阻止首次启动。

1. 确认安装包来自本项目 GitHub Releases、校验相符且你信任来源后，在「应用程序」中双击 TokenMeow。正常打开后，在屏幕顶部的菜单栏找猫咪，应用没有 Dock 图标。
2. 如果仅提示无法验证开发者或应用未经公证，先关闭提示。打开苹果菜单 →「系统设置」→「隐私与安全性」（部分系统叫「隐私与安全」），向下滚动到「安全性」。
3. 找到 TokenMeow 对应的提示，点「仍要打开」，再确认「打开」。部分版本先显示「打开」，再要求确认。按系统提示使用本机身份验证。

按钮通常在尝试打开后一小时内可用。没看到时，重新尝试启动一次，再回到设置查看。受管理的 Mac 请联系管理员。

**如果校验不符，或系统提示应用已损坏、包含恶意软件或将损坏电脑，请停止操作，不要强行打开。**

Apple 官方说明见[在 Mac 上安全地打开 App](https://support.apple.com/zh-cn/102445)和[打开来自未知开发者的 Mac App](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

## 校验下载文件

将 DMG 和校验文件放在同一个文件夹。若都保存在默认的「下载」文件夹，打开「终端」运行以下命令。

```sh
cd ~/Downloads
shasum -a 256 -c TokenMeow-1.0.0-macOS-arm64.dmg.sha256
```

看到 `TokenMeow-1.0.0-macOS-arm64.dmg: OK` 表示文件与发布的摘要一致。校验失败请停止安装。摘要只用于核对文件完整性，不能证明软件安全。

## 功能

- **今日用量**　按小时查看高峰，点选某一小时查看模型构成。记录可比时，还能看到昨天同一时刻的用量变化。
- **近 7 天与近 30 天**　按本地日历绘制每日趋势，两个周期都包含今天。点选日期查看当天的模型占比，展开模型可核对新输入、缓存读写和输出。无法可靠拆分的部分单列。
- **菜单栏与提醒**　可切换为只显示猫咪，也可以关闭动效。每日提醒默认关闭。设置阈值后，已核实的用量达标时猫咪会举牌。符合条件的新增用量跨过阈值时，每天最多尝试发送一次系统通知。首次读取和历史回填不补发通知。

## 构建与测试

自行编译时，请下载并解压此版本的源码，或将仓库克隆到新目录。以下命令都在包含 `Package.swift` 的项目根目录执行。

| 需要 | 说明 |
| --- | --- |
| macOS 15.0 或更新版本 | 构建脚本生成适用于本机架构的应用。已在 Apple Silicon 上验证构建，未验证 Intel Mac。 |
| Swift 6 工具链 | 安装包含 Swift 6、SwiftPM 和 macOS 15 或更新 SDK 的 Xcode Command Line Tools 或 Xcode。可用 `swift --version` 和 `xcrun --sdk macosx --show-sdk-version` 检查。 |
| Zstandard | 需要 `include/zstd.h` 和 `lib/libzstd.a`，静态库应与本机架构及部署目标兼容。SQLite 使用系统库。 |

### 生成应用

使用 Homebrew 时，如果还没有安装 Zstandard，先运行 `brew install zstd`。在同一个终端中设置安装目录并构建。

```sh
export ZSTD_PREFIX="$(brew --prefix zstd)"
./Scripts/build-app.sh
codesign --verify --deep --strict Build/TokenMeow.app
```

如果使用其他方式安装 Zstandard，把第一行的值换为包含 `include` 和 `lib` 的安装目录。构建脚本会替换当前源码目录下已有的 `Build/TokenMeow.app`，使用本机临时签名（ad hoc）。此版本不提供经过 Apple 公证的安装包。

### 启动

先从齿轮菜单退出已运行的旧版本。双击 `Build/TokenMeow.app`，或运行下面的命令。请保留整个应用包，单独运行 SwiftPM 可执行文件会缺少插画资源。

```sh
open Build/TokenMeow.app
```

应用只在菜单栏显示，没有 Dock 图标。首次扫描可能较慢，之后约每分钟刷新。点击面板左下角查看来源覆盖情况，右下角可手动刷新或打开设置。按 Esc 收起面板。

### 制作安装包

只有重新打包时才需要 Python 3.9 或更新版本及下方两个 Python 包。它们负责磁盘映像的 Finder 布局，不随应用分发。请在 Apple Silicon Mac 上设置好上面的 `ZSTD_PREFIX`，再运行以下命令。

```sh
work="$(mktemp -d)"
python3 -m venv "$work/venv"
"$work/venv/bin/python" -m pip install ds-store==1.3.1 mac-alias==2.2.2
"$work/venv/bin/python" Scripts/build-dmg.py "$work/output"
```

脚本重新构建应用，生成只读压缩 DMG，挂载并核对复制后的应用、签名和许可。在 `$work/output` 中可找到 DMG 和对应的 `.dmg.sha256` 文件。已有同名文件时，脚本会停止。

### 运行测试

```sh
swift test --disable-automatic-resolution
```

测试使用模拟事件和临时文件，无需提供个人日志。需要单独测试采集器或核对完整测试报告时，请看[测试说明](Docs/Validation.md)。

## 数据来源、权限与限制

| 本机来源 | 读取范围 |
| --- | --- |
| Codex | 默认从 `~/.codex` 读取 `sessions`、`archived_sessions` 中的 JSONL 和压缩 JSONL，以及线程和轮次索引。 |
| Claude Code | 默认读取 `~/.claude/projects` 中的会话和子代理记录。 |
| Orca（可选） | 从 `~/Library/Application Support/orca` 读取会话、派工和登记信息，只补充归属，不增加用量。 |

如果应用进程收到了绝对路径形式的 `CODEX_HOME` 或 `CLAUDE_CONFIG_DIR`，会用它替代相应的默认根目录。从 Finder 启动时，应用可能拿不到终端里的环境变量。

- **本机处理**　应用不需要 API 密钥，不上传日志。它会解析可能包含对话的本地文件，使用只读连接查询来源数据库。SQLite 读取活动数据库时可能更新共享内存中的读状态。
- **缓存与偏好**　用量缓存位于 `~/Library/Application Support/TokenMeow/Usage-v1`，包含时间、模型、计数、散列标识和读取进度等，不保存对话正文。缓存随历史增长，源文件移除后可能仍有历史数据。退出应用后可移除该专用缓存以重新读取，已从来源删除的记录可能无法恢复。显示设置、提醒阈值和提醒记录另存在本机偏好中。
- **可选权限**　开启提醒时可申请通知权限。拒绝后仍可在应用内查看举牌提醒。系统通知设置和专注模式可能影响横幅显示。登录时启动只在手动设置后更改，可能需要系统批准，也可能受应用位置和签名影响。应用不要求辅助功能或录屏权限。
- **统计边界**　只统计本机能读取或已缓存的记录，不代表账号所有设备的用量或服务商账单。来源缺失、格式变化、权限不足和未完成的会话会影响结果。没有记录不能推断用量为零。关注面板中的暂计、仅缓存和来源缺失提示。

更多细节见[菜单栏操作](Docs/MenuBar.md)、[采集与缓存](Docs/Collection.md)和[统计方法](Docs/Statistics.md)。反馈问题时请用模拟数据复现，避免提交原始会话、缓存、凭据或含个人用量的截图。

## 许可与来源

本项目的自有作品采用 [MIT 许可证](LICENSE)。橘猫插画和图标原画由生成式图像工具辅助制作，原始 PNG 保留内容来源信息。界面使用 macOS 系统字体。

应用静态链接 Zstandard。其版权和 BSD 许可见 [Zstandard 许可原文](Docs/Zstandard-LICENSE.txt)，构建脚本会将两份许可复制到应用资源目录。分发时请保留适用的版权和许可声明。
