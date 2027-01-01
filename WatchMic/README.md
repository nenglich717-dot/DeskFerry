# 屏渡麦克风 · 开发者预览

[返回整套 AI 部署指南](../README.md#用-ai-安装) · [随航触控](../TouchPanel/README.md) · [退出和移除](#退出和移除)

Apple Watch 在手腕上收音，直接通过蓝牙传给 Mac。Mac 的语音输入、通话和听写应用可以选用「屏渡 · Apple Watch 麦克风」。不用在 iPhone 安装中转 App。表端仍需按苹果要求完成设备配对、开发者模式和签名。

**先看使用方式。** 打开已配对的手表 App，等「已连接 Mac」，点「开始」，再在 Mac 应用里使用语音。结束时先关掉应用的语音会话，再点手表上的「结束」。Mac 接收器可关窗常驻。iPad 连接随航、切换输入法或按右 Control 都不会打开手表 App 或替你开麦。

**适用范围。** 这里提供手表构建 11、Mac 接收器构建 8 与独立输入驱动 1 的源码。构建目标是 Apple Silicon Mac、macOS 14.4 以上和 watchOS 10 以上。需要带 watchOS SDK 的完整 Xcode。最低编译目标不保证所有系统版本都能实机运行。随航触控另需 macOS 27 以上。只想在 iPad 上看桌面时，无需安装任何声卡。

## 更新已有的麦克风

v1.2.1 让手表在发出语音后主动向 Mac 读取回执，减少后台对蓝牙通知的依赖。两端都更新才会启用。混用新旧版本时仍走旧的通知通道。只使用随航或触控的用户可以跳过本次更新。

1. 从 [v1.2.1](https://github.com/nenglich717-dot/DeskFerry/tree/v1.2.1) 取干净源码，在独立目录完成[三项离线检查](#先做离线检查)。记录原来的两个构建号，备份原应用、手表工程的本地签名设置、Mac 接收器旁的 `identity` 和已配置的登录项。备份只留本机。
2. 确认已安装的独立声卡可用，且原接收器旁有对应的 `identity/sender.x963`。缺失时先找回与原驱动配套的备份。**不重装声卡，不用新密钥覆盖原密钥。**
3. 在源码根目录运行 `./WatchMic/AudioDriver/script/build_and_run.sh package`，使用自己的原签名身份。新目录可能生成另一套密钥和驱动，升级时只取输出目录里的 `屏渡麦克风（声卡版）.app`，不要运行安装脚本。先核对签名和构建号 8。
4. 结束通话或听写，在手表点「结束」，从 Mac 菜单栏退出旧接收器。确认旧进程退出后，将旧 App 移到备份目录，只把新版 App 放到原路径。保留旁边的 `identity` 和原登录项，打开新版确认蓝牙待命。不要同时运行两个接收器。
5. [在 Xcode 安装手表 App](#用自己的账户安装到手表)，沿用原 Team 和 Bundle Identifier，覆盖安装构建 11。不要先卸载或解除配对。按[真机验收](#真机配对和验收)先做无声测试。原配对有效时跳过首次配对步骤。
6. 需要回退时，先结束收音并退出接收器，再放回原 App，用相同的签名团队和应用标识安装备份的手表版本。若系统拒绝较低的构建号，用旧源码提高构建号后重新签名。复查静音待命和无声测试。无需改动随航、触控或其他音频设备。

[复制中英文 AI 升级提示词](../README.md#只升级麦克风)

## 先做离线检查

从仓库根目录运行。建议在本机不参与云同步的私有目录构建。不要使用共享目录。若以前部署过，先核对现有驱动、配对、登录项和应用，保留可恢复副本，勿重复安装。

```bash
./WatchMic/script/build_and_run.sh test
./WatchMic/script/build_and_run.sh watch
./WatchMic/AudioDriver/script/build_and_run.sh test
```

1. 第一项验证 30 包模拟传输、手表代码、主动读取、旧版兼容、延迟回执、断线重连和重连时关麦。
2. 第二项编译未签名的手表 App，仅验证工程，不能直接装上手表。
3. 第三项用临时测试密钥和独立进程检查麦克风驱动、菜单栏接收器、超时和模拟输入切换。合成信号经模拟传输，检查 12 包共 69120 个采样。不会安装驱动、启动真实接收器或开启实体麦克风。

任一步失败，先解决对应模块的错误。实际蓝牙、收音和目标应用仍需下文的真机验证。

## 用自己的账户安装到手表

1. 在 Mac 的 Xcode 设置中登录自己的 Apple 账户。让 Xcode 识别已解锁的 Apple Watch。若需在表上启用开发者模式、重启、确认信任或输入配对码，由本人在设备上操作。
2. 打开 `WatchMic/WatchMic.xcodeproj`。选中 WatchMic target，在 Signing & Capabilities 使用自动签名和自己的 Team。将手表的 Bundle Identifier 换成本人唯一的反向域名标识，保留 `.watchkitapp` 后缀。后续更新沿用同一个标识和团队。请勿修改 Mac 接收器和驱动的固定标识。把本地签名设置留在自己的工作副本里。
3. 选中 WatchMic scheme 和真机，使用 Product → Run。确认表上出现「屏渡麦克风」。Mac 尚未就绪时可以先关闭手表 App。不要把账户、团队编号、证书或描述文件发给 AI 或提交到仓库。

[Apple 免费个人团队的真机描述文件有效期为 7 天](https://developer.apple.com/help/account/basics/about-your-developer-account/)，从签发时起算。到期后用 Xcode 获取有效描述文件，重新构建并安装到同一块表，之后核对配对是否保留。重新打开 App 不会延期。随航快捷指令及本项目的 Mac 端无需按这七天的周期重装。Mac 端仍需可用的本地签名身份才能构建。参见 [Apple 的描述文件说明](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)。

## 在 Mac 上构建匹配的接收器和声卡

以下命令从仓库根目录运行。首次部署需要钥匙串内有唯一有效的 Apple Development 签名身份。没有或多于一个时，构建会停下。先在 Xcode 中核对身份，不要删除现有证书。

```bash
./WatchMic/AudioDriver/script/build_and_run.sh package
```

最后一行是本机生成的 `package.XXXXXXXX` 目录的完整路径。此步骤只构建和复测。应用与驱动必须来自同一套本机密钥。保留 `WatchMic/AudioDriver/.work/identity` 的私有备份，后续构建要用。不要上传、展示或提交 `.work`、`identity`、安装包和签名文件。

将以下示例中的 `package.XXXXXXXX` 替换成刚才生成的实际目录名。只在首次安装时执行。此处的安装脚本**只制作本地 pkg**，遇到已安装的同名驱动会停止。

```bash
./WatchMic/AudioDriver/script/installer.sh package.XXXXXXXX
```

- 核对输出末尾的文件路径和校验值。生成的 `DeskFerryInput-1.pkg` 只装入一个本机签名的驱动，外层 pkg 没有发行签名。请仅使用自己刚构建并核对过的文件，不要绕过系统安全检查。
- 安装会影响全机音频服务。先保存工作、结束通话，确认允许安装后，在 Finder 打开该 pkg，由本人在系统窗口验证管理员权限。声卡目标为 `/Library/Audio/Plug-Ins/HAL/DeskFerryInput.driver`。
- 用下方命令只读检查。若提示未发现，先检查安装结果，等方便时正常重启 Mac 再复查。检查未通过时停止，不反复重装或中断别人的音频。

```bash
xcrun swift WatchMic/AudioDriver/script/inspect.swift
```

首次放置接收器时，将下面的占位目录名替换为同一次构建的真实目录名。目标文件夹已存在就停止，避免覆盖旧配对所用的文件。请保留 App 旁边的 `identity` 目录。

```bash
(
  set -eu
  umask 077
  src="$PWD/WatchMic/AudioDriver/.work/package.XXXXXXXX"
  dest="$HOME/Applications/屏渡麦克风"
  app="屏渡麦克风（声卡版）.app"
  test -f "$src/identity/sender.x963"
  codesign --verify --strict "$src/$app"
  mkdir -p "$HOME/Applications"
  mkdir "$dest"
  ditto "$src/$app" "$dest/$app"
  ditto "$src/identity" "$dest/identity"
  chmod 600 "$dest/identity/sender.x963"
  codesign --verify --strict "$dest/$app"
  open "$dest/$app"
)
```

## 真机配对和验收

1. 保持 Mac 唤醒，手表靠近。两端首次使用时会请求蓝牙权限。Mac 点「允许手表配对」，手表点「蓝牙直连」。90 秒内当面核对两边六位数，一致才在 Mac 确认。配对信息保存在各自的钥匙串中。
2. 手表重新打开后，等「已连接 Mac」和「麦克风已关」。长按状态区约一秒，点「无声测试」。30/30 表示这次传输检查通过，仍需实测应用收音。
3. 记下原来的 Mac 输入设备。准备好再在手表点「开始」，按系统提示允许麦克风。首个有效音频包到达且驱动接受写入后，接收器会尝试临时选择屏渡输入。应用固定了其他设备时，在应用或「系统设置 → 声音 → 输入」选择「屏渡 · Apple Watch 麦克风」。必要时重开语音会话。
4. 在选定应用中验证自己说的一句话。手表显示「正在传给 Mac」只能证明接收端收到音频。试着放下手腕，稍后再说一句，观察应用是否仍收到。驱动提供单声道 48 kHz 输入、无输出流。手表上行是 16 kHz 有损编码。第三方应用如启用监听仍可能回放。
5. 先结束通话或听写，再点表上「结束」。确认手表已关麦、接收器显示静音，检查原输入。程序只尝试恢复自己切换过的输入，尊重中途手动选择。**若通话仍在进行，恢复原麦克风后，通话应用可能继续从原设备收音。** 恢复失败时请手动选择。

开麦后即使没有应用使用输入，手表仍可持续采集并发送，蓝牙中断时会尝试重连。请明确点「结束」。关麦退后台会释放空闲连接。长时间后台运行、系统中断、睡眠唤醒和不同语音应用的兼容性均需在自己的设备上验证。开麦时可能耗电较快。项目本身不保存录音，接收语音的第三方应用另有隐私设置。

## 放腕后没有声音

- 短暂掉线时手表会尝试恢复连接，丢弃过时语音。重连成功后，请重说断线时的内容。若系统打断音频或约 3 秒没有新的采集帧，收音会停止，需本人再次点「开始」。
- 关麦后长按状态区一秒，向下滚动查看「最近记录」。它只在本次运行的内存中保存最近 20 条状态和时间。看到「手表主动读取回执」表示已启用新通道。若仍显示「回执已订阅」，先核对两端版本。区分蓝牙断开、没有采集帧和系统音频中断，有助于定位问题。
- 应用不创建录音文件。Mac 开启调试日志流时可观察收帧和读取的固定标记，标记不包含声音、音量或设备信息。反馈时只需描述版本、状态和操作，切勿上传原始日志或密钥。

一次实机验证中，无声测试通过 30/30，放腕收音约 122 秒，Mac 收到 1,018 帧，期间未观察到蓝牙断开。旧版在睡眠专注开启和关闭时均复现过断连。以上结果只覆盖一次短时传输，不保证数小时稳定或第三方应用识别准确。

## 可选的登录后待命

接收器要持续运行，窗口可以关闭。首次配置自启前先关麦，从 Mac 菜单栏退出接收器。确认愿意新增当前账户的登录项再运行。脚本会检查接收器签名和密钥权限，以下命令不会覆盖已有登录项。

```bash
(
  set -eu
  umask 077
  dir="$HOME/Library/LaunchAgents"
  job="$dir/local.deskferry.mic.receiver.plist"
  mkdir -p "$dir"
  temp="$(mktemp "$dir/.deskferry.XXXXXXXX")"
  trap 'rm -f "$temp"' EXIT
  ./WatchMic/AudioDriver/script/login_agent.sh > "$temp"
  plutil -lint "$temp"
  ln "$temp" "$job"
  launchctl bootstrap "gui/$(id -u)" "$job"
  launchctl print "gui/$(id -u)/local.deskferry.mic.receiver" | grep 'state = running'
)
```

登录桌面后静音待命。主动退出后，可手动再打开或等下次登录。关机、注销及睡眠期间无法收音。若手表等待连接，先在菜单栏确认接收器已开启、两端蓝牙可用且手表 App 未过期，再检查距离和声卡。不要先清除配对。

## 退出和移除

1. 先结束语音会话并关麦，在 Mac 确认另一输入设备可用，退出屏渡麦克风。如需解除配对，在退出前分别通过 Mac 的「解除配对」和手表「连接设置 → 重新配对」处理。
2. 若启用过登录项且服务仍已加载，执行 `launchctl bootout "gui/$(id -u)/local.deskferry.mic.receiver"`，将 `~/Library/LaunchAgents/local.deskferry.mic.receiver.plist` 移到私有备份目录。保留接收器和相邻的密钥目录，可独立卸载表端 App。
3. 卸载系统声卡前结束所有音频工作。核对指定驱动的签名标识为 `local.deskferry.watchmic.driver`，由管理员仅把上文的 `DeskFerryInput.driver` 移出 HAL 留作恢复。正常重启后复查输入设备。切勿移动其他驱动或删除整个 HAL 目录。
4. 需要恢复时，使用同一次构建的驱动、接收器和密钥。随航与触控的登录任务和配对无需更改。
