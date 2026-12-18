<img src="Resources/modaBar.png" width="104" alt="modaBar 应用图标">

# modaBar

modaBar 是一款面向 Apple 芯片 Mac 的菜单栏管理器，使用 Swift、AppKit 和 SwiftUI 构建。它按屏幕选择展开方式，外接显示器默认在原位展开，刘海屏默认在摄像头下方打开可搜索的图标面板。

[下载最新版](https://github.com/ModaInnovation/modabar/releases/latest) · [构建记录](https://github.com/ModaInnovation/modabar/actions/workflows/macos.yml)

## 安装和使用

需要 macOS 15 或更新版本。打开 DMG，将 modaBar 拖入「应用程序」再启动。当前版本使用项目自签名证书，尚未通过 Apple 公证。正在使用 iBar Pro 时，退出它即可让 modaBar 接管菜单栏。

- 在「设置 → 菜单栏」中点「整理图标」，按住 ⌘ 将系统菜单栏里的图标拖到竖线左侧收纳，或拖到箭头右侧常驻。点「完成」结束整理并收起图标。
- 点击箭头或按 ⌃⌥B 展开或收起图标，右键点箭头打开菜单。默认 15 秒自动收起，支持悬停展开和自定义快捷键。
- 按 ⌃⌥F 或按住 ⌥ 点箭头打开图标面板。首次搜索会按系统版本显示授权指引，也可以点「先用基础收纳」原位展开。自动模式会在完整授权后启用刘海屏图标面板。
- 在「设置 → 显示器」中为每块屏幕选择展开方式。快捷键跟随指针所在屏幕。各屏共用图标顺序和收起状态。

## 图标搜索权限

在「设置 → 显示器」查看授权范围。基础收纳可直接使用。完整授权允许 modaBar 控制整台 Mac 和所有 App，用于读取各个 App 的菜单栏图标并打开选中的菜单。新安装的 App 通常也在授权范围内。

- macOS 27.3 及以上，在「隐私与安全 → 系统与 App 保护覆盖」点「＋」，选择「应用程序」中的 modaBar。若决定授予完整权限，选择「覆盖系统保护」，阅读并确认各项内容，再点「允许系统与 App 保护覆盖」并完成身份验证。
- 选择特定 App 时，面板仅显示系统允许读取的项目。需要切换到完整授权时，可先移除原来的 modaBar 条目，再重新添加。详见 [Apple 的权限说明](https://support.apple.com/zh-cn/149699)。
- macOS 27.0 至 27.2 在「设备控制和数据访问」中开启，较早系统在「辅助功能」中开启。

从搜索面板进入授权时，保留指引窗口，完成后会在原屏幕恢复搜索。若系统要求重启应用，请重新打开 modaBar。

## 软件更新

从 0.1.1 开始，modaBar 默认每天通过 Sparkle 检测更新。右键点菜单栏箭头选择「检测更新」，或打开「设置 → 更新」。选择「安装并重启」后，应用会下载更新、校验签名并完成安装。使用 0.1.0 的用户需先手动安装一次新版。

## 本机构建

在 Apple 芯片 Mac 上安装带 macOS 26 SDK 的 Xcode 26.3 或更新的开发工具，在仓库根目录执行以下命令。首次运行会下载 Sparkle 2.11.0 并校验 SHA-256。

```bash
bash Tests/run.sh
./setup-signing.sh
./build.sh
```

`setup-signing.sh` 创建专用自签名身份，后续构建直接运行 `./build.sh`。签名材料默认存放在 `~/agent-output/secrets/modaBar/build`，应用和安装包默认写入 `~/agent-output/apps/modaBar`。可通过 `MODABAR_SIGNING_DIR` 和 `MODABAR_OUTPUT_DIR` 覆盖这些位置。使用已有签名身份时设置 `MODABAR_SIGN_IDENTITY`。

## 发布

推送分支或提交 PR 时，GitHub Actions 并行编译和运行测试，再使用临时证书及更新密钥验证 DMG、清单签名和版本递增。主分支通过验证的编译产物保留 7 天。手动运行工作流可演练打包。

检查主分支通过后，在对应提交上推送递增的 `v主版本.次版本.修订号` 标签。发布工作流核对标签和主分支历史，只复用同一仓库、同一提交、已通过主分支检查且摘要匹配的产物。缓存缺失时会重新测试和编译。

首次发布的版本取自 `Resources/Info.plist`，后续版本取自标签，构建号由上一份已验签清单递增。工作流用项目证书签名应用，用独立的 Ed25519 密钥签署安装包与 `appcast.xml`，并在核对 GitHub 草稿中的文件摘要后公开版本。

`macos-release` 环境限定版本标签，使用 `MODABAR_KEYCHAIN_BASE64`、`MODABAR_KEYCHAIN_PASSWORD` 和 `SPARKLE_PRIVATE_KEY` 三个环境密钥。独立发行时需在应用中配置自己的更新源和公钥，同时调整工作流中的仓库 ID 与发布测试中的下载地址。

## 许可证

[Apache License 2.0](LICENSE)
