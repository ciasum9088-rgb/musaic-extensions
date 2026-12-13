# YouTube Music 扩展

1.2.0 从访客首页读取歌曲、专辑和艺人，在同一插件实例内共享首批数据。清空关键词后恢复首页。服务在当前地区不可用时，首页、歌曲搜索、专辑和歌词可能没有内容。单曲链接与艺人检索独立请求。

可以在曲目搜索框内粘贴 `https://music.youtube.com/watch?v=5NV6Rdv1a3I`、YouTube 的 watch 链接或 `youtu.be` 短链接。只取视频 ID，调用 `next` 精确查询，不把分享参数提交给搜索接口。

扩展直接连接 YouTube Music 的访客端点，提供曲目、艺人和专辑查询，以及上游提供的时间轴或纯文本歌词。曲目搜索支持翻页，曲库支持按曲目、艺人和专辑 ID 查找。签名包只请求 `music.youtube.com` 的三个精确 POST 路径，无需部署中转。

## 构建与安装

同级放置 `musaic` 和 `musaic-extensions`，先在 `musaic/musaic_extension` 运行 `dart pub get`。以下 PowerShell 命令在 `extensions/ytm` 执行。直接将 `source/` 交给 Lab 构建，安装后在详情页授权规则 0。

```powershell
dart pub get
$lab = (Resolve-Path ../../../musaic/musaic_extension).Path
$dist = (New-Item -ItemType Directory -Force ../../dist).FullName
$package = Join-Path $dist 'ytm.musaic'
$source = (Resolve-Path ./source).Path
Push-Location $lab
try {
  dart run bin/extension.dart build $source $package
  dart run bin/extension.dart inspect $package
} finally {
  Pop-Location
}
```

Lab 自动创建并复用 `%USERPROFILE%\.musaic\keys\plugin-ytm.key`。只分发 V1 源码包。在 Windows Musaic 的「设置 → 实验室」开启「音乐源拓展」后选择「从.musaic安装」。首次安装记录包内公钥，同 ID 更新须沿用原私钥。打包与密钥备份（`../../../musaic/musaic_extension/docs/extension-development.md`）

## 验证

```powershell
dart analyze
dart run test/runtime_fixture.dart
dart run test/runtime_fixture.dart ../../dist/ytm.musaic --live
```

本地测试走真实编译、Ed25519 签名与验签、宿主授权和 dart_eval。注入传输验证签名规则内的请求方法、请求头和正文，覆盖未授权拒绝、同页切片、上游游标、跨查询游标拒绝、单曲、艺人、专辑、定时歌词和纯文本回退。`--live` 改用宿主原有传输，按端点输出实际结果。

`--live` 对指定的签名安装包逐项调用真实服务，独立 Lab 默认直连。任一必测项失败或结果为空，退出状态为非零。系统代理和播放器集成请用 [Windows 复测脚本](../../tool/test_windows.ps1)。

## Musaic 开发体验报告

2026-12-12 实测 Windows 已安装的 1.1.1 签名包。直连时 TLS 握手中断。测试进程在 Musaic 内单独打开系统代理后，`next` 能按 ID 和链接查到 Daft Punk 的《Get Lucky》。两次艺人搜索分别有 4 和 5 个结果，艺人详情正确，播放器能打开单曲链接。

**仍未通过**　同一访客环境使用「Daft Punk」搜索，曲目数、艺人页专辑数和样本歌词行数均为 0。检查真实响应，只返回艺人、个人资料、社区歌单等筛选，没有歌曲筛选，艺人页只有歌单。对照 Folia-rust 的歌曲筛选参数也没有结果。歌词页没有可用正文。上述项目仍计为失败，不以 HTTP 200 或模拟响应代替。

| 接入点 | 实际表现与影响 |
| --- | --- |
| 签名网络选项 | 使用手册已注明请求头、正文与响应选项。YouTube Music 以同一条授权规则声明 JSON POST 所需的头和正文。 |
| 网络与代理 | Musaic 会话（`../../../musaic/lib/services/extensions/extension_session.dart`） 按签名包共享授权，详情页可选择系统代理，Windows 和 macOS 默认关闭。实测 Windows HTTP CONNECT 可用，macOS 未实机验证。 |
| 响应大小 | 已声明 512 KiB 上限，移动端歌词查询仅取 `contents`，避免读取无关框架数据。 |
| SDK 复用 | `musaic_ytm` 依赖 `dart:io`、原生 HTTP 客户端和 OAuth 回调监听。主应用只提供已登记依赖。本扩展通过 `ExtensionContext` 发请求，并在扩展入口解析公开端点的响应。 |
| 登录与播放 | 当前 Musaic OAuth 使用固定的 `com.deskbtm.musaic.extension://oauth/callback`，本次未接入 Google 账号与私有歌单。Google 的原生授权按 Android、iOS 和桌面提供不同回调方式。上游 SDK 也没有完整音频直链，本包只声明曲库和歌词。 |

Musaic 网络权限模型（`../../../musaic/musaic_extension/docs/permission-model.md`） · 作者构建配置（`../../../musaic/musaic_extension/docs/dart-configuration.md`） · [Google 原生应用 OAuth](https://developers.google.com/identity/protocols/oauth2/native-app)
