import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/providers/video_player_provider.dart';

enum PlaybackSourceKind {
  unknown,
  lanDirect,
  cloudDirect,
  serverStream,
}

class PlaybackSourceInfo {
  const PlaybackSourceInfo({
    required this.kind,
    this.resolvedHost = '',
  });

  final PlaybackSourceKind kind;
  final String resolvedHost;

  String get label => switch (kind) {
        PlaybackSourceKind.lanDirect => '局域网直连',
        PlaybackSourceKind.cloudDirect => '云盘直连',
        PlaybackSourceKind.serverStream => '服务器流',
        PlaybackSourceKind.unknown => '',
      };
}

bool isPrivateLanHost(String host) {
  final trimmed = host.trim().toLowerCase();
  if (trimmed.isEmpty) return false;
  if (trimmed == 'localhost' || trimmed == '::1' || trimmed.endsWith('.local') || trimmed.endsWith('.lan')) {
    return true;
  }
  final parsed = InternetAddress.tryParse(trimmed);
  if (parsed == null) return false;
  if (parsed.isLoopback) return true;
  if (parsed.type == InternetAddressType.IPv4) {
    final b = parsed.rawAddress;
    if (b.length != 4) return false;
    if (b[0] == 10) return true;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    return false;
  }
  if (parsed.type == InternetAddressType.IPv6) {
    final b = parsed.rawAddress;
    if (b.length != 16) return false;
    return (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80);
  }
  return false;
}

PlaybackSourceInfo classifyResolvedUrl(Uri originalUri, Uri? redirectedUri) {
  final target = redirectedUri ?? originalUri;
  final host = target.host;
  final path = target.path.toLowerCase();
  if (path.startsWith('/lan/v1/stream/') || isPrivateLanHost(host)) {
    if (redirectedUri != null || path.startsWith('/lan/v1/stream/')) {
      return PlaybackSourceInfo(kind: PlaybackSourceKind.lanDirect, resolvedHost: host);
    }
    return PlaybackSourceInfo(kind: PlaybackSourceKind.serverStream, resolvedHost: host);
  }
  if (redirectedUri != null && redirectedUri.host.toLowerCase() != originalUri.host.toLowerCase()) {
    return PlaybackSourceInfo(kind: PlaybackSourceKind.cloudDirect, resolvedHost: host);
  }
  return PlaybackSourceInfo(kind: PlaybackSourceKind.serverStream, resolvedHost: host);
}

Future<PlaybackSourceInfo> probePlaybackSource(String? rawUrl) async {
  if (rawUrl == null || rawUrl.trim().isEmpty || kIsWeb) {
    return const PlaybackSourceInfo(kind: PlaybackSourceKind.unknown);
  }
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || !uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return const PlaybackSourceInfo(kind: PlaybackSourceKind.unknown);
  }
  if (uri.path.toLowerCase().startsWith('/lan/v1/stream/')) {
    return PlaybackSourceInfo(kind: PlaybackSourceKind.lanDirect, resolvedHost: uri.host);
  }

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
    req.followRedirects = false;
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final res = await req.close().timeout(const Duration(seconds: 4));
    // Never drain the response body: non-206 video/transcode/live streams may be gigabytes or infinite.
    // Status and headers are already complete; client.close(force: true) aborts the socket cleanly.
    if (res.statusCode >= 300 && res.statusCode < 400) {
      final loc = res.headers.value(HttpHeaders.locationHeader);
      if (loc != null && loc.isNotEmpty) {
        final redirected = uri.resolve(loc);
        return classifyResolvedUrl(uri, redirected);
      }
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return classifyResolvedUrl(uri, null);
    }
    return const PlaybackSourceInfo(kind: PlaybackSourceKind.unknown);
  } catch (_) {
    return const PlaybackSourceInfo(kind: PlaybackSourceKind.unknown);
  } finally {
    client.close(force: true);
  }
}

final playbackSourceProvider = FutureProvider.autoDispose<PlaybackSourceInfo>((ref) async {
  final url = ref.watch(playBackModel.select((value) => value?.media?.url));
  return probePlaybackSource(url);
});

class PlaybackSourceBadge extends ConsumerWidget {
  const PlaybackSourceBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncInfo = ref.watch(playbackSourceProvider);
    final info = asyncInfo.asData?.value;
    if (info == null || info.kind == PlaybackSourceKind.unknown) {
      return const SizedBox.shrink();
    }

    final (color, icon) = switch (info.kind) {
      PlaybackSourceKind.lanDirect => (Colors.greenAccent.shade400, IconsaxPlusBold.wifi),
      PlaybackSourceKind.cloudDirect => (Colors.lightBlueAccent.shade200, IconsaxPlusBold.cloud),
      PlaybackSourceKind.serverStream => (Colors.amberAccent.shade200, IconsaxPlusBold.driver),
      PlaybackSourceKind.unknown => (Colors.grey, IconsaxPlusLinear.info_circle),
    };

    return Card(
      color: color.withValues(alpha: 0.18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Icon(icon, size: 14, color: color),
            Text(
              info.label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
