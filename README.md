# Musaic 音乐源扩展

## 封面协议

七个音乐源均声明 `MusicCapability.artwork`。公开目录通过 `extra.artwork` 交付 `ArtworkReference`。宿主续取时，插件按资源 ID 重新请求详情，只有版本和规格一致才返回最新地址。波点公开歌单会重新查询推荐列表，私人歌单只提供账号范围内的地址。

Spotify 使用图片 ID 标记版本。其余六个源以图片路径标记版本，忽略查询参数中的临时签名。路径变化时需刷新目录。同一路径原地替换的图片无法仅凭路径区分。路径为空或编码后超过协议的 256 字符上限时，保留原图片地址，不支持续取。中转服务内部的 `artworkUrl` 字段保持不变。


## macOS 打包与安装

将 `musaic` 和 `musaic-extensions` 放在同一个父目录，使用 Musaic 指定的 Flutter（包含 Dart）版本，见 `../musaic/mise.toml`。如果使用 mise，可在 `musaic` 目录执行 `mise install`，并确认终端中 `dart --version` 可用。

在 `musaic-extensions` 仓库根目录执行：

```bash
./tool/build_macos.sh
```

如果 Dart 仅通过 mise 管理，也可从 `musaic-extensions` 根目录执行 `cd ../musaic && mise exec -- ../musaic-extensions/tool/build_macos.sh`。

脚本会自动准备 Dart 依赖，构建默认直连包、Spotify Token 登录版和 YouTube Music 访客版，逐个验签，生成 `dist/` 下的七个文件：`bodian.musaic`、`spotify.musaic`、`ytm.musaic`、`netease.musaic`、`kugou.musaic`、`qq.musaic`、`qishui.musaic`。也可以指定其他输出目录，例如 `./tool/build_macos.sh ./dist/custom`。

签名私钥保存在 `~/.musaic/keys/plugin-<id>.key`，首次打包自动生成。后续更新必须沿用原私钥，请单独备份，仅分发 `.musaic` 文件。

在 Musaic 的「设置 → 实验室」打开「音乐源拓展」，按提示确认后用「从.musaic安装」选择 `dist/` 中的文件。安装后在插件详情页按需授权并查询。

## Windows 打包与安装

同级检出 `musaic` 和 `musaic-extensions`，使用 Musaic 指定的 Dart 和 Flutter 版本（`../musaic/mise.toml`）。先在 `musaic/musaic_extension` 目录执行 `dart pub get`，再回到 `musaic-extensions` 根目录执行以下 PowerShell 命令。脚本调用同级 Lab 的 V2 源码打包器并逐个验签，输出到 `dist/`。

```powershell
.\tool\build_windows.ps1
```

在 Musaic 的「设置 → 实验室」打开「音乐源拓展」，按提示确认后用「从.musaic安装」选择文件。点击已安装项，在详情页按需授权并查询。首次安装固定该 ID 的公钥，后续更新复用 `%USERPROFILE%\.musaic\keys\plugin-<id>.key`。只分发 `.musaic`，请单独备份私钥。宿主打包文档（`../musaic/musaic_extension/docs/extension-development.md`） · 安装说明（`../musaic/musaic_extension/docs/usage.md`）

七个包均内置签名 PNG，实验室和音乐源列表可离线显示。波点、酷狗、网易云、汽水、QQ 音乐及 Spotify 使用 [Folia-rust 的平台图标](https://github.com/Techuouo520/Folia-rust/tree/8ad439f92a635ad1873e3f676951f774e2a85279/assets/platforms)，YouTube Music 使用[官方站点图标](https://music.youtube.com/img/favicon_144.png)。

## 默认包与开发体验报告

**QQ 音乐、网易云音乐和酷狗音乐从 1.1.0 起默认直连。** 安装 `dist/` 中的签名文件即可使用访客曲库和歌词，无需部署服务或配置 `--loopback`。请沿用原密钥签名，通过新版 Musaic 内的安装入口覆盖更新。三个默认包均未声明播放和账号能力。

## 直连曲库与更新

QQ、网易云、酷狗和汽水 1.2.0 打开音乐库时分别展示新歌速递、推荐新歌、日推和访客推荐。歌曲、艺人及支持的专辑标签共享本次会话的首批数据，按 ID 去重并分页。清空关键词后回到这一批内容。QQ、网易云和酷狗的专辑搜索从每页命中歌曲提取专辑。

新版 Musaic 在应用内覆盖安装同一签名公钥、同一 ID 的插件时保留原有设置和已批准的相同网络范围。新接口默认关闭。网易云规则 1、酷狗规则 4、汽水规则 2 分别用于获取推荐。只保留原搜索权限时，这三个插件用「华语流行」的搜索结果填充首页。汽水还需要原有的访客令牌权限。QQ 新歌沿用规则 0。

Spotify 1.3.0 访客可粘贴公开链接，登录后可在「我的」和画布查看收藏歌曲、专辑和只读歌单。YouTube Music 1.2.0 从访客首页读取曲库，内容受当前地区服务可用性限制。

### 2026-12-13 macOS 宿主测试

使用临时安装目录，六个旧签名包分别覆盖更新并重开。选中来源、代理、原授权、插件和账号范围的数据均保留，新增规则保持关闭。Spotify 使用模拟令牌和账号。

QQ、网易云、酷狗和汽水通过播放器 Provider 访问真实访客服务，首页各返回 20 首歌，前四张封面全部下载和解码成功。网易云、酷狗和汽水仅保留旧授权时也通过了同一组检查。Spotify 的四类公开链接和 YouTube Music 的单曲链接可读取元数据与封面。当前线路下 YouTube Music 提示地区不可用，首页、关键词搜歌、专辑和歌词仍为空。

## Windows 历史验证

以下为 Windows 本机验证范围。每个插件的 README 包含构建命令、实测结果和宿主接入问题。

| 插件 | 默认构建 | 已验证与限制 |
| --- | --- | --- |
| [波点](extensions/bodian/README.md) | 直连 | 1.1.1 修复分页。63 行逐字歌词，试听解码 29.062 秒，扫码至等待和取消。 |
| [网易云](extensions/netease/README.md) | 直连 | 单曲、艺人、专辑和 33 行带时间戳的 LRC。 |
| [QQ 音乐](extensions/qq/README.md) | 直连 | 1.1.1 修复 QRC 在宿主解析时丢失换行的问题。69 行、576 个计时单元。 |
| [酷狗](extensions/kugou/README.md) | 直连 | 单曲、艺人、专辑及 KRC 转 YRC，69 行、569 个计时单元。 |
| [汽水](extensions/qishui/README.md) | 直连 | 单曲、艺人和 12 行逐字歌词。无专辑或音频能力。 |
| [Spotify](extensions/spotify/README.md) | 公开链接和 Token 登录 | 1.2.0 在系统代理下验证曲目、艺人、专辑、歌单及封面地址。账号操作仅模拟。 |
| [YouTube Music](extensions/ytm/README.md) | 访客 | 1.1.1 在系统代理下可按链接查询单曲并检索艺人。样本的关键词搜歌、专辑列表和歌词仍为空。 |

## Windows 真机访客复测

先安装与 `dist/` 指纹一致的包。同级 Musaic 需完成 Flutter 依赖准备。波点解码检查需要 Visual Studio C++ 桌面开发工具和 Windows SDK。

```powershell
.\tool\test_windows.ps1 -Ids bodian,netease,qq,kugou,qishui
.\tool\test_windows.ps1 -Ids spotify,ytm
```

[脚本](tool/test_windows.ps1)通过真实 Musaic 服务打开 Windows 安装目录中的签名包。测试仅在内存中选择音源和授予规则，不读取账号，不改实际偏好。使用真实 HTTP、播放器曲库、歌词解析器及 Windows Media Foundation。测试只解码试听，不通过扬声器播放。缺少预期数据会返回非零状态。平台内容和网络情况会改变结果。

访客测试沿用宿主的系统代理设置。

## 验证三家直连包

完成构建后在仓库根目录运行以下命令。`direct_fixture.dart` 默认使用模拟响应，加上 `--live` 后会向三个音乐平台发送访客查询「周杰伦」。两种模式均验签、编译并运行实际签名包，检查授权前拒绝、首页翻页、共享推荐、清空搜索、精确查歌、歌词、艺人、专辑和撤权。`lyric_inflate_fixture.dart` 在本地检查歌词解压、校验和与输出上限。需要单独验证一个平台时，可在 `direct_fixture.dart` 命令末尾加 `qq`、`netease` 或 `kugou`。

```powershell
Push-Location extensions/_public_catalog
try {
  dart pub get
  dart run test/direct_fixture.dart
  dart run test/direct_fixture.dart --live
  dart run test/lyric_inflate_fixture.dart
} finally {
  Pop-Location
}
```

Musaic 现在按安装包指纹同步详情、播放器和歌词会话的网络授权。撤销立即生效。应用外替换文件不会自动继承权限。

## 可选中转和 Spotify 应用

只有显式指定 `-RelayOrigins` 的音乐源会构建成中转版。下面的域名是示例，需替换为实际部署的 HTTPS 来源。中转版和直连版共用插件 ID，安装任一版本会替换另一版本。若同时保留两份产物，请将中转版输出到单独目录。Lab 的 `.test` 域名只适用于命令行配合 `--loopback` 的本机联调。

```powershell
$relays = @{
    netease = 'https://netease.example.org'
    kugou = 'https://kugou.example.org'
    qq = 'https://qq.example.org'
}
.\tool\build_windows.ps1 -RelayOrigins $relays -OutputDirectory .\dist\relay
```

Spotify 公开链接可免登录查询，账号功能默认使用 Token 登录。可用 `-SpotifyClientId` 指定公开 Client ID 构建 PKCE 版。如需单独指定 Dart 路径，传入 `-Dart`。本次 Windows 验证在 PowerShell 当前会话中设置了 `$env:PUB_HOSTED_URL = 'https://pub.dev'`。依赖已缓存时，可传入 `-Offline` 让 `pub get` 使用本地缓存。详见[构建脚本](tool/build_windows.ps1)和[原生 SDK 说明](sdk/README.md)。
