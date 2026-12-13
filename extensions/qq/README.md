# QQ 音乐扩展

**1.2.0 默认在设备上直连 QQ 音乐。** 安装 `qq.musaic` 后可使用访客搜索、翻页、单曲与艺人详情、艺人曲目和专辑、专辑详情与曲目以及定时歌词。无需自建服务器，插件不请求第三方解析服务。此版本没有声明账号登录或音频播放能力。

打开音乐库时，歌曲、专辑、艺人共享一批新歌速递（规则 0），按 ID 去重分页。清空搜索后恢复首页。专辑搜索从每页命中歌曲中提取专辑。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`。先在 `musaic/musaic_extension` 执行 `dart pub get`，再在 `extensions/qq` 运行以下 PowerShell 命令。仓库根目录的 [Windows 脚本](../../tool/build_windows.ps1)也默认生成直连包。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'qq.musaic'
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
| 0 | `u.y.qq.com` | 新歌速递、曲目及艺人搜索、曲目及艺人详情、艺人曲目和专辑列表、歌词 |
| 1 | `c.y.qq.com` | 专辑详情和专辑曲目 |

客户端直接发送访客 JSON 请求。搜索不需要自行设置 Cookie。曲目标识保留 MID、数字 ID 和媒体 MID。歌词优先在插件内解码 QRC，并在无逐字数据时尝试逐行 LRC。详见[平台适配](direct_source/api.dart)和[签名规则](direct_source/config.dart)。构建器将适配器与共享曲库代码合入 V1 源码包，手机无需安装 Dart SDK。

## 验证

在本插件目录运行。最后一条命令会向 QQ 音乐发起真实访客请求，其他直连测试使用模拟响应。

```powershell
dart analyze
Push-Location ../_public_catalog
try {
  dart pub get
  dart run test/direct_fixture.dart qq
  dart run test/direct_fixture.dart qq --live
} finally {
  Pop-Location
}
```

2026-12-12 在 Windows 使用 Musaic 编译器、签名包与 dart_eval 运行时直接访问平台。搜索「周杰伦」，前两页分别得到《发如雪》和《晴天》，首曲精确查询成功并取回 69 行 QRC 逐字歌词。艺人搜索、艺人详情、艺人曲目、专辑列表、专辑详情与专辑曲目均通过。测试也覆盖授权前拒绝、跨查询游标拒绝和撤权。尚未用手机实测，也未验证主应用播放。

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

1.1.1 修复 QRC 在原始响应中有 69 行，进入播放器却只剩一行的问题。XML 解析器会把属性中的换行归一为空格。现将 `LyricContent` 中的换行编码为字符引用，保留原有 XML 实体。实测《发如雪》解析出 69 行、576 个计时单元，时长 299 秒。搜索「周杰伦」第二页新增 20 首，单曲、艺人和专辑详情及曲目通过。中途一次搜索上游返回 `0/2001`，后续多轮通过，发生频率未知。此包未声明播放。

同一安装包在详情页授权后，播放器会话（`../../../musaic/lib/services/extensions/extension_session.dart`）会同步已批准的规则，撤销立即生效。新版宿主在应用内覆盖更新时保留原有相同范围的授权。曲库适配器（`../../../musaic/lib/services/extensions/extension_music_provider.dart`）已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

### 其他接入记录

- **歌词**  直连包返回原文和时间标签，暂未单独合并翻译和音译。
- **账号与播放**  当前版本只处理访客请求。播放地址的有效性、媒体授权、试听标记和实际播放需单独验收。

## 可选的旧版 SDK 中转

保留 [SDK 中转](bin/relay.dart)和原测试供对照。以下命令只用于本机 Lab 测试，输出独立文件。直连版与中转版共用插件 ID，无法同时安装。

```powershell
dart run test/runtime_fixture.dart
$origin = 'https://qq-relay.test'
$relayPackage = Join-Path $dist 'qq-relay.musaic'
dart run bin/build.dart $lab $origin $relayPackage
dart run bin/relay.dart 8790
```

Lab 调用中转包时添加 `--grant=0` 和 `--loopback=https://qq-relay.test=8790`。主应用不映射本机端口。只有使用中转版时才需要部署实际 HTTPS 服务并替换构建来源。中转版如需声明播放能力，在输出参数后追加实测可用的 HTTPS 媒体来源并单独授权。

### 1.0.0 中转版历史记录

以下保留当时的测试样本和宿主接入问题，供旧包排查。有关默认构建、权限和接入方式的描述仅适用于 1.0.0。当前直连版见文首。

测试使用实际中转、Musaic 编译器、Ed25519 签名和 dart_eval 运行时。它覆盖未授权拒绝、分页和游标隔离、精确曲目、艺人专辑、专辑曲目、合成 QRC 解码与逐字定时歌词。

本机中转已查询真实上游。`周杰伦` 的两页曲目、艺人详情与曲库、专辑及其曲目均返回结果。首条《发如雪》可按 ID 查询并取得 69 行定时歌词。《发如雪》《晴天》《枫》的访客播放请求均未取得直链，本次验收覆盖默认的曲库与歌词包。

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。签名包经 Lab 的 `--loopback` 传输连接本机中转，真实上游的搜索、单曲详情与歌词查询通过。

| 接入点 | 实际表现与影响 |
| --- | --- |
| 公共请求选项 | 当前宿主能发送已签名允许的请求头和 JSON 正文。QQ 音乐的公开 Lite 搜索与 QRC 歌词请求还会发送 `Cookie: tmeLoginType=-1`。Cookie 属于宿主管理的保留头，匿名标记也无法通过普通的 `request` 声明。 |
| SDK 复用 | QRC 入口经解码后要用 `dart:io` 的 `zlib` 解压。主应用只提供已登记依赖，但普通作者沙箱没有该 I/O 能力，也没有可注入到现有 `MusicSdk` HTTP 客户端的适配接口。现有 SDK 保留在中转进程中运行。 |
| QQ、微信和 App 扫码 | 扩展现可通过 `requestBytes` 读取图片，并以 `QrLoginChallenge.png` 显示 PNG。QQ 登录使用的 Cookie 会话、微信流程和 App WebSocket 未接通，默认包以访客身份运行。 |
| 本地验证 | Lab CLI 现可显式把签名中的中转来源映射到本机端口，或读取响应夹具。主 App 继续通过已授权的公网 HTTPS 中转访问。 |
| Windows 详情页 | 在当前 Windows Release 中，进入 QQ 音乐详情可看到开关和曲库筛选，但白色页面上的网络规则文字与分组标题难以辨认，授权时无法核对目标。建议让详情页沿用设置窗口的主题。 |
| 播放与安装 | 曲库包可通过 CLI 验签。宿主现已接入媒体下载授权，本平台未实测音频播放。 |

网络权限（`../../../musaic/musaic_extension/docs/permission-model.md`） · [原生 SDK](../../sdk/musaic_qq/lib/musaic_qq.dart)
