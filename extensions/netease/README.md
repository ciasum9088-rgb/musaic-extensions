# 网易云音乐扩展

**1.2.0 默认在设备上直连网易云音乐。** 安装 `netease.musaic` 后可使用访客搜索、翻页、单曲与艺人详情、艺人曲目和专辑、专辑详情与曲目以及定时歌词。无需自建服务器，插件不请求第三方解析服务。此版本没有声明账号登录或音频播放能力。

打开音乐库时，歌曲、专辑、艺人共享一批推荐新歌（规则 1），按 ID 去重分页。清空搜索后恢复首页。专辑搜索从每页命中歌曲中提取专辑。未开启推荐权限时，首页使用已有搜索权限查询「华语流行」。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`。先在 `musaic/musaic_extension` 执行 `dart pub get`，再在 `extensions/netease` 运行以下 PowerShell 命令。仓库根目录的 [Windows 脚本](../../tool/build_windows.ps1)也默认生成直连包。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'netease.musaic'
dart run bin/build.dart $lab direct $package
Push-Location $lab
try {
  dart run bin/extension.dart inspect $package
} finally {
  Pop-Location
}
```

在 Musaic「设置 → 实验室」中开启「音乐源拓展」，按提示确认，点「从.musaic安装」。使用原密钥签名并在新版 Musaic 内覆盖安装，已批准的相同网络范围会保留。只分发签名包，私钥请单独备份。参见打包与签名说明（`../../../musaic/musaic_extension/docs/extension-development.md`）。

## 直连权限

| 规则 | HTTPS 目标 | 用途 |
| --- | --- | --- |
| 0 | `music.163.com` | 曲目及艺人搜索、详情、艺人曲目、专辑和歌词 |
| 1 | `music.163.com` | 推荐新歌（可选） |

插件使用访客网页接口，以表单提交请求，无需设备 Cookie 或账号会话。曲目按网易云数字 ID 精确查询。歌词优先使用 YRC，缺少逐字数据时使用 LRC。详见[平台适配](direct_source/api.dart)和[签名规则](direct_source/config.dart)。构建器将适配器与共享曲库代码合入 V1 源码包，手机无需安装 Dart SDK。

## 验证

在本插件目录运行。最后一条命令会向网易云音乐发起真实访客请求，其他直连测试使用模拟响应。

```powershell
dart analyze
Push-Location ../_public_catalog
try {
  dart pub get
  dart run test/direct_fixture.dart netease
  dart run test/direct_fixture.dart netease --live
} finally {
  Pop-Location
}
```

2026-12-12 在 Windows 使用 Musaic 编译器、签名包与 dart_eval 运行时直接访问平台。搜索「周杰伦」，前两页分别得到《想你就写信 (Live)》和《屋顶》，首曲精确查询成功并取回 33 行 LRC 定时歌词。艺人搜索、艺人详情、艺人曲目、专辑列表、专辑详情与专辑曲目均通过。测试也覆盖授权前拒绝、跨查询游标拒绝和撤权。尚未用手机实测，也未验证主应用播放。

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

实测搜索「周杰伦」前两页各 20 首，第二页新增 20 首。按 ID 查询《想你就写信 (Live)》，时长 238,698 毫秒，Musaic 的歌词解析器读出 33 行带时间戳的 LRC。艺人详情、艺人曲目、专辑列表、专辑详情及曲目通过。此签名包没有播放能力。

同一安装包在详情页授权后，播放器会话（`../../../musaic/lib/services/extensions/extension_session.dart`）会同步已批准的规则，撤销立即生效。新版宿主在应用内覆盖更新时保留原有相同范围的授权。曲库适配器（`../../../musaic/lib/services/extensions/extension_music_provider.dart`）已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

### 其他接入记录

- **歌词**  直连包返回原文和时间标签，暂未单独合并翻译和音译。
- **账号与播放**  当前版本只处理访客请求。播放地址的有效性、媒体授权、试听标记和实际播放需单独验收。

## 可选的旧版 SDK 中转

保留 [SDK 中转](bin/relay.dart)和原测试供对照。以下命令只用于本机 Lab 测试，输出独立文件。直连版与中转版共用插件 ID，无法同时安装。

```powershell
dart run test/runtime_fixture.dart
$origin = 'https://netease-relay.test'
$relayPackage = Join-Path $dist 'netease-relay.musaic'
dart run bin/build.dart $lab $origin $relayPackage
dart run bin/relay.dart 8788
```

Lab 调用中转包时添加 `--grant=0` 和 `--loopback=https://netease-relay.test=8788`。主应用不映射本机端口。只有使用中转版时才需要部署实际 HTTPS 服务并替换构建来源。中转版如需声明播放能力，在输出参数后追加实测可用的 HTTPS 媒体来源并单独授权。

### 1.0.0 中转版历史记录

以下保留当时的测试样本和宿主接入问题，供旧包排查。有关默认构建、权限和接入方式的描述仅适用于 1.0.0。当前直连版见文首。

验证经过真实编译器、Ed25519 签名和 dart_eval。宿主测试传输连接本机中转，模拟网易云上游，并校验 EAPI 请求的加密参数及设备 Cookie。覆盖授权前拒绝、跨查询游标拒绝、两页搜索、精确曲目、艺人专辑、专辑曲目、定时歌词、整曲与试听区分，以及独立媒体授权。

真实上游通过本机中转检查了关键词 `周杰伦`。曲目搜索返回两条，首条「想你就写信 (Live)」可精确查询并返回 33 行歌词。艺人搜索、艺人曲目、艺人专辑和所选专辑曲目各返回两条。该次检查的曲目只返回 HTTP 音频地址，中转返回 `403 https_audio_required`。播放器流程由模拟资源验证，主 App 实机播放尚待验收。

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。签名包经 Lab 的 `--loopback` 传输连接本机中转，真实上游的搜索、单曲详情与歌词查询通过。

| 接入点 | 实际表现与影响 |
| --- | --- |
| EAPI 请求与 SDK 复用 | 作者网络接口已能按签名规则发送请求头及 UTF-8 请求体。网易云 EAPI 需要自定义设备 Cookie，并用 AES 加密包含客户端头部的请求数据。宿主保留 Cookie，普通作者构建也无法直接引入依赖 `package:http`、`dart:io` 和 `pointycastle` 的 SDK。中转复用现成 SDK，使签名和编解码仍可按原协议工作。 |
| 扫码与账号 | 宿主已提供二维码挑战和受管凭据头。网易云 SDK 从登录响应的 `Set-Cookie` 或响应体提取 `MUSIC_U`，并把会话信息放入后续 EAPI 请求的 Cookie 和加密体。现有扫码凭据头只适用于服务端通过请求头接收凭据的接口。需要宿主支持服务特定的凭据绑定与签名，才能在安全存储中保留该会话并接入个性化曲库。 |
| 本地调试 | Lab CLI 已支持 `--loopback=声明的HTTPS来源=端口` 与 `--mock=FILE`。调用仍须验签并授予规则，主 App 访问中转仍需公网 HTTPS。 |
| 播放 | 访客 EAPI 可能返回 HTTP 地址或要求订阅。动态 CDN 变化时需要更新签名中的显式媒体来源。宿主现已接入媒体下载授权，本平台未实测音频播放。 |
| 签名与更新 | CLI 和主应用都能验证包内公钥。主应用导入报错只显示通用提示，密钥不一致、包损坏和编译失败难以区分。 |

网络权限（`../../../musaic/musaic_extension/docs/permission-model.md`） · [原生 SDK](../../sdk/musaic_netease/lib/musaic_netease.dart)
