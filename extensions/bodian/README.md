# 波点音乐扩展

波点 1.1.9 通过 Musaic 的网络桥直连波点，提供音乐库、搜索、曲目详情、艺人与专辑曲库、歌词、访客音频解析和扫码登录。逐字歌词以宿主支持的 YRC 传输，行级歌词使用 LRC。访客试听保留 `PlaybackKind.preview`，上游未明确提供时长时留空。

进入音乐库或清空关键词时，歌曲、专辑和艺人显示波点的潮趣日推内容，共用插件实例中的默认目录。歌单展示公开推荐歌单。输入关键词后，歌曲和艺人使用搜索接口，专辑从匹配歌曲中提取，公开歌单按名称筛选目录。所有结果通过同一曲库分页接口交给 Musaic。

「我的」展示喜欢的歌曲、收藏专辑、自建和收藏的歌单。歌曲支持收藏和取消收藏，专辑及歌单目前只读。歌曲收藏写入需授权规则 6，并使用支持账号签名的新版宿主。收藏接口成功返回空对象或空数组时显示空列表。个人歌单先分页返回自建歌单，再分页读取收藏，进入收藏分页后不再请求自建歌单。上游报告仍有内容但返回缺页时抛出错误，宿主保留已有的完整集合。通过 `FavoriteSupport.showOnCanvas` 交给 Musaic 统一管理。三类内容默认在画布展示，歌单与专辑保留整张封面。「全选」可恢复当前分类下所有匹配项。打开歌单曲目或读取个人收藏需授权规则 5。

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

Lab 自动创建并复用 `%USERPROFILE%\.musaic\keys\plugin-bodian.key`。只分发 V1 源码包。在 Windows Musaic 的「设置 → 实验室」开启「音乐源拓展」后选择「从.musaic安装」。首次安装记录包内公钥，同 ID 更新须沿用原私钥。打包与密钥备份（`../../../musaic/musaic_extension/docs/extension-development.md`）

在实验室的扩展详情中打开「授权网络权限」可一次允许全部接口，也可逐条选择。曲库走规则 0，歌词走规则 1，解析播放地址走规则 2，扫码生成与轮询走规则 3，扫码确认交换凭据走规则 4，收藏走规则 5。更新插件后需要重新授权。公开曲库无需登录。要查看收藏，请使用支持账号查询参数的新版宿主，在波点音乐源页点「登录」扫码。封面和音频由新版 Musaic 宿主下载，CDN 无需单独授权。

原中转版仍可用 `bin/relay.dart` 和 `bin/build.dart` 构建，模板位于 `source/`。直连版本使用 `direct_source/`。

## 验证

```powershell
dart analyze
dart run test/direct_fixture.dart
dart run test/runtime_fixture.dart
dart run test/direct_fixture.dart ../../dist/bodian.musaic
```

前两个 fixture 使用测试传输，经过实际编译、Ed25519 签名、验签和 Dart Eval。直连用例覆盖网络授权、默认目录与分页、关键词搜索和清空后恢复默认目录、分页、单曲与曲库、歌词逐字时间、签名校验、试听与整曲、宿主媒体下载，以及模拟扫码等待、扫描、确认、资料恢复、过期和退出。模拟账号测试还覆盖收藏授权、喜欢的歌曲分页、从混合列表筛选收藏专辑、打开专辑和退出后拒绝读取。

2026-12-12 在 Windows 用签名包访问真实波点。搜索「周杰伦」返回 2 首，单曲详情、艺人详情和专辑曲库可查，YRC 返回 63 行，试听下载了 465,291 字节。真实扫码验证到生成二维码、待扫码和取消。尚未确认扫码登录或通过扬声器试听。

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

1.1.1 修复歌曲搜索只有第一页的问题。真实接口的 `total` 等于本页条数，艺人检索才返回总量。优先采用有效的上游游标，歌曲整页满时继续翻页，短页停止。搜索「周杰伦」前两页各 20 首，第二页新增 20 首。《晴天》在播放器显示 4 分 29 秒，宿主解析出 63 行 YRC、602 个计时单元。艺人、专辑和单曲详情均通过。

试听走 Musaic 媒体下载（`../../../musaic/lib/services/extensions/extension_audio.dart`），单独授权规则 2 和 3 后得到 465,291 字节。Windows Media Foundation 解码出 29.062 秒 PCM，44.1 kHz、双声道，峰值 30,150。验证了临时文件读取和释放，没有让扬声器出声。试听时长与原曲总时长不同。二维码实测到等待扫码和取消，未登录。

同一安装包在详情页授权后，播放器会话（`../../../musaic/lib/services/extensions/extension_session.dart`）会同步已批准的规则，撤销立即生效，包指纹改变后重新授权。曲库适配器（`../../../musaic/lib/services/extensions/extension_music_provider.dart`）已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

同一台 Windows 设备、同一关键词、每页 20 首，两种连接方式各预热一次，交替测量 5 次。直连中位数为 193 毫秒，系统代理为 192 毫秒。样本只反映本机当时的线路和代理分流设置。

### 其他接入记录

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。直连和中转运行时测试均通过。

| 接入点 | 验证结果和剩余问题 |
| --- | --- |
| 访客网络 | 已支持发送签名所需的头和 UTF-8 正文。真实 `checkRight` 带 GET 正文成功返回试听，授权后可读取音频。 |
| 账号请求 | 收藏接口使用 `requestAuthenticated`。宿主填写凭据头和账号查询参数，拒绝重定向。播放仍使用访客接口。 |
| 账号恢复 | 宿主有绑定用户 ID，扫码确认后在账号独立存储中保留昵称和头像地址，重载后由 `currentUser()` 恢复资料。 |
| 扫码权限 | 扫码阶段有两组独立授权。主 App 的登录前权限提示目前只处理 Cookie 登录。用户得在扩展详情手动开启扫码 GET 和凭据交换 POST，否则可以在扫码后才遇到交换被拒绝。 |
| SDK 复用 | 主应用只编译签名的入口和宿主登记的依赖。波点打包时把协议、歌词解析与 MD5 实现合并进 `extension.dart`，无需给宿主增加依赖。测试用 `package:crypto` 对照校验摘要。 |
| 主 App 播放 | 宿主逐跳检查公网 HTTPS 媒体地址，下载上限为 32 MiB。队列释放时删除临时文件。尚未在播放器界面单独展示试听时长。 |
| 曲库展示 | 主应用直接加载封面，无需 CDN 授权。1.1.2 在 macOS 宿主测试中搜索「你好」，首屏四首及整页 20 首都成功加载并解码封面。 |
