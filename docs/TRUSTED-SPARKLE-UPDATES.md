# NotiHeader 可信更新（Sparkle 2.11.0）

默认本机及旧 GitHub 发布工作流只读检查版本，不下载安装，也不会为权限继承作承诺。本页描述对外分发的 Developer ID Application 路线；另有[单机私有签名选项](SINGLE-MAC-UPDATES.md)。两种模式均使用官方 Sparkle 2.11.0 和发布 API 提供的固定 SHA-256，验证通过方解包；仓库发布源、任意 URL 或设置偏好不决定可信更新源。UI 共用入口：菜单栏和设置页的「检查更新」。开发构建中不包含 Sparkle；可信构建配置无效时不降级到不可信安装。可信路径只支持用户主动检查，不自动安装。

## 发行准备（未授权发布不执行）

1. 查找**已有**签名身份：`security find-identity -v -p codesigning`。使用同一 Team 和 Developer ID Application 指定要求。保留 bundle ID `io.notiheader.app`、助手 ID `io.notiheader.app.nh` 和固定安装路径。`scripts/verify-update-identity.sh A.app B.app` 与 B/C 做相邻验签。签名不可用立即停；不重置 TCC 或钥匙串、不把 ad-hoc 当成生产基线。
2. 用 Sparkle 官方密钥工具建立 Ed25519 密钥并安全备份。构建流程只需要公开部分，私钥不得进 Git、回执、日志及共享文件。实际发布主机才接触私钥。无需为 Sparkle 购买许可；Apple Developer Program 资格、证书与公证服务依当前 Apple 账户及所在地为准，本任务没有申请或支付。
3. 通过 `NOTIHEADER_ENABLE_SPARKLE=1 NOTIHEADER_SIGNING_MODE=developer-id SIGN_IDENTITY=<40位现有证书指纹> NOTIHEADER_APPCAST_URL=https://updates.example.org/notiheader/appcast.xml NOTIHEADER_SPARKLE_PUBLIC_KEY=<公开密钥> NOTIHEADER_OUT_DIR=<独立输出目录> VERSION=<展示版本> BUILD_NUMBER=<严格递增整数> ./scripts/build-app.sh` 构建。可通过 `NOTIHEADER_SPARKLE_ARCHIVE` 提供离线缓存，仍始终验固定 SHA-256。签名用 Hardened Runtime 与时间戳；构建不公证、不生成 appcast、不发布、不打开 App。
4. 使用 Apple `notarytool` 对发行归档提交公证，对 App `stapler staple` 与 `stapler validate`，以及 `spctl --assess --type execute -vv`，然后用 `ditto -c -k --sequesterRsrc --keepParent` 生成最终 ZIP。仅对最终未修改 ZIP 使用 [Sparkle 官方归档与 appcast 签名流程](https://sparkle-project.org/documentation/publishing/)，校验签名 appcast 及各归档签名后才能上线；Sparkle 未经签名的 appcast、未授权归档或包安装不视为可用。归档文件名按版本唯一，不覆盖旧版本；上传归档并远程校验后，最后原子替换签名 appcast。老 GitHub tag 流程仍是旧的检查模式，不会冒充上述正式发布。
5. 如需真实验证 A→B→C，先发布到受控 HTTPS 测试频道（不公开），逐次只提供下一个测试构建。用实际 A 分应用权限记录作为基线，从菜单打开检查更新，每次记录前后版本、签名指定要求、安装/重启、已授权目标精确跳转、未授权目标回退、是否出现系统权限弹窗，以及核心提醒和统计。Sparkle「安装并重启」不是 macOS 系统重新授权。主程序和助手应使用同一稳定身份并保持指定要求，不能把这些前置条件当作 macOS 已保留授权的证据。
6. 失败验证在受控频道中分别使用无效 feed/损坏归档/错误身份，记录拒绝且原版本可启动、可跳转。保留同身份上一已签名、公证包及用户配置备份；停止发布异常 feed 时不改本机授权。若已发布有问题的升级，优先用递增构建号发布修复且不复用文件名，不依赖自动降级。若历史用户从 ad-hoc 迁移到新可信身份，提前告知可能仅需一次重新授权，之后仍以两次真实升级结果为准。

参考：[官方 Sparkle 2.11.0 发布](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0)、[官方集成文档](https://sparkle-project.org/documentation/)、[签名与更新安全](https://sparkle-project.org/documentation/security-and-reliability/)、[苹果第三方发行公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。
