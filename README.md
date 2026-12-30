# Token喵 · TokenMeow

Token喵是一款原生 macOS 菜单栏应用。它从这台 Mac 上的 Codex 和 Claude Code 会话记录统计 Token 用量。点开猫头，就能看到今天用了多少、哪个时段最忙，以及各模型的用量占比。

## v0.3.0 能看什么

- **今日用量**　按小时查看高峰，点选某一小时查看模型构成。记录可比时，还能看到昨天同一时刻的用量变化。
- **近 7 天与近 30 天**　按本地日历绘制每日趋势，两个周期都包含今天。点选日期查看当天的模型占比，展开模型可核对新输入、缓存读写和输出。无法可靠拆分的部分单列。
- **菜单栏与提醒**　可切换为只显示猫咪，也可以关闭动效。每日提醒默认关闭。设置阈值后，已核实的用量达标时猫咪会举牌。符合条件的新增用量跨过阈值时，每天最多尝试发送一次系统通知。首次读取和历史回填不补发通知。

## 构建与测试

本项目通过 GitHub 发布源码。下载并解压此版本的源码，或将仓库克隆到新目录。以下命令都在包含 `Package.swift` 的项目根目录执行。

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

应用静态链接 Zstandard。其版权和 BSD 许可见 [Zstandard 许可原文](Docs/Zstandard-LICENSE.txt)，构建脚本会将该文件复制到应用资源目录。分发时请保留适用的版权和许可声明。
