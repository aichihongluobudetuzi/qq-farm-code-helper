# iOS 构建与下载

本 Fork 使用上游 `.github/workflows/ios.yml` 在 GitHub macOS runner 上构建 iOS 应用。

1. 打开本仓库的 Actions → Build and release iOS。
2. 选择成功的构建，在 Artifacts 下载 `ios-packages`。
3. 解压后取得 `FarmHelper-ios-vX.Y.Z-unsigned.ipa`、调试符号和 `SHA256SUMS.txt`。

未签名 IPA 不能直接安装。应用使用 Packet Tunnel，真机运行需要付费 Apple Developer 账号，以及包含 Network Extension、App Groups 和共享 Keychain 权限的主应用和扩展描述文件。具体签名配置参见 [iOS 说明](README.md#可选签名密钥)。

未提供签名材料时，先交付未签名 IPA 供后续使用自己的证书重签。构建成功仅证明编译和打包通过，不代表完成真机验证。
