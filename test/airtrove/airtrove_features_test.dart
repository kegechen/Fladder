import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/airtrove/lan_cache_service.dart';
import 'package:fladder/airtrove/playback_source_provider.dart';
import 'package:fladder/airtrove/remote_keyboard_server.dart';
import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';

void main() {
  group('Airtrove Jellyfin AuthenticateByName compatibility', () {
    test('parses Airfin UserPolicy without AuthenticationProviderId / PasswordResetProviderId', () {
      final auth = AuthenticationResult.fromJson({
        'User': {
          'Name': 'tester',
          'ServerId': 'srv-1',
          'Id': 'u-1',
          'HasPassword': true,
          'HasConfiguredPassword': true,
          'HasConfiguredEasyPassword': false,
          'EnableAutoLogin': false,
          'Policy': {
            'IsAdministrator': true,
            'IsHidden': false,
            'IsDisabled': false,
            'EnableAllFolders': true,
            'EnabledFolders': <String>[],
            'EnableMediaPlayback': true,
            'EnableVideoPlaybackTranscoding': false,
            'EnableAudioPlaybackTranscoding': false,
            'EnablePlaybackRemuxing': false,
            'EnableRemoteAccess': true,
          },
          'Configuration': {
            'PlayDefaultAudioTrack': true,
            'DisplayMissingEpisodes': false,
            'HidePlayedInLatest': true,
            'RememberAudioSelections': true,
            'RememberSubtitleSelections': true,
            'EnableNextEpisodeAutoPlay': true,
          },
        },
        'SessionInfo': {
          'Id': 'sess-1',
          'UserId': 'u-1',
          'UserName': 'tester',
          'Client': 'Airtrove Player',
          'DeviceName': 'Android',
          'DeviceId': 'dev-1',
          'ApplicationVersion': '0.12.1',
          'IsActive': true,
          'SupportsRemoteControl': false,
        },
        'AccessToken': 'tok-123',
        'ServerId': 'srv-1',
      });
      expect(auth.accessToken, 'tok-123');
      expect(auth.user?.name, 'tester');
      expect(auth.user?.policy?.authenticationProviderId, '');
      expect(auth.user?.policy?.passwordResetProviderId, '');

      final withExplicitNulls = UserPolicy.fromJson({
        'AuthenticationProviderId': null,
        'PasswordResetProviderId': null,
      });
      expect(withExplicitNulls.authenticationProviderId, '');
      expect(withExplicitNulls.passwordResetProviderId, '');

      final standard = UserPolicy.fromJson({
        'AuthenticationProviderId': 'Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider',
        'PasswordResetProviderId': 'Jellyfin.Server.Implementations.Users.DefaultPasswordResetProvider',
      });
      expect(standard.authenticationProviderId, 'Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider');
      expect(standard.passwordResetProviderId, 'Jellyfin.Server.Implementations.Users.DefaultPasswordResetProvider');
    });
  });

  group('playback_source_provider classification', () {
    test('detects RFC1918 LAN direct play vs cloud redirect vs server stream', () {
      expect(isPrivateLanHost('192.168.50.10'), isTrue);
      expect(isPrivateLanHost('10.0.0.5'), isTrue);
      expect(isPrivateLanHost('172.16.1.8'), isTrue);
      expect(isPrivateLanHost('172.32.1.8'), isFalse);
      expect(isPrivateLanHost('198.51.100.10'), isFalse);

      final orig = Uri.parse('https://jf.example.test/Videos/1/stream');
      final lanRedirect = Uri.parse('http://192.168.50.10:18920/lan/v1/stream/tok/movie.mkv');
      final cloudRedirect = Uri.parse('https://cdn.cloud.example.test/movie.mkv');

      expect(classifyResolvedUrl(orig, lanRedirect).kind, PlaybackSourceKind.lanDirect);
      expect(classifyResolvedUrl(orig, cloudRedirect).kind, PlaybackSourceKind.cloudDirect);
      expect(classifyResolvedUrl(orig, null).kind, PlaybackSourceKind.serverStream);
    });

    test('probePlaybackSource returns lanDirect on 302 without draining response body', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://192.168.50.10:18920/lan/v1/stream/tok/ep1.mkv',
        );
        await req.response.close();
      });

      final info = await probePlaybackSource('http://127.0.0.1:${server.port}/Videos/1/stream');
      expect(info.kind, PlaybackSourceKind.lanDirect);
    });
  });

  group('lan_cache_service parsing', () {
    test('extracts TMDB ID case-insensitively and formats prefetch summary', () {
      expect(extractTmdbId({'Tmdb': '219799'}), 219799);
      expect(extractTmdbId({'tmdb': 12345}), 12345);
      expect(extractTmdbId({'Imdb': 'tt123'}), isNull);

      final res = LanCachePrefetchResult.fromJson({
        'totalMatched': 5,
        'queued': 3,
        'skippedCached': 2,
        'skippedActive': 0,
        'skippedTooLarge': 0,
        'skippedUnsupported': 0,
        'truncated': false,
      });
      expect(res.toChineseSummary(), contains('已加入局域网缓存队列 3 个文件'));
      expect(res.toChineseSummary(), contains('另有 2 个已在局域网缓存'));
    });

    test('parses node status payload', () {
      final node = LanCacheNodeStatus.fromJson({
        'downloaderId': 'dl-1',
        'online': true,
        'lanServe': true,
        'lanUrl': 'http://192.168.50.10:18920',
        'cacheUsedBytes': 2 * 1024 * 1024 * 1024,
        'cacheMaxBytes': 200 * 1024 * 1024 * 1024,
        'cachedCount': 12,
        'active': [{}],
        'queued': [{}, {}],
      });
      expect(node.online, isTrue);
      expect(node.cachedCount, 12);
      expect(node.activeCount, 1);
      expect(node.queuedCount, 2);
      expect(formatBytesGiB(node.cacheUsedBytes), '2.00 GB');
    });

    test('rejects invalid base URL cleanly', () async {
      final client = AirtroveLanCacheClient(baseUrl: 'not-a-url', apiKey: 'atk_demo');
      addTearDown(client.close);
      await expectLater(
        () => client.fetchStatus(),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('RemoteKeyboardServer', () {
    test('enforces token auth, redacts password focus snapshots, and relays commands', () async {
      final received = Completer<RemoteKeyboardCommand>();
      var clientCount = 0;
      final server = RemoteKeyboardServer(
        onCommand: (cmd) {
          if (!received.isCompleted) received.complete(cmd);
        },
        onClientsChanged: (count) => clientCount = count,
      );
      addTearDown(() async => server.stop());

      final started = await server.start(preferredPort: 0);
      expect(started, isTrue);
      expect(server.port, greaterThan(0));
      expect(server.token, isNotEmpty);

      final httpClient = HttpClient();
      addTearDown(() => httpClient.close(force: true));

      // 1. Missing token -> 403
      final badReq = await httpClient.get('127.0.0.1', server.port, '/');
      final badRes = await badReq.close();
      await badRes.drain<void>();
      expect(badRes.statusCode, HttpStatus.forbidden);

      // 2. Valid token -> 200 HTML
      final okReq = await httpClient.get('127.0.0.1', server.port, '/?t=${server.token}');
      final okRes = await okReq.close();
      final html = await utf8.decoder.bind(okRes).join();
      expect(okRes.statusCode, HttpStatus.ok);
      expect(html, contains('电视遥控键盘'));

      // 3. Set password focus before WS connects; ensure plaintext is redacted and focusId included.
      server.updateFocus(
        const RemoteFocusSnapshot(
          active: true,
          focusId: 7,
          label: '密码',
          value: 'secret-app-password',
          isPassword: true,
          length: 19,
        ),
      );

      final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}/ws?t=${server.token}');
      addTearDown(() async => ws.close());

      final firstMsg = jsonDecode(await ws.firstWhere((_) => true) as String) as Map<String, dynamic>;
      expect(firstMsg['type'], 'focus');
      expect(firstMsg['focusId'], 7);
      expect(firstMsg['label'], '密码');
      expect(firstMsg['isPassword'], isTrue);
      expect(firstMsg['value'], '');
      expect(firstMsg['length'], 19);
      expect(clientCount, 1);

      // 4. Send command from phone -> TV
      final ws2 = await WebSocket.connect('ws://127.0.0.1:${server.port}/ws?t=${server.token}');
      addTearDown(() async => ws2.close());
      ws2.add(jsonEncode({'type': 'set_text', 'text': 'https://jf.example.test', 'submit': true}));

      final cmd = await received.future.timeout(const Duration(seconds: 3));
      expect(cmd.type, 'set_text');
      expect(cmd.text, 'https://jf.example.test');
      expect(cmd.submit, isTrue);
    });
  });
}
