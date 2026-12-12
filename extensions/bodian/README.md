# 波点音乐扩展

波点 1.1.1 通过 Musaic 的网络桥直连波点，提供曲目和艺人搜索、曲目详情、艺人与专辑曲库、歌词、访客音频解析和扫码登录入口。逐字歌词以宿主支持的 YRC 传输，行级歌词使用 LRC。访客试听保留 `PlaybackKind.preview`，上游未明确提供时长时留空。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`，先在 `musaic/musaic_extension` 运行 `dart pub get`。以下 PowerShell 命令在 `extensions/bodian` 执行。打包入口合并协议、歌词和摘要辅助代码，再交给 Lab 构建直连包。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'bodian.musaic'
dart run bin/extension.dart $lab $package
Push-Location $lab
try {
  dart run bin/extension.dart inspect $package
} finally {
  Pop-Location
}
```

Lab 自动创建并复用 `%USERPROFILE%\.musaic\keys\plugin-bodian.key`。只分发 V1 源码包。在 Windows Musaic 的「设置 → 实验室」开启「音乐源拓展」后选择「从.musaic安装」。首次安装记录包内公钥，同 ID 更新须沿用原私钥。[打包与密钥备份](../../../musaic/musaic_extension/docs/extension-development.md#3-打包与分发)

在实验室的扩展详情中按使用场景授予规则。曲库走规则 0，歌词走规则 1，解析播放地址走规则 2，音频 CDN 走规则 3。扫码生成与轮询走规则 4，扫码确认交换凭据走规则 5。候选音频只接受签名配置中声明的 HTTPS 来源 `https://ga-sycdn.kuwo.cn`。

原中转版仍可用 `bin/relay.dart` 和 `bin/build.dart` 构建，模板位于 `source/`。直连版本使用 `direct_source/`。

## 验证

```powershell
dart analyze
dart run test/direct_fixture.dart
dart run test/runtime_fixture.dart
dart run test/direct_fixture.dart ../../dist/bodian.musaic
```

前两个 fixture 使用测试传输，经过实际编译、Ed25519 签名、验签和 Dart Eval。直连用例覆盖网络授权、搜索分页、单曲与曲库、歌词逐字时间、签名校验、试听与整曲、独立媒体授权，以及模拟扫码等待、扫描、确认、过期和退出。

2026-12-12 在 Windows 用签名包访问真实波点。搜索「周杰伦」返回 2 首，单曲详情、艺人详情和专辑曲库可查，YRC 返回 63 行，试听下载了 465,291 字节。真实扫码验证到生成二维码、待扫码和取消。尚未确认扫码登录或通过扬声器试听。

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

1.1.1 修复歌曲搜索只有第一页的问题。真实接口的 `total` 等于本页条数，艺人检索才返回总量。优先采用有效的上游游标，歌曲整页满时继续翻页，短页停止。搜索「周杰伦」前两页各 20 首，第二页新增 20 首。《晴天》在播放器显示 4 分 29 秒，宿主解析出 63 行 YRC、602 个计时单元。艺人、专辑和单曲详情均通过。

试听走 [Musaic 媒体下载](../../../musaic/lib/services/extensions/extension_audio.dart)，单独授权规则 2 和 3 后得到 465,291 字节。Windows Media Foundation 解码出 29.062 秒 PCM，44.1 kHz、双声道，峰值 30,150。验证了临时文件读取和释放，没有让扬声器出声。试听时长与原曲总时长不同。二维码实测到等待扫码和取消，未登录。

同一安装包在详情页授权后，[播放器会话](../../../musaic/lib/services/extensions/extension_session.dart)会同步已批准的规则，撤销立即生效，包指纹改变后重新授权。[曲库适配器](../../../musaic/lib/services/extensions/extension_music_provider.dart)已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

同一台 Windows 设备、同一关键词、每页 20 首，两种连接方式各预热一次，交替测量 5 次。直连中位数为 193 毫秒，系统代理为 192 毫秒。样本只反映本机当时的线路和代理分流设置。

### 其他接入记录

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。直连和中转运行时测试均通过。

| 接入点 | 验证结果和剩余问题 |
| --- | --- |
| 访客网络 | 已支持发送签名所需的头和 UTF-8 正文。真实 `checkRight` 带 GET 正文成功返回试听，授权后可读取音频。 |
| 账号请求 | `QrAccountConfig` 能交接并保存 `uid`、`token`。`requestAuthenticated` 只能注入请求头。波点的原生 SDK 还把这两项加入查询，部分接口会对包含凭据的查询及正文签名。当前扩展保持访客曲库和播放，账号整曲与私人收藏需要宿主侧的凭据查询和签名适配。 |
| 账号恢复 | 宿主有绑定用户 ID，扩展上下文只暴露 `isSignedIn()`。波点的昵称和头像随登录响应返回。当前实例可以展示该资料，重载后宿主仍可恢复已登录状态，但扩展无法重新关联并提供资料。 |
| 扫码权限 | 扫码阶段有两组独立授权。主 App 的登录前权限提示目前只处理 Cookie 登录。用户得在扩展详情手动开启扫码 GET 和凭据交换 POST，否则可以在扫码后才遇到交换被拒绝。 |
| SDK 复用 | 主应用只编译签名的入口和宿主登记的依赖。波点打包时把协议、歌词解析与 MD5 实现合并进 `extension.dart`，无需给宿主增加依赖。测试用 `package:crypto` 对照校验摘要。 |
| 主 App 播放 | 宿主现在按签名规则验证媒体地址和重定向，下载上限为 32 MiB。队列释放时删除临时文件。尚未在播放器界面单独展示试听时长。 |
| 曲库展示 | 插件输出封面地址和曲目时长。App 已显示曲目时长，列表封面仍需经过受控的图片请求。 |
