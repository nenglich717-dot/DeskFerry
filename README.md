# 屏渡 · DeskFerry

![屏渡演示：轻点 iPad 上的「连接 Mac」，Mac 启动随航，桌面出现在 iPad 上。Tap the shortcut on iPad to bring up your Mac desktop.](docs/workflow.svg)

在 iPad 上轻点「连接 Mac」，用随航显示附近 Mac 的桌面。没有鼠标和键盘时，从画面侧边展开触控板和中英文键盘。需要语音时，打开 Apple Watch 上的「屏渡麦克风」，等它连上 Mac，再点「开始」。

Use your iPad as a Mac display, type and click from a floating panel, and send your voice from Apple Watch over Bluetooth. The microphone is a developer preview. It stays off until you tap Start on the watch.

[用 AI 安装](#用-ai-安装) · [只装随航](#只装随航) · [触控键盘](TouchPanel/README.md) · [手表麦克风](WatchMic/README.md) · [排查问题](#排查问题) · [个人非商业使用许可](LICENSE)

**v1.2.1 · 手表麦克风补丁**　改善放下手腕后反复断连和重连后断声的问题。已经安装上一版的用户只需[一起更新手表 App 和 Mac 麦克风接收器](WatchMic/README.md#更新已有的麦克风)。原声卡、随航和触控无需重装。

**Upgrading the microphone?** Update the watch app and the Mac receiver together. Keep the installed audio driver, its original sender key and the existing pairing. [Upgrade with AI](#upgrade-with-ai).

## v1.2.1 有哪些功能

| 使用顺序 | 在哪里操作 | 安装内容 |
| --- | --- | --- |
| 1 · 看画面 | iPad 主屏轻点快捷指令，连接已登录解锁的 Mac。支持无线、USB 优先和无实体屏模式。 | [随航接收端和快捷指令](#配对一次) |
| 2 · 操作桌面 | 轻点任一侧细线，展开触控板或键盘。点「中/英」切输入法，拖动四角调大小。本次连接内收起再打开仍保留尺寸。 | [随航触控 1.2](TouchPanel/README.md) |
| 3 · 说话 | 手表点「开始」，在 Mac 上打开听写或通话功能。用完在手表点「结束」。 | [手表 App、Mac 蓝牙接收器和独立输入声卡](WatchMic/README.md) · 开发者预览 |

三项可以一起用。只要显示画面时装第一项即可。已有随航配对可以沿用。图中演示第一项，日常使用无需运行 AI。

**连屏不会打开手表 App。** Mac 上的麦克风接收器可以登录后自动待命。打开已配对的手表 App 后，它会自动连接 Mac，等待你亲手开麦。面板的「语音快捷键」只发右 Control，按你的输入法设置启动听写。它不能代替手表的「开始」和「结束」。

## 用 AI 安装

已有麦克风的用户请复制下面的升级提示词。首次部署请跳到[整套安装](#整套安装)。

### 只升级麦克风

```text
请在独立目录检出 https://github.com/nenglich717-dot/DeskFerry 的 v1.2.1 标签。
先读 WatchMic/README.md 的「更新已有的麦克风」和相关脚本，核对已安装版本并备份。
只更新手表 App 到构建 11 和 Mac 麦克风接收器到构建 8。用我的原签名团队和应用标识。
先通过三项离线检查。确认原接收器旁的 identity 可用，保留它和钥匙串配对。
先等我结束通话、关闭手表麦克风并同意短暂停机，再切换程序。
不重装驱动，不覆盖密钥、登录项或随航配置，不上传签名、配对信息或日志。
先验证两端版本和 30 包无声测试。经我同意并由我点开始后，再验证放腕收音和结束后静音。
说明实测结果、尚未验证的场景和如何退回原版。
```

### Upgrade with AI

```text
Check out tag v1.2.1 of https://github.com/nenglich717-dot/DeskFerry in a new folder.
Read the upgrade guide in WatchMic/README.md and the build scripts. Back up the
existing setup and run the three offline checks. Update only the watch app to
build 11 and the Mac microphone receiver to build 8. Reuse my signing team and
bundle identifiers. Keep the original identity folder beside the installed
receiver, the driver, login job, pairing and Sidecar setup. Stop if the original
sender key is missing. Never share credentials, local files or logs.
Wait for me to finish calls, stop capture and approve downtime before switching.
Check both builds and the 30-packet silent test. Wait for me to tap Start before
testing with my wrist down. Verify Stop, report limitations and explain rollback.
```

### 整套安装

在 Mac 上打开可以访问终端和本地文件的编程助手，复制下面整段。先准备好实体屏、iPad 和手表。没有手表时可跳过语音。AI 能协助检查、构建和排错，系统授权、签名账户、核对配对码和是否开麦由你掌握。

```text
请按我的设备部署「屏渡 · DeskFerry」v1.2.1，依次完成 iPad 随航、触控键盘和手表麦克风。
源码 https://github.com/nenglich717-dot/DeskFerry ，检出 v1.2.1 标签。使用独立目录。
先读 README.md、TouchPanel/README.md、WatchMic/README.md 及要执行的脚本。
只输出脱敏结论。不要上传文件，不要向我索取密码、私钥、验证码、配对码或完整日志。
检查硬件和系统、Xcode 与 watchOS SDK、本机 Apple Development 身份是否可用。
发现已运行的组件，先核对版本和备份。复用现有配对，不覆盖或重启在用程序。
先告诉我哪些模块可用。缺少某个设备只跳过对应模块。

1. 先运行 swift test，按首页「只装随航」完成探测和配对。
   已经能用的连接保持不动。首次部署时让我在 iPad 上点快捷指令确认出现桌面。
2. 阅读触控说明，运行 ./TouchPanel/build.sh test。经我同意后在本机签名安装并指导授权。
   在空白文档验证点击、中英切换、四角缩放、收起再打开。不要操作我正在编辑的内容。
3. 按 WatchMic/README.md 先完成三项离线检查。使用我自己的 Xcode Team 与唯一的手表
   Bundle ID。不要使用作者的证书或把本地配置提交到 Git。告诉我描述文件何时到期。
   解释声卡安装、默认输入临时切换和后台待命的影响。安装驱动、重启或添加登录项前
   分别等我确认。不要关闭系统安全保护。首次安装才用新密钥配套部署。已有麦克风请按升级指南保留原密钥。
4. 两端配对码只在设备上核对。先做 30 包无声测试。等我主动按「开始」再测试真实输入。
   逐项报告桌面、触控、蓝牙、声卡、目标应用实际收音、结束后恢复及未验证项。
   给出本机的回退步骤。不要把编译成功或设备可见当作完成。
```

<details>
<summary><strong>Install the full setup with AI · English prompt</strong></summary>

```text
Help me set up DeskFerry v1.2.1 from https://github.com/nenglich717-dot/DeskFerry
on my Mac. Check out tag v1.2.1 in a separate folder. Read README.md,
TouchPanel/README.md, WatchMic/README.md and the relevant scripts first.
Keep device IDs, names, keys, codes, logs and addresses on the device. Never
ask for passwords or upload my build. Back up existing components and skip
anything already working. Tell me which parts my devices support.

1. Run swift test. Use the display-only instructions below for Sidecar.
   Confirm I can see the Mac desktop on my iPad before adding controls.
2. Run ./TouchPanel/build.sh test. Ask before installing the locally signed
   panel or requesting control permissions. Verify clicks, Chinese/English
   input and resizing in a blank document.
3. Run the three offline checks in WatchMic/README.md. Use my own Xcode
   team and a unique watch bundle ID. Explain profile expiry. For a first install, build the
   receiver and driver together using fresh local keys. Keep existing keys on upgrades. Ask separately before
   driver installation, restarting, changing permissions or adding a login job.
   Leave system security protections in place.
4. Let me compare pairing codes on the devices. Verify the silent 30-packet
   test first. Wait for me to start the watch microphone. Check actual input
   in my chosen app and restoration after Stop. Report untested steps and
   rollback instructions. Never assume a successful build proves live audio.
```

</details>

## 只装随航

在 **Mac** 上打开能访问本机文件、运行终端命令的编程助手，例如 Codex。点下方代码框右上角的复制按钮，把整段提示词发给它。无需提前下载源码。

请先接好实体显示器，解锁 iPad。AI 负责下载、编译和检查，你在设备上创建快捷指令、完成配对和系统确认，最后看一眼 iPad 是否显示 Mac 桌面。

**隐私提醒**　检查结果可能含设备名、地址和指纹。若 AI 工具会把终端输出发到云端，请让它先在本机过滤输出，或按[手动步骤](#配对一次)操作。不要把密码、私钥或验证码发给 AI。

```text
请帮我在这台 Mac 上首次安装「屏渡 · DeskFerry」。
我想从 iPad 主屏一键连接 Mac 随航。
项目地址 https://github.com/nenglich717-dot/DeskFerry ，请检出 v1.2.1 标签。

请在本机过滤终端输出，不把设备名、地址、密钥或完整日志传到聊天。
1. 获取完整源码，核对已有目录的来源，保留本地修改。阅读 README 和安装脚本。
   检查 Xcode、Swift、Python 3、系统随航和网络条件。
   若已有接收端、配对或随航连接，先告知我，不重装、不断开、不换密钥。
2. 在项目根目录运行 ./script/build_and_run.sh --verify。
   确认能发现目标 iPad，找不到或遇到同名设备时先排查。
   带我在本机确认 Mac 的局域网地址和账户短名。
   在 iPad「快捷指令」中指导我添加「通过 SSH 运行脚本」。
   端口 49272，认证选 Ed25519 密钥，脚本只写 connect。
3. 指导我只把公钥存到 Mac 的 local/ipad.pub。
   不要读取剪贴板、私钥或索取密码。说明受限局域网接收端和登录项的作用。
   等我确认设备和安装后，把下方占位名替换为实际设备名，依次执行
   python3 script/install.py '我的 iPad' local/ipad.pub
   ./script/check.sh
   不要开启系统远程登录，不要开放公网端口，也不要额外安装触控面板或手表麦克风。
4. 带我核对接收端主机指纹，再在 iPad 运行指令并添加到主屏幕。
   分开报告本机检查和 iPad 实际连接结果。等我确认看到桌面才算连通。
   若没有画面，请帮我排查。
```

<details>
<summary><strong>Install with an AI coding assistant · English prompt</strong></summary>

Open a coding assistant such as Codex on your Mac with local file and terminal access. Keep a physical display connected during setup. Copy the entire prompt below. Enter passwords and verification codes only on your devices.

```text
Help me set up DeskFerry on this Mac for the first time so I can start Sidecar
from my iPad.
Project https://github.com/nenglich717-dot/DeskFerry (tag v1.2.1)

Filter terminal output locally before sharing it in chat.
1. Get the full source. Check any existing checkout and preserve local edits.
   Read the README and installation scripts. Check Xcode, Swift, Python 3,
   Sidecar compatibility and the local network. If a receiver, pairing or active
   session already exists, report it and stop before making changes.
2. Run ./script/build_and_run.sh --verify in the project root. Confirm the
   intended iPad is uniquely discoverable. Help me find the Mac’s LAN address
   and short username locally. Guide me through creating a Run Script over SSH
   shortcut on iPad with port 49272, an Ed25519 key and only connect as the
   script.
3. Guide me to save only the public key to local/ipad.pub on my Mac. Do not read
   my clipboard or private keys or ask for passwords. Explain the restricted LAN
   listener and login agent. After I confirm the target and installation, use
   the actual device name in place of 'My iPad' and run both commands below.
   python3 script/install.py 'My iPad' local/ipad.pub
   ./script/check.sh
   Leave system Remote Login, public port forwarding and the optional touch
   panel and watch microphone alone.
4. Help me check the receiver’s host fingerprint locally, run the shortcut on
   iPad, confirm that the desktop appears and add the shortcut to the Home
   Screen. Distinguish local checks from a working iPad connection. If there is
   no picture, troubleshoot before declaring success. Keep device details and
   raw logs local.
```

</details>

若你使用的工具只能聊天，可以直接按下面的手动步骤操作。需要触控板和键盘时，先验证随航画面，再单独安装[随航触控](TouchPanel/README.md)。

## 连接方式

| 你在做什么 | 屏渡怎么处理 |
| --- | --- |
| 在家里无线连接 | iPad 通过局域网请求 Mac 启动 Apple 随航。 |
| 用 USB 数据线直连 Mac | 同一个快捷指令。新建会话时，Mac 检测到 USB 上的 iPad 会优先请求有线传输。 |
| Mac 没接实体显示器 | 按需创建临时虚拟屏并尝试镜像到 iPad。会话结束后释放。 |
| 手边没有键盘、鼠标 | 可选装 Mac 端触控面板，在随航画面上展开触控板、左右键和可缩放的中英文键盘。 |

**先分清两条连接。** 快捷指令始终通过局域网给 Mac 发送指令。屏幕画面由系统随航传输，可以走 Wi‑Fi 或 USB。插普通充电头时仍然可以无线连接。用数据线直连 Mac 也要让快捷指令能访问 Mac 的局域网地址。

## 使用前确认

- 两台设备先能正常使用 [Apple 随航](https://support.apple.com/zh-cn/102597)。使用同一开启双重认证的 Apple 账户。无线时两台设备靠近，打开 Wi‑Fi、蓝牙和接力。有线时使用可传数据的线，让 iPad 信任这台 Mac。
- Mac 已登录并解锁，iPad 已解锁。**首次配对、升级和排错请保留可用的实体显示器**。重启后的登录、磁盘解锁仍需本人完成。
- 使用可信局域网。Mac 端只考虑 `en0`、`en1` 上符合条件的本地 IPv4 地址。iPad 需能访问对应的同一子网，访客网络的设备隔离可能阻止连接。请勿对公网开放端口。
- Mac 需要 Xcode、Swift 5.9 或更新版本和 Python 3。脚本默认使用 `/Applications/Xcode.app`，其他安装位置可设置 `DEVELOPER_DIR`。使用个人账户和标准的 `/Users/账户短名` 主目录，无需 `sudo`。
- 核心包以 macOS 14 为最低编译目标。它依赖非公开的 SidecarCore 和虚拟显示器接口，以及系统自带的 OpenSSH。不同系统版本可能不兼容，请先做下面的探测。可选触控面板另需 macOS 27 及本机签名身份。

## 配对一次

### 1. 在 Mac 上确认能找到 iPad

```bash
git clone --branch v1.2.1 https://github.com/nenglich717-dot/DeskFerry.git
cd DeskFerry
./script/build_and_run.sh --verify
id -un
ipconfig getifaddr en0
ipconfig getifaddr en1
```

也可以下载仓库 ZIP，解压后在项目根目录从第三行开始。`--verify` 只编译和查询状态，不建立随航会话。记下输出中的「可发现设备」名称、账户短名和 iPad 可以访问的 Mac 地址。某个接口没有地址时用另一个。若找不到设备或没有可用地址，先处理网络或系统随航问题。

### 2. 在 iPad 上创建「连接 Mac」

打开「快捷指令」，新建快捷指令，添加「通过 SSH 运行脚本」。不同系统版本的名称略有差异。

| 字段 | 填写内容 |
| --- | --- |
| 主机 | 第一步查到的 Mac 局域网 IPv4 地址 |
| 端口 | `49272` |
| 用户 | `id -un` 输出的 Mac 账户短名 |
| 认证 | SSH 密钥。为此操作生成 Ed25519 密钥 |
| 脚本 | 只写一行 `connect` |

从密钥详情复制或分享**公钥**到 Mac。只需要以 `ssh-ed25519` 开头的一行，私钥留在快捷指令里。此时先不要运行。

若系统禁用了脚本，先阅读 [Apple 对快捷指令脚本的说明](https://support.apple.com/zh-hans/guide/shortcuts/apdfeb05586f/10.0/ios/27)。如决定启用，可在「设置 → App → 快捷指令 → 高级」找到「允许运行脚本」。这个开关也影响其他快捷指令，请只运行自己信任的内容。

### 3. 在 Mac 上安装接收端

在项目根目录创建 `local` 文件夹。确认 Mac 剪贴板里只有刚才的**公钥**后运行下列命令。若公钥已保存为文件，可直接放到 `local/ipad.pub`，跳过 `pbpaste`。

```bash
mkdir -p local
(umask 077 && pbpaste > local/ipad.pub)
ssh-keygen -lf local/ipad.pub
```

确认显示 Ed25519 公钥指纹。将下面的「我的 iPad」换成第一步显示的完整设备名，确保附近只有一台同名设备。

```bash
python3 script/install.py '我的 iPad' local/ipad.pub
./script/check.sh
```

安装脚本会绑定设备标识和公钥，生成独立的 SSH 主机密钥，注册当前用户登录时启动的接收端。安装结束时显示的是 **Mac 接收端的主机指纹**。保留它以便下步核对。`check.sh` 检查签名、密钥权限、登录项和实际监听地址，不会发起连接。

### 4. 在 iPad 上试连

运行「连接 Mac」，按系统提示允许访问本地网络。首次连接时核对主机指纹，和上一步安装结束时输出的一致再信任。若不符，先停止并核对地址和密钥。

看到 Mac 桌面后，可将快捷指令添加到 iPad 主屏幕。想查看连接结果，可在 SSH 操作后加「显示结果」。也可以复制这条指令，保留同一密钥，把脚本换成 `disconnect`，作为单独的断开按钮。

## 日常使用

- **切换有线和无线**。已在线时重复点击会沿用现有会话。要切换，先断开，接好或拔掉数据线，再点连接。运行 `./script/check.sh`，查看「已连接」行中的 `USB`、`Wi-Fi` 或「系统选择」。仅凭「USB 检出」无法判断画面走哪条线路。多个 iPad 同时插线时，USB 检测不能区分具体设备，随航目标仍限定为已绑定的那一台。
- **回到主屏**。只要系统仍报告显示器在线，切换 iPad App 不会主动断开。要结束会话，可划掉随航卡片或使用 `disconnect`。助手等待系统确认会话消失或持续离线，避免在短暂中断时立即清理。
- **不接实体显示器**。先带屏完成一次连接、断开和重连，再在保持登录的情况下试用无屏模式。关闭系统随航侧边栏时，临时桌面优先尝试 1176 × 768 的 2 倍高清模式，系统不支持时保留可用模式。其他屏幕比例可能出现留边。有实体屏时沿用 macOS 的显示器设置，镜像或扩展可在系统设置中选择。
- **触控操作**。只需要显示画面时到这里就完成了。需要触控板和键盘可另看[触控面板安装说明](TouchPanel/README.md)。

## 排查问题

| 现象 | 先检查 |
| --- | --- |
| 找不到 iPad 或同名设备数量不对 | 保持解锁、靠近，确认系统随航可用，再运行 `./script/build_and_run.sh --verify`。 |
| SSH 超时 | 比对 Mac 当前地址和快捷指令主机，运行 `./script/check.sh`。检查同一子网、端口、局域网权限和防火墙提示。 |
| 公钥不匹配 | 确认快捷指令仍使用配对时的密钥。安装程序拒绝直接覆盖已绑定的公钥或设备。 |
| 已连接但只看到扩展桌面 | 在 Mac 的「系统设置 → 显示器」中检查随航屏幕的镜像或扩展设置。 |
| 无屏连接失败或更新系统后异常 | 先接回显示器、登录解锁，确认系统随航和接口探测正常。 |
| 提示旧会话尚未释放 | 等几秒再连接。不要连续新建会话，助手会保留正在使用的其他设备连接。 |

## 权限、更新与卸载

屏渡沿用原有的本机程序名和存储路径。若已经装过旧版随航助手，项目更名后可继续使用原配对和快捷指令，无需重装。

接收端单独启动系统 `sshd`，不修改 macOS 的「远程登录」。它在选定的本地地址监听 TCP `49272`，只接受绑定的 Ed25519 公钥和符合来源子网限制的当前账户。通过 [OpenSSH 的受限配置](https://man.openbsd.org/sshd_config) 禁止密码认证、终端和转发，强制执行只识别 `connect` 与 `disconnect` 的处理程序。持有对应私钥的人在允许的网络内能请求连接或断开，请保护密钥。

- 接收端文件、主机密钥、配对记录和本地运行日志保存在 `~/Library/Application Support/Suihang/`。登录项为 `~/Library/LaunchAgents/local.suihang.ipad.plist`。
- 更新、换设备、卸载前先接回实体屏并断开随航。使用同一设备和公钥更新时，重新编译并重跑安装、检查命令。安装会重启接收端。
- 要停用接收端，执行 `python3 script/install.py --uninstall`。这会撤下登录项，把原目录保留为 `Suihang.disabled-时间戳`。**该目录仍含密钥**，请妥善保管。换设备需重新配对，重新安装后请核对新指纹。可选触控面板和[手表麦克风](WatchMic/README.md#退出和移除)需单独退出和移除。
- 提交问题时只附系统版本、复现步骤和脱敏后的报错。请勿上传快捷指令、设备名、地址、指纹、密钥、完整日志、屏幕截图或安装目录。

## 本地检查

```bash
swift test
./TouchPanel/build.sh test
```

第一项覆盖指令白名单、网络范围、显示模式和会话状态。第二项在支持的 Mac 上检查触控面板的布局、手势对应的操作及按键构造。两项都无法替代实际 iPad 连接、系统授权及输入测试。

## 许可与致谢

原创部分按[个人非商业使用许可](LICENSE)提供，其他用途请先取得许可。可分享本仓库链接。授权咨询可在 [Issues](https://github.com/nenglich717-dot/DeskFerry/issues) 中提出，请勿公开个人资料。

随航调用方式和虚拟显示器声明参考了 [Taylor Silenzio 的 sidecarctl](https://github.com/tsilenzio/sidecarctl/tree/46a4381cea3024d65eb913a2d5e6fbeb6e2e924b)，相关第三方材料保留其原有的 [MIT 许可](Licenses/sidecarctl-MIT.txt)。
