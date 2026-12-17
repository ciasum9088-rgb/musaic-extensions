# Spotify 扩展

1.3.1 访客打开曲库时不会请求个人数据。登录后，「我的」和画布展示收藏歌曲、收藏专辑和收藏歌单。曲库条目携带可用封面，由宿主统一加载和缓存。

支持免登录查询公开链接。在详情页仅授权规则 6，选择曲目、艺人、专辑或歌单，粘贴相应的 `https://open.spotify.com/...` 链接或 `spotify:track:…` 等 URI。插件只提取类型和 22 位 ID，用规范链接请求 [Spotify oEmbed](https://developer.spotify.com/documentation/embeds/reference/oembed)，不转发跟踪参数。访客可读标题、原始链接和可用的封面地址。关键词检索、私人曲库和收藏仍需登录。

使用 Spotify 官方 Web API，支持宿主管理的访问令牌或 OAuth PKCE 登录。登录后可分页搜索曲目、艺人、专辑和歌单，按 ID 查询详情，从艺人访问专辑，从专辑或歌单查看曲目，并读取封面地址。曲目和专辑支持查询、添加和移除收藏。无搜索词时，曲目和专辑面板显示已收藏内容，歌单面板显示账号可访问的歌单。

曲库结果包含 `extra.sourceUrl`，指向 Spotify 中对应的曲目、艺人、专辑或歌单。Spotify Web API 的曲库接口只提供元数据。扩展没有声明串流播放和歌词能力。Spotify 自有编辑歌单的曲目可能返回 `404`，其他歌单的访问取决于可见性和账号授权。[Spotify Web API](https://developer.spotify.com/personal/documentation/web-api/reference) · [获取歌单曲目](https://developer.spotify.com/personal/documentation/web-api/reference/get-playlists-items)

## 注册 Spotify 应用（PKCE 模式）

在 Spotify Developer Dashboard 创建或选择自己的 Web API 应用，在 Redirect URIs 添加 `com.deskbtm.musaic.extension://oauth/callback`。有权限的 Spotify 账号在 Musaic 中通过系统浏览器授权。Personal 档需要 Spotify Premium 的应用所有者，其他用户须按该档规则加入 User Management。构建只使用公开的 Client ID，PKCE 的授权码交换、令牌保管和刷新均由宿主完成。[Spotify 应用管理](https://developer.spotify.com/dashboard) · [回调 URI 规则](https://developer.spotify.com/personal/documentation/web-api/concepts/redirect_uri) · [API 访问档位](https://developer.spotify.com/personal/documentation/web-api/concepts/access-tiers)

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`，先在 `musaic/musaic_extension` 运行 `dart pub get`。以下 PowerShell 命令在 `extensions/spotify` 执行。下例构建 Token 登录包。`token` 是登录模式名称。访问令牌由用户在宿主登录窗口输入，过期后需要重新提供。要使用 PKCE，把命令中的 `token` 换成自己的 32 位小写十六进制 Client ID。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'spotify.musaic'
dart run bin/build.dart $lab token $package
Push-Location $lab
try {
  dart run bin/extension.dart inspect $package
} finally {
  Pop-Location
}
```

Lab 自动创建并复用 `%USERPROFILE%\.musaic\keys\plugin-spotify.key`。只分发 V1 源码包。在 Windows Musaic 的「设置 → 实验室」开启「音乐源拓展」后选择「从.musaic安装」。首次安装记录包内公钥，同 ID 更新须沿用原私钥。打包与密钥备份（`../../../musaic/musaic_extension/docs/extension-development.md`）

登录前先授权 API 读取规则。OAuth 歌单收藏还需要 `playlist-modify-public`，更新后重新登录授权。写收藏需另外授权 `PUT` 和 `DELETE /v1/me/library`。封面使用独立只读规则，账号凭据只发送到 `api.spotify.com`。

## 验证

```powershell
dart analyze
dart run test/runtime_fixture.dart
dart run test/runtime_fixture.dart ../../dist/spotify.musaic
```

测试对扩展源码执行 Ed25519 签名与验证，再编译并在 dart_eval 运行时加载。模拟 Spotify 响应，覆盖未授权拒绝、PKCE 验证、读取请求遇到 `401` 后刷新、账号绑定、搜索分页和串用游标拒绝、精确查询、曲库层级、封面、私有歌单标记，以及收藏读写的独立授权。未登录的真实 HTTPS 探测中，Spotify 账号服务返回 `200`，Web API 搜索返回预期的 `401`。本次没有使用真实账号授权。Token 包需要有效的 Spotify 访问令牌，PKCE 包需要有效 Client ID 和获准账号。

## Musaic 开发体验报告

### 2026-12-12 Windows 访客复测

Windows 已安装的 1.2.0 签名包，直连 `open.spotify.com` 在 5 秒后超时。只在测试进程中为 Spotify 启用系统代理，通过 Musaic 播放器查到《Blinding Lights》、The Weeknd、《After Hours》和 Today’s Top Hits，实际取得曲目封面 HTTPS 地址。撤销规则 6 后请求被拒绝。没有使用真实账号，登录、刷新及收藏写入只用模拟服务测试。未声明音频播放。

系统代理（`../../../musaic/lib/services/extensions/extension_system_proxy.dart`）已接入 Windows 和 macOS 的插件详情页，默认关闭。开关按安装包指纹保存，不会代替访问授权。macOS 仍需实机验证。[Windows 复测](../../tool/test_windows.ps1)

### 其他接入记录

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。签名包用模拟账号验证了 Token 登录与收藏读写，另测了 PKCE 和 401 刷新。

| 接入点 | 实际表现与影响 |
| --- | --- |
| 会话授权 | 已修复无歌词能力的扩展重新打开详情页时丢失授权的问题。ExtensionSession（`../../../musaic/lib/services/extensions/extension_session.dart`） 现在向同一安装包的详情和音乐会话同步已批准规则，在新版 Musaic 内覆盖安装同一签名公钥、同一 ID 的包时保留已批准的相同网络范围。 |
| OAuth 调试 | Lab 的 `call` 可授权网络规则，但默认宿主没有账号及浏览器回调配置。`inspect` 可确认签名及权限，完整登录测试需要自己在运行时测试里注入 `ExtensionAccount`，或者在受支持平台安装开发宿主。为 `call` 增加可选 PKCE 会话入口能缩短排查流程。 |
| 签名账号配置 | Client ID 属于签名配置，默认 CLI 直接读取 `config.dart` 的常量。每个 Spotify 应用使用自己的 ID，构建时需要把入口源码、配置和图标复制到临时目录并替换占位值，再调用 Lab。固定回调可在 Spotify 注册，当前没有为固定回调和 Client ID 提供构建参数的官方入口。 |
| SDK 复用 | `musaic_spotify` 把 HTTP、`dart:io` 回调、令牌刷新和响应映射放在同一个入口文件。普通作者编译限制导入，已安装扩展则从宿主接口接收请求和凭据管理。本插件在宿主接口上实现 Web API 映射。可独立导入的纯数据映射层能减少这部分重复。 |
| Spotify 归因 | 通用曲库详情只显示标题、资源 ID 和封面 URL。扩展传出 `extra.sourceUrl`，宿主当前没有把它呈现为可点击的 Spotify 链接，也没有曲库服务品牌归因字段。对外发布的宿主界面需要同时展示 Spotify 归因和对应资源链接。[Spotify 品牌与内容展示指南](https://developer.spotify.com/personal/documentation/design) |
| 限流信息 | 签名配置已为 API 规则声明 `responseHeaders: ['retry-after']`。模拟的 HTTP 429 会带着 24 秒等待提示返回。真实账号限流和 App 的重试提示尚未验收。 |
