# 音乐源 SDK

`sdk/` 包含 7 个纯 Dart 音乐源包。它们直接实现平台请求，可在 Flutter Android、iOS 和桌面应用中导入。构建只需要 Dart 或 Flutter 工具链。

| 音乐源 | 包 | 客户端 | 登录方式 |
| --- | --- | --- | --- |
| 网易云音乐 | `musaic_netease` | `NeteaseSdk` | 网易云扫码 |
| 酷狗音乐 | `musaic_kugou` | `KugouSdk` | 酷狗扫码 |
| QQ 音乐 | `musaic_qq` | `QqMusicSdk` | QQ 音乐 App、QQ Connect、微信扫码 |
| 波点音乐 | `musaic_bodian` | `BodianSdk` | 波点扫码 |
| YouTube Music | `musaic_ytm` | `YouTubeMusicSdk` | Google OAuth |
| Spotify | `musaic_spotify` | `SpotifySdk` | Spotify OAuth |
| 汽水音乐 | `musaic_qishui` | `QishuiSdk` | 抖音扫码 |

## 在 Flutter 应用中使用

在应用的 `pubspec.yaml` 中添加所需的包，按应用所在位置调整相对路径。项目的 SDK 版本约束为 Dart 3.10 或更高版本。

```yaml
dependencies:
  musaic_netease:
    path: ../musaic-extensions/sdk/musaic_netease
```

```dart
import 'package:musaic_netease/musaic_netease.dart';

Future<Page<Track>> search() async {
  final sdk = MusicSdk();
  try {
    return await NeteaseSdk(sdk).search('周杰伦');
  } finally {
    await sdk.close();
  }
}
```

同一个 `MusicSdk` 可以供多个音乐源共享。Flutter 应用可在应用级创建它，在释放时调用 `close()`。搜索结果的 `hasMore` 和 `nextOffset` 可用于分页。使用 `capabilities()` 查询平台和 SDK 实现支持的操作。

Android 正式应用需要在 `AndroidManifest.xml` 声明 `android.permission.INTERNET`。

## 登录和会话

1. 用 `loginMethods()` 读取可选的登录方式，调用 `beginLogin()`。
2. Flutter 界面根据返回值渲染 `qrUrl` 对应的二维码、显示 `imageBytes`，或在系统浏览器打开 `browserUrl`。
3. 调用 `checkLogin(challenge.key)` 查询登录结果。若由应用接收浏览器回调，将回调 URI 传给 `completeLogin(challenge.key, callback)`。
4. 调用 `account()` 获取账号。若要跨重启保存会话，为 `MusicSdk` 注入实现了 `MusicSessionStore` 的应用安全存储，调用 `saveSession()` 和 `restoreSession()`。

YouTube Music 的匿名搜索和歌词使用 Folia 的 InnerTube 接口。登录使用 Google OAuth，桌面应用可配置 `YouTubeOAuthConfig`，由 SDK 接收本地回调。Android 或 iOS Flutter 应用可通过 Google Sign-In 请求 YouTube 的只读授权，再用 `setAccessToken()` 交给 SDK。登录后的账号和个人歌单使用 YouTube Data API。YouTube Music 音频直链在上游 provider 中也不可用。[Google 桌面 OAuth](https://developers.google.com/identity/protocols/oauth2/native-app) · [YouTube Data API 授权](https://developers.google.com/youtube/data/guides/authentication)

Spotify 使用浏览器 OAuth。若应用使用自己的 Spotify Client ID，将已登记的回调地址一并传给 `SpotifySdk`。自有 Client ID 的收藏和歌单操作通过 Spotify Web API。旧会话需要重新授权才能获得收藏和歌单写入权限。使用 `spotifyTrackPage(track)` 跳转到 Spotify 播放。

汽水音乐使用抖音扫码授权。播放接口返回可直接播放的明文资源，`AudioSource.preview` 标记试听片段。

## 接口范围

各包提供登录、会话和平台目录接口。使用 `capabilities()` 查询各音乐源的歌单编辑、创建歌单和每日推荐等能力。

- QQ 音乐提供发现、推荐电台、排行榜、喜欢歌曲、歌单和专辑收藏，以及当前账号自建歌单的创建和增删歌曲。
- 酷狗提供歌单和专辑收藏、云歌单、私人 FM 和每日推荐。酷狗 provider 的接口不含独立发现页或歌单内曲目编辑。
- 网易云提供 `canReportPlayback(track)` 和 `reportPlayback(track, ...)`。请在已登录且实际播放达到 30 秒后传入已播放秒数。接口会限制频率，并等待平台确认。

播放端可以用 `audioSource(track)` 读取直链和试听标记，或在配置 `cacheDirectory` 后用 `fetchAudio(track)` 获取本地文件。

在仓库根目录运行 `dart run sdk/musaic_qq/test/library_fixture.dart`，可用模拟请求检查 QQ 音乐歌单写入、切换账号、收藏分页和电台降级行为。

## 来源

Dart SDK 以 Folia-rust 的 provider 为参考。移植代码保留 Folia 的 AGPL-3.0 许可证。[Folia-rust provider 源码](https://github.com/Techuouo520/Folia-rust/tree/8ad439f92a635ad1873e3f676951f774e2a85279/crates/folia-omni/src/providers) · [AGPL-3.0 许可证](LICENSE)
