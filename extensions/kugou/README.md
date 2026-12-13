# 酷狗音乐扩展

**1.2.0 默认在设备上直连酷狗音乐。** 安装 `kugou.musaic` 后可使用访客搜索、翻页、单曲与艺人详情、艺人曲目和专辑、专辑详情与曲目以及定时歌词。无需自建服务器，插件不请求第三方解析服务。此版本没有声明账号登录或音频播放能力。

打开音乐库时，歌曲、专辑、艺人共享一批每日推荐（规则 4），按 ID 去重分页。清空搜索后恢复首页。专辑搜索从每页命中歌曲中提取专辑。未开启推荐权限时，首页使用已有搜索权限查询「华语流行」。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`。先在 `musaic/musaic_extension` 执行 `dart pub get`，再在 `extensions/kugou` 运行以下 PowerShell 命令。仓库根目录的 [Windows 脚本](../../tool/build_windows.ps1)也默认生成直连包。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'kugou.musaic'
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
| 0 | `songsearch.kugou.com` | 曲目搜索与分页 |
| 1 | `gateway.kugou.com` | 精确查歌、艺人搜索与详情、艺人专辑、专辑详情和曲目 |
| 2 | `openapi.kugou.com` | 艺人热门曲目 |
| 3 | `lyrics.kugou.com` | 匹配和下载定时歌词 |
| 4 | `gateway.kugou.com` | 每日推荐（可选） |

插件本地生成访客请求参数，按文件哈希、专辑 ID 和录音 ID 校验详情。只有哈希的标识可查询歌词，缺少录音 ID 时无法精确查歌。KRC 逐字歌词在插件内解压，词的相对时间转换为 YRC 绝对时间，缺少逐字数据时使用 LRC。详见[平台适配](direct_source/api.dart)和[签名规则](direct_source/config.dart)。构建器将适配器与共享曲库代码合入 V1 源码包，手机无需安装 Dart SDK。

## 验证

在本插件目录运行。最后一条命令会向酷狗音乐发起真实访客请求，其他直连测试使用模拟响应。

```powershell
dart analyze
Push-Location ../_public_catalog
try {
  dart pub get
  dart run test/direct_fixture.dart kugou
  dart run test/direct_fixture.dart kugou --live
} finally {
  Pop-Location
}
```

2026-12-12 在 Windows 使用 Musaic 编译器、签名包与 dart_eval 运行时直接访问平台。搜索「周杰伦」，前两页分别得到《发如雪》和《晴天》，首曲精确查询成功并从 KRC 转换出 69 行 YRC 逐字歌词。艺人搜索、艺人详情、艺人曲目、专辑列表、专辑详情与专辑曲目均通过。测试也覆盖授权前拒绝、跨查询游标拒绝和撤权。尚未用手机实测，也未验证主应用播放。

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

实测搜索「周杰伦」前两页各 20 首，第二页新增 20 首。《发如雪》时长 299 秒，KRC 转为 YRC 后，宿主解析出 69 行、569 个计时单元。单曲、艺人、专辑详情及关联曲目均通过。此包未声明播放。

同一安装包在详情页授权后，播放器会话（`../../../musaic/lib/services/extensions/extension_session.dart`）会同步已批准的规则，撤销立即生效。新版宿主在应用内覆盖更新时保留原有相同范围的授权。曲库适配器（`../../../musaic/lib/services/extensions/extension_music_provider.dart`）已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

### 其他接入记录

- **歌词**  直连包返回原文和时间标签，暂未单独合并翻译和音译。
- **账号与播放**  当前版本只处理访客请求。播放地址的有效性、媒体授权、试听标记和实际播放需单独验收。

## 可选的旧版 SDK 中转

保留 [SDK 中转](bin/relay.dart)和原测试供对照。以下命令只用于本机 Lab 测试，输出独立文件。直连版与中转版共用插件 ID，无法同时安装。

```powershell
dart run test/runtime_fixture.dart
$origin = 'https://kugou-relay.test'
$relayPackage = Join-Path $dist 'kugou-relay.musaic'
dart run bin/build.dart $lab $origin $relayPackage
dart run bin/relay.dart 8789
```

Lab 调用中转包时添加 `--grant=0` 和 `--loopback=https://kugou-relay.test=8789`。主应用不映射本机端口。只有使用中转版时才需要部署实际 HTTPS 服务并替换构建来源。中转版如需声明播放能力，在输出参数后追加实测可用的 HTTPS 媒体来源并单独授权。

### 1.0.0 中转版历史记录

以下保留当时的测试样本和宿主接入问题，供旧包排查。有关默认构建、权限和接入方式的描述仅适用于 1.0.0。当前直连版见文首。

验证经过真实编译器、Ed25519 签名和 dart_eval。宿主测试传输连接本机中转，模拟一个已注册的网关身份和响应，覆盖授权前拒绝、跨查询游标拒绝、两页搜索、精确曲目、艺人专辑、专辑曲目、压缩 KRC 解码、媒体白名单及独立媒体授权。

真实访客上游通过本机中转检查了关键词 `周杰伦`。曲目搜索返回两条，首条「晴天」可精确查询并返回 63 行歌词。艺人搜索、艺人曲目、艺人专辑和所选专辑曲目各返回两条。「晴天」当次未返回访客播放地址，中转返回 `404 unavailable`。媒体授权和解析由模拟资源验证，主 App 实机播放尚待验收。

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。使用签名包加本机中转复测，首次设备注册缺少 `dfid`，搜索仍成功，详情与歌词返回 `invalidResponse`。另一次成功请求取得《发如雪》的 69 行歌词。对照 Folia-rust 的 `kugou/gateway.rs`，只有 `status=1` 且 `data.dfid` 非空才算注册成功。现在 SDK 遇到成功状态缺少 ID 时，会用同一设备等 500 毫秒再试一次。仍缺失时返回错误。

| 接入点 | 实际表现与影响 |
| --- | --- |
| 网关与 SDK 复用 | 宿主新增受签名规则约束的 `requestBytes`，可无损读取设备注册的响应字节。酷狗的原生 HTTP、RSA、AES 网关注册仍由中转实现，直连注册尚未验收。 |
| 歌词 | 酷狗 KRC 需要 Base64 解码、异或和 zlib 解压。`dart:io` 不在作者白名单中，解压留在 Dart 中转，扩展只读取规范歌词。真实歌词搜索使用 `status: 200` 和 `errcode: 200` 表示成功，与通用网关响应约定不同。SDK 已兼容歌词服务的响应。 |
| 扫码与账号 | 宿主已提供二维码挑战和受管凭据头。酷狗网关要求把 `token` 与 `userid` 放入查询参数或加密体并参与签名。现有扫码凭据注入只支持请求头。需要宿主支持服务特定的凭据绑定与签名，才能在安全存储中保留该会话并接入账号曲库。 |
| 本地调试与签名 | Lab CLI 可以将签名中的中转 HTTPS 来源映射到本机端口，也支持离线响应夹具。主应用验证包内作者签名，访问中转仍需公网 HTTPS。 |
| 播放 | 媒体来源按精确域名声明与授权，域名变化时需要更新签名规则。宿主现已接入媒体下载授权，本平台未实测音频播放。 |

网络权限（`../../../musaic/musaic_extension/docs/permission-model.md`） · [原生 SDK](../../sdk/musaic_kugou/lib/musaic_kugou.dart)
