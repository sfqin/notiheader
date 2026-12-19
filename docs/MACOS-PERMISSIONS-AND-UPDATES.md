# NotiHeader 本机授权与可信更新

## 本机许可和跳转

- **macOS 27.3：** 已授权的目标不需任何本地配置。想新增目标时，可用「提醒与音效 → 精准跳转权限（可选）」打开系统设置，切勿授予整机控制。
- **临时和持久许可不同：** NotiHeader 点击时无提示读取目标是否当前可访问，并不判断它是否持久授权。持久选项可在系统设置中查看；已有许可无需重新添加。应用不再发起授权请求，没有为某一目标授权时仅打开来源。
- **较早的 macOS：** 若没有受支持的逐目标 API，build 17 不查询或使用整机许可；只普通激活来源，不引导开启整机辅助功能。
- 普通激活无需系统许可。Codex、WorkBuddy、iTerm2 走经过核对的原生入口；仅当指定桌面目标的已有许可有效时尝试准确选中侧栏原会话。发送链接或 AXPress 不等于视觉命中，见[实机验收方法](NATIVE-SESSION-JUMPS.md)。
- 不删除旧授权，不重置 TCC。如果从临时 ad-hoc 或旧自签名换到稳定新身份，通常应准备一次人工授权；不同二进制的 ad-hoc 不是持续身份，不应用修补 TCC 硬继承。用户主动撤销、权限种类或系统规则变化均可能要求再授权。

## 仅查看发布说明的模式（不适用于已配置本机 Sparkle 的构建）

已配置本机签名与 Sparkle 的包请使用[本地更新与验证指南](SINGLE-MAC-UPDATES.md)。下列条目描述未配置可信 feed 时的元数据模式，不表示所有版本均无法在 App 内安装更新。

- 检查更新仅取版本元数据。准备发布说明入口时校验 HTTPS、GitHub 正式域名、所配置仓库和版本路径；应用不打开候选资产下载链接、不解包、不替换或重启，没有自动执行远端代码的路径。配置友好名称不是软件签名。
- 现有自动 Release 工作流默认可产出本机临时签名格式的软件包，不是可信更新 feed，不应作为生产自动更新来源。该工作流不提供 Sparkle 可信 feed。
- 本机打包命令默认生成 ad-hoc 候选，优先输出到隔离目录，例如 `NOTIHEADER_OUT_DIR="$PWD/.build/local-candidate" ./scripts/build-app.sh`；不会读取本机密码、重置权限、改钥匙串、悄悄降级显式签名或自动启动。运行同一路径的 App 时拒绝覆盖；构建或签名失败不会替换旧包。候选验证失败时保留现用 App；候选提升前旧包移入同目录隐藏备份。进程被强制杀死时应先找 .notiheader-backup.* 中的上一包；不要并行启动相同 Bundle ID 的两份。

## 推荐长期方案与启用门槛

1. **推荐：既有 Apple Developer ID Application（同一 Apple Team）+ Apple notarization + 已修补版本 Sparkle 2（EdDSA 签名归档，启用签名 feed 的能力及只允许 App 更新）**。固定主程序 `io.notiheader.app`、助手 `io.notiheader.app.nh`、证书 Team 与 designated requirement，以及稳定安装位置。内层助手先签，外层 App 后签。打包时只有明确提供已可访问身份才能启用 Developer ID 模式；脚本不会申请证书、接触密码、签 feed 或进行 notarization。Developer ID 不等于已 notarized，EdDSA key 也不等于 macOS 权限身份；两条信任链独立。按最新 Sparkle 官方安全文档锁定安全版本；拒绝 downgrade、错 Team/错 Bundle ID、脏 archive、签名错误、不同 feed，默认不自动安装；把原 App 的保留和失败回退做成每轮必验项。
2. 已经有可用 Developer ID 时，可优先复用；如需加入 Apple Developer Program，Apple 官方美国标价 **USD 99/年**，地区税与本币价格以结算页面为准。Sparkle 本身开源，无框架授权费；还需维护归档公钥、受保护的签名私钥、feed 托管、证书周期和测试机器，没有足够条件在此任务启动。
3. **免新增费用的单机替代**：只使用已有、仍可稳定签名的该机本地签名身份，先实测同一 designated requirement 的 A→B→C 与 TCC 再保留该路径。旧自签名如果钥匙串进不去或系统不信任，不自动生成替代证书、读旧密码或调整系统信任；它也不能代替正式 notarization。当前 ad-hoc 候选可按手动有备份切换，但不能提供持续授权或可信应用内更新。
4. 升级前记录两程序的签名身份、系统授权开关和实际通知跳转；运行带签名的受控 A→B、B→C，两次都验证进程替换、健康接口、正常提醒、授权未失效、会话能跳转。分别用错误签名、篡改 ZIP、下载中断及启动失败测试「旧版继续运行／恢复」。只有实际具备签名/公证与测试 feed 后才能标记此流程通过。隐私权限继承不是由版本号或开发者工具强制保证。
5. `scripts/verify-update-identity.sh TRUSTED.app CANDIDATE.app` 是离线附加门禁，不是更新器。输入应是来源和归档签名已验的 App。它拒绝 ad-hoc、缺 Hardened Runtime、签名校验错误或主程序/助手 designated requirement 变化；不替代 notarization、Sparkle 须执行的归档与 feed 签名验证或真实 TCC 验收；首次身份迁移不应拿它强行判成普通更新。
6. 要回退本机临时升级，保留上一包与当前包，退出 NotiHeader 后恢复对应的完整备份到原位置，再启动并检查本机 /v1/health 与通知。运行包备份、任务记录和恢复资料应保留在本机，不提交 Git。

官方参考：
- [Apple：在 Mac 上允许辅助功能 App](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac)
- [Apple：指定代码要求](https://developer.apple.com/documentation/Technotes/tn3127-inside-code-signing-requirements)
- [Apple：Developer ID 与 notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Apple：开发者计划费用](https://developer.apple.com/help/account/membership/program-enrollment/)
- [Sparkle：发布更新](https://sparkle-project.org/documentation/publishing/)
- [Sparkle：安全修订](https://sparkle-project.org/documentation/security-and-reliability/)
