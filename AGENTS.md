# Android 交付约定

- 用户要求只交付一个应用：名称固定“农场助手”，包名固定 `io.github.ccpopy.farmhelper`。
  不追加测试、诊断等名称或 applicationIdSuffix，不用旧的 `outputs/android/qa/*.init.gradle` 生成并存包。
- Android Debug / Release 必须使用同一份长期签名私钥。默认位置为
  `%USERPROFILE%/.android/farm-helper/farm-helper.jks`，各 checkout / agent 共用。
  本机文件是现有安装签名密钥的保留副本，不得重新生成或替换。口令与别名配置在同目录 `signing.properties`。
- 预期签名证书 SHA-256：`cf51c2ee1ed4870e98751894f41cb5406b7f2cd29645df2fa5186f829235c749`。
  换机器须安全迁移同一私钥；只有指纹无法生成同一签名。密钥缺失时停止打包，不回退到系统自动生成的 debug key。
  密钥与口令不得提交 Git；环境变量配置见 `android/README.md`。
- 通过 `scripts/build-android.ps1` 构建；脚本检查包名、应用名称与签名，统一交付
  `outputs/android/QQFarmCodeHelper.apk`。安装使用 `adb install -r` 保留数据，不通过卸载解决签名冲突。
- 覆盖升级必须继续使用用户已安装的抓包 CA：保留私有目录中的 `local-ca.cer` 与 Android Keystore
  别名 `farmhelper.local-ca.rsa.v1`，不得因版本变化自动重建、删除或替换。应用签名与抓包 CA 是两套身份。
  调整证书存储时须兼容现有数据；更新验收比较 CA 指纹，并确认系统仍安装同一张证书。
- 不为测试随意更改版本或发布 Release。不要在日志、测试输出或 Git 中留下真实 Code、Token、好友 GID 或抓包材料。
- `qq-farm-bot` 后台改动在用户指定的 main 分支处理；不要把后台源码混入此 Android 仓库。

# iOS / 白巨魔（TrollStore Lite）交付

- iOS 包不在设备上构建：本机没有 `xcodebuild`、`xcodegen`、Swift 工具链和 `curl`。构建由
  `.github/workflows/ios.yml`（macos-15）完成，流程 `build-hev.sh` → `xcodegen generate` →
  `build-archive.sh`（未签名归档）→ `test-udp-relay.sh` → `package-trollstore.py`，
  唯一产物是 `FarmHelper-ios-vX.Y.Z-trollstore.ipa`（`ios-trollstore` artifact）。
- 该工作流不导入 Apple 证书、不产 `-unsigned.ipa`、不产 `-dSYMs.zip` / `SHA256SUMS.txt`：
  自用只需要白巨魔假签包。需要临时重签时才手动跑 `ios/scripts/package-ipa.sh`（仍会生成 unsigned）。
- 白巨魔包两条路：
  1. macOS/CI：`ios/scripts/package-trollstore.py <FarmHelper.app> <out.ipa>`，用 `/usr/bin/codesign` 假签；
  2. 设备上：`ios/scripts/trollstore-sign.sh <FarmHelper.app> <out.ipa>`，用 `ldid -S` 假签，
     从任意已解出的 `Payload/FarmHelper.app` 直接跑。两条都复用 `ios/Config/*.entitlements`，
     只把 `$(AppIdentifierPrefix)` 展开成 `TROLLTROLL.`。
- 交付物命名：只保留 `FarmHelper-ios-vX.Y.Z-trollstore.ipa`（白巨魔）。
- 假签身份（`ldid -e <Mach-O>` 可核对）：`application-identifier=TROLLTROLL.io.github.ccpopy.farmhelper[.tunnel]`、
  `com.apple.developer.team-identifier=TROLLTROLL`、`com.apple.developer.networking.networkextension=[packet-tunnel-provider]`、
  `com.apple.security.application-groups=[group.io.github.ccpopy.farmhelper]`、
  `keychain-access-groups=[TROLLTROLL.io.github.ccpopy.farmhelper]`。主应用与
  `PlugIns/FarmHelperTunnel.appex` 都要签，漏了扩展就起不了隧道。
- 安装：`icli url open "apple-magnifier://install?url=<percent-encoded ipa url>"`（TrollStore Lite 的
  URL scheme 是 `apple-magnifier`，bundle id `com.pond.boat`）；装完 `icli app info io.github.ccpopy.farmhelper`
  核对 version / build / entitlements / `group_containers`。覆盖安装保留数据与已装抓包 CA。
- `ios/README.md` 中“TrollStore 会 permission denied”说的是非越狱的纯假签名场景；本机 roothide 白巨魔 2.1.1
  上假签包能拿到 Network Extension 权限。
- 界面验证以 `apelin_screen_capture` 截图为准：`apelin_screen_read_tree` 对 TrollStore Lite 常只返回一层帧率浮层。
- 设备上 `python3`、`ldid`、`zip` 自带，`/usr/libexec/PlistBuddy` 不存在，脚本里改用 `plistlib`。
