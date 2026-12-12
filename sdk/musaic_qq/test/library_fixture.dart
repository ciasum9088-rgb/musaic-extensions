import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_qq/musaic_qq.dart';

Future<void> main() async {
  await _verify(
    'created directory ids remain editable using numeric song ids',
    () async {
      final added = <JsonObject>[];
      final provider = _provider((method, params) async {
        switch (method) {
          case 'AddPlaylist':
            expect(params['dirName'], 'Road trip');
            return _reply({
              'result': {'tid': 0, 'dirId': 12},
            });
          case 'GetPlaylistByUin':
            expect(params['uin'], '42');
            return _reply({
              'v_playlist': [
                {'tid': 800, 'dirId': 12, 'dirType': 0},
              ],
            });
          case 'AddSonglist':
            added.add(params);
            return _reply({});
          default:
            fail('Unexpected request: $method');
        }
      });

      final playlist = await provider.createPlaylist('Road trip');
      expect(playlist.id, 'dir-12');
      expect(playlist.owned, true);
      await provider.updatePlaylistTracks(playlist, [
        'mid-123-media',
        '123',
        'another-456-',
      ], add: true);
      await provider.likeSong('mid-123-media', liked: true);
      expect(added, [
        {
          'dirId': 12,
          'v_songInfo': [
            {'songId': 123, 'songType': 0},
            {'songId': 456, 'songType': 0},
          ],
        },
        {
          'dirId': 201,
          'v_songInfo': [
            {'songId': 123, 'songType': 0},
          ],
        },
      ]);
    },
  );

  await _verify(
    'account switch between directory lookup and write stops the edit',
    () async {
      final requested = Completer<void>();
      final response = Completer<http.Response>();
      final provider = _provider((method, params) async {
        if (method != 'GetPlaylistByUin') {
          fail('Attempted to write after the account changed: $method');
        }
        requested.complete();
        return response.future;
      });

      final update = provider.updatePlaylistTracks(
        const Collection(
          provider: 'qq',
          id: '800',
          kind: CollectionKind.playlist,
        ),
        ['mid-123-media'],
        add: false,
      );
      final verification = update.then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await requested.future;
      provider.importSession(_session('99'));
      response.complete(
        _reply({
          'v_playlist': [
            {'tid': 800, 'dirId': 12},
          ],
        }),
      );
      final failure = await verification;
      if (failure is! MusicSdkException || failure.code != 'signedOut') {
        fail('The playlist update was not stopped after the account changed');
      }
    },
  );

  await _verify(
    'likes paginate by raw rows even when a row is incomplete',
    () async {
      final offsets = <int>[];
      final provider = _provider((method, params) async {
        expect(method, 'CgiGetDiss');
        expect(params['dirid'], 201);
        final offset = params['song_begin'] as int;
        offsets.add(offset);
        return _reply({
          'total_song_num': 3,
          'songlist': offset == 0
              ? [
                  _song,
                  {'title': 'Missing mid'},
                ]
              : [
                  {'mid': 'second', 'id': 124, 'title': 'Other song'},
                ],
        });
      });
      expect(await provider.likedSongIds(), ['track-123-', 'second-124-']);
      expect(offsets, [0, 2]);
    },
  );

  await _verify(
    'radio preserves available sections when one request fails',
    () async {
      final provider = _provider((method, params) async {
        return switch (method) {
          'GetRecommendFeed' => _reply({
            'List': [
              {
                'Playlist': {
                  'basic': {
                    'tid': 800,
                    'title': 'Radio playlist',
                    'cover': {'default_url': '//y.gtimg.cn/cover.jpg'},
                  },
                },
              },
            ],
          }),
          'get_radio_track' => _reply({
            'tracks': [_song],
          }),
          'uniform_get_Dissinfo' => _reply({}, code: 500),
          _ => fail('Unexpected request: $method'),
        };
      });
      final feed = await provider.radioFeed();
      expect(feed.partial, true);
      expect(feed.dailySongs, []);
      expect(feed.personalFm.single.id, 'track-123-');
      expect(feed.recommended.single.coverUrl, 'https://y.gtimg.cn/cover.jpg');
      expect(feed.recommended.single.owned, false);
    },
  );
}

final _clients = <({MusicSdk sdk, MockClient http})>[];

Future<void> _verify(String name, Future<void> Function() run) async {
  try {
    await run();
    print('PASS $name');
  } finally {
    for (final client in _clients) {
      await client.sdk.close();
      client.http.close();
    }
    _clients.clear();
  }
}

Never fail(String message) => throw StateError(message);

void expect(Object? actual, Object? expected) {
  if (jsonEncode(actual) != jsonEncode(expected)) {
    fail('Expected $expected, received $actual');
  }
}

const _song = {'mid': 'track', 'id': 123, 'title': 'Song'};

JsonObject _session(String user) => {
  'device': {
    'android_id': 'fixture',
    'imei': '123456789012345',
    'fingerprint': 'fixture',
    'open_udid': 'fixture',
    'proc_version': 'fixture',
    'qimei': 'fixture',
    'qimei36': 'fixture',
    'qimei_saved_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    'session_uid': 'fixture',
    'session_sid': 'fixture',
  },
  'credential': {'musicid': user, 'musickey': 'test-key', 'login_type': 2},
};

QqMusicSdk _provider(
  Future<http.Response> Function(String, JsonObject) respond,
) {
  final client = MockClient((request) {
    expect(request.url.host, 'u.y.qq.com');
    final body = jsonDecode(request.body) as JsonObject;
    final rpc = body['req_0'] as JsonObject;
    return respond(rpc['method'] as String, rpc['param'] as JsonObject);
  });
  final sdk = MusicSdk(httpClient: client);
  _clients.add((sdk: sdk, http: client));
  return QqMusicSdk(sdk)..importSession(_session('42'));
}

http.Response _reply(JsonObject data, {int code = 0}) => http.Response(
  jsonEncode({
    'code': 0,
    'req_0': {'code': code, 'data': data},
  }),
  200,
);
