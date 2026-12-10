# iOS 构建与下载

本 Fork 使用上游 `.github/workflows/ios.yml` 在 GitHub macOS runner 上构建 iOS 应用。

1. 打开本仓库的 Actions → Build and release iOS。
2. 选择成功的构建，在 Artifacts 下载 `ios-packages`。
3. 解压后取得 `FarmHelper-ios-vX.Y.Z-unsigned.ipa`、调试符号和 `SHA256SUMS.txt`。

未签名 IPA 需要重签。普通 iOS 安装使用自己的付费 Apple Developer 证书，以及包含 Network Extension、App Groups 和共享 Keychain 权限的主应用和扩展描述文件，配置参见 [iOS 说明](README.md#可选签名密钥)。

## 白巨魔 / TrollStore 安装

同一个 `ios-packages` 制品还提供 `FarmHelper-ios-vX.Y.Z-trollstore.ipa`。此包在 macOS 上为主程序和 Packet Tunnel 扩展分别写入 ad-hoc 签名与完整 entitlements，并统一两者共享 Keychain 标识。构建会提取签名校验 VPN、App Group、Keychain 和 application-identifier；不会只把权限 plist 放进 ZIP。

- 在支持的 TrollStore 或处于有效越狱状态的 TrollStore Lite（白巨魔）中安装 `-trollstore.ipa`，不要选择 `-unsigned.ipa`。
- 如果此前创建过农场助手 VPN 配置，先停止连接，到系统设置中移除该旧配置，再安装新包并重新允许添加 VPN。保留现有应用数据；不要为排查而先卸载应用。
- 此包没有 Apple 颁发的签名或描述文件，不供普通未越狱设备通过常规侧载工具直接安装。
- 白巨魔依赖越狱环境对代码签名及扩展的支持。即使构建和权限校验通过，也需要在设备上验证 VPN 注册、扩展启动和共享存储。

依据：[TrollStore 官方权限说明](https://github.com/opa334/TrollStore#features)。原应用把 permission denied 一律解释为“必须付费账号、不能用 TrollStore”的提示已修正，报错会保留原始错误域和代码，便于继续定位。
