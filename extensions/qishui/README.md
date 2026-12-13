# 汽水音乐扩展

汽水 1.2.0 通过 Musaic 网络桥直连访客接口，支持曲目与艺人搜索、单曲与艺人详情、艺人热门曲目和定时歌词。搜索游标记录服务端批次及批内位置。艺人曲库按上游首批最多 50 首分页。默认包不需要部署中转。

打开音乐库时，歌曲、艺人共享一批访客推荐（规则 2），按 ID 去重分页。清空搜索后恢复首页。未开启推荐权限时，首页使用已有搜索权限查询「华语流行」。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`，先在 `musaic/musaic_extension` 运行 `dart pub get`。以下 PowerShell 命令在 `extensions/qishui` 执行。直接将 `direct_source/` 交给 Lab 构建，安装后在详情页授权规则 0（获取访客令牌）和规则 1（查询曲库及歌词）。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'qishui.musaic'
$source = (Resolve-Path ./direct_source).Path
Push-Location $lab
try {
  dart run bin/extension.dart build $source $package
  dart run bin/extension.dart inspect $package
} finally {
  Pop-Location
}
```

Lab 自动创建并复用 `%USERPROFILE%\.musaic\keys\plugin-qishui.key`。只分发 V1 源码包。在 Windows Musaic 的「设置 → 实验室」开启「音乐源拓展」后选择「从.musaic安装」。首次安装记录包内公钥，同 ID 更新须沿用原私钥。打包与密钥备份（`../../../musaic/musaic_extension/docs/extension-development.md`）

## 验证

```powershell
dart analyze
dart run test/runtime_fixture.dart ../../dist/qishui.musaic
dart run test/runtime_fixture.dart ../../dist/qishui.musaic --live
```

第一条运行时命令使用模拟传输，覆盖授权拒绝、访客令牌过期重试、384 KiB 以上的响应、跨页游标、曲库和 KRC 逐字时间转换。第二条通过签名包直接请求真实上游。Windows 上搜索「周杰伦」前两页依次取得《发如雪（杰伦）》和《蜗牛》，首曲可按 ID 查询，歌词为 12 行。艺人详情和热门曲目也可读取。

## 可选中转

保留 `bin/relay.dart` 和 `bin/build.dart` 供需要 SDK 中转的部署使用。以同级 Lab 路径 `$lab` 和输出目录 `$dist` 执行以下命令。主应用中使用中转时要换成实际的公网 HTTPS 来源。`.test` 仅供 Lab 测试。两种包共用一个插件 ID，安装时互相替换。

```powershell
dart run test/runtime_fixture.dart
dart run bin/build.dart $lab 'https://qishui-relay.test' (Join-Path $dist 'qishui-relay.musaic')
dart run bin/relay.dart 8791
```

## Musaic 开发体验报告

### 2026-12-12 Windows 播放器复测

实测搜索「周杰伦」前两页各 20 首，第二页新增 20 首。首曲《发如雪（杰伦）》时长 112,640 毫秒，宿主解析出 12 行 YRC、113 个计时单元。艺人详情与 10 首关联曲目通过。规则 0 只用于取得访客令牌，令牌有效时撤销该规则不会中断已有查询。撤销曲库规则 1 后，播放器的新请求立即被拒绝。此包不支持专辑或播放。

同一安装包在详情页授权后，播放器会话（`../../../musaic/lib/services/extensions/extension_session.dart`）会同步已批准的规则，撤销立即生效。新版宿主在应用内覆盖更新时保留原有相同范围的授权。曲库适配器（`../../../musaic/lib/services/extensions/extension_music_provider.dart`）已保留歌曲时长。Windows 和 macOS 的系统代理开关按插件保存，默认关闭。本次使用 Windows 已安装签名包，由真实宿主发起访客请求。[复测脚本](../../tool/test_windows.ps1)

### 其他接入记录

2026-12-12 在 Windows 打包并验签 V1 源码包。主应用的 `ExtensionFiles`、`ExtensionLibrary` 和实验室组件测试已确认安装后可重新加载、列出和选择。直连和本机中转均通过搜索、精确查询和歌词实测。

| 接入点 | 实际表现与影响 |
| --- | --- |
| 直接请求与正文上限 | 默认 256 KiB 无法覆盖此前约 384 KB 的搜索样本。曲库和推荐 POST 规则的上限为 1 MiB，访客令牌 GET 使用默认值。Windows 直连已能解析搜索与艺人热门曲目。 |
| 歌词格式 | 对照 Folia-rust 的 `qishui/library.rs`，接口可返回 KRC 或 LRC。此次真实样本为 KRC，模拟传输覆盖两种格式。Musaic 暂不接受 KRC 原文，插件将相对词时间转换成 YRC 绝对时间。LRC 直接提交。直连版暂未合并单独的译文。 |
| 抖音扫码与凭据交换 | 扫码契约已支持服务端 PNG。请求规则可声明读取 `bd-ticket-guard-server-data`。默认包仍走访客身份，真实图片格式、票据交换及会话恢复尚未通过签名直连验收。 |
| 真实上游调试 | Lab CLI 的 `--loopback` 可将已签名的 HTTPS 来源映射到本机中转端口，`--mock` 可测试响应体积和错误条件。只有选用中转版时，主应用才需要可公开访问的 HTTPS 中转。 |
| 播放与安装 | 访客样本未取得明文地址，默认包只声明曲库和歌词。宿主现已接入媒体下载授权，本平台未实测音频播放。 |

参见作者开发指南（`../../../musaic/musaic_extension/docs/extension-development.md`）、网络权限（`../../../musaic/musaic_extension/docs/permission-model.md`）和[汽水音乐 SDK](../../sdk/musaic_qishui/lib/musaic_qishui.dart)。
