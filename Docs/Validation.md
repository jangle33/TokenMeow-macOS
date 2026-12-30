# 测试与构建检查

先按[构建与测试](../README.md#构建与测试)准备工具链和 Zstandard。在项目根目录运行以下命令。测试使用 Swift Testing、临时目录和合成的用量记录。运行原生界面测试需要可使用 AppKit 的 macOS 图形会话。

## 按需运行

| 目的 | 命令 |
| --- | --- |
| 单次运行默认配置 | `swift test --disable-automatic-resolution` |
| 检查模型名称过滤、旧缓存与只读数据库快照 | `swift test --disable-automatic-resolution -c release --filter PrivacyAndSnapshotTests` |
| 检查小时分组与夏令时边界 | `swift test --disable-automatic-resolution --filter HourlyTests` |
| 检查提醒提交前的权限变化 | `swift test --disable-automatic-resolution --filter ReminderDeliveryTests` |

需要核对测试运行是否完整时，执行 `./Scripts/test.sh`。脚本在 Debug 和 Release 下分别运行默认和串行测试，用系统的 `xmllint`、`xsltproc` 检查 xUnit 报告，并与同一构建的测试清单逐条比对。四组均应显示 `verified` 且脚本退出码为 0。`./Scripts/test-gate.sh` 单独检查报告校验逻辑，它使用模拟测试命令。

## 核对应用包

运行 `./Scripts/build-app.sh` 后，可在不启动应用的情况下检查版本、目标架构、动态依赖和本机签名。

```sh
app=Build/TokenMeow.app
exe="$app/Contents/MacOS/TokenMeow"
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
file "$exe"
otool -L "$exe"
codesign --verify --deep --strict "$app"
cmp LICENSE "$app/Contents/Resources/LICENSE"
cmp Docs/Zstandard-LICENSE.txt "$app/Contents/Resources/Zstandard-LICENSE.txt"
```

动态依赖应来自系统目录，Zstandard 静态链接。本机签名校验只检查生成的应用包，不表示经过 Apple 公证。实际通知横幅、专注模式和登录项审批由系统控制，模拟测试不覆盖这些系统界面。

## 核对安装包

按[制作安装包](../README.md#制作安装包)生成 DMG。脚本从 `Scripts/Info.plist` 读取版本，检查 arm64 架构、应用元数据、签名、插画与两份许可。它会运行 `hdiutil verify`，只读挂载压缩映像，核对 Finder 布局和 `/Applications` 链接，再将应用复制到临时目录逐文件比对并复验签名。整个过程不启动应用，也不向系统的「应用程序」目录写入文件。

可以在同一个终端复核该版本的摘要和映像。

```sh
(
    cd "$work/output" || exit 1
    shasum -a 256 -c TokenMeow-1.0.0-macOS-arm64.dmg.sha256 &&
    hdiutil verify TokenMeow-1.0.0-macOS-arm64.dmg
)
```

预期应用版本为 1.0.0，构建号为 9，最低系统版本为 macOS 15.0。安装包使用本机临时签名的应用。签名完整性和系统是否允许启动是两项不同的检查，首次打开请参阅[操作说明](../README.md#首次打开)。
