# Doubao Work official Stop template

For the optional local completion alert on macOS. This is a source template, not an installed plugin or a published vendor package. It includes no account identifiers, passwords, chat text, or QA fixtures.

1. Install a NotiHeader build with an explicitly pinned **single-Mac local signing identity** (see [single-Mac builds](../../docs/SINGLE-MAC-UPDATES.md)). Launch it normally so it installs its matching signed helper under the current user's NotiHeader Application Support directory. The default ad-hoc build and Developer ID-only mode do not accept these authenticated callbacks and do not provide Doubao Work alerts.
2. From this directory, create an archive outside Git: **zip -r "$HOME/Downloads/notiheader-doubao-stop.zip" plugin.json com.doubao**. Verify that the ZIP has those entries at its root, with no outer folder.
3. In the official Doubao Work desktop app installed at **/Applications/DoubaoWork.app**, open **插件·技能 → 管理 → 添加 → 上传插件**, verify it says only you can see the plugin, and upload the archive. Do not publish it to a store or copy another user's installation. Tested on Doubao Work 2.41.19; the documented CLI upload route is not a substitute when it rejects Hook modules.
4. After the plugin is installed, no separate NotiHeader permission or mode switch is needed. Leave the **Doubao Work** source enabled under **Hooks & Plugins** if you want its alerts, then run a harmless local conversation turn and check for a single neutral reminder. An existing private installation works without reinstalling after a compatible update. Turning off the source mutes its alerts; it never restores old log alerts.

The script projects only the Stop name and valid session/turn IDs. The signed local helper and server each check source ancestry, and completion is deduplicated per session and turn. NotiHeader does not infer a start or end from legacy logs. If the app does not emit an authenticated Stop, there is no alert. Normal local completion, including a tool error followed by ordinary completion, was verified on the pinned build. A manual cancel did not produce a usable event in testing; whole-turn failures and cloud mode are not covered by verified behavior. Clicking can open the source app; precise navigation into a Doubao session was not verified.

**简体中文：** 在受支持的本机稳定签名版本中，已装的个人插件直接生效，不用再次上传或在「提醒与音效」选模式。只保留「Hook 与扩展」的豆包工作来源总开关。只有验真的 Stop 发一次中性结束提醒；未发 Stop 的取消或整轮失败不补发。点击只验证了打开豆包工作，未验证精准跳回原会话。

Official references: [Hooks specification](https://open.doubao.com/document/plugin-docs-center/04-hooks/integration-and-development-spec.md) · [Packaging and submission](https://open.doubao.com/document/plugin-docs-center/publish/package-and-submit.md).
