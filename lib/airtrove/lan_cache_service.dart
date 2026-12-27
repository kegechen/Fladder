import 'dart:convert';

import 'package:http/http.dart' as http;

class LanCachePrefetchResult {
  const LanCachePrefetchResult({
    required this.totalMatched,
    required this.queued,
    required this.skippedCached,
    required this.skippedActive,
    required this.skippedTooLarge,
    required this.skippedUnsupported,
    required this.truncated,
    this.nodeName,
  });

  final int totalMatched;
  final int queued;
  final int skippedCached;
  final int skippedActive;
  final int skippedTooLarge;
  final int skippedUnsupported;
  final bool truncated;
  final String? nodeName;

  factory LanCachePrefetchResult.fromJson(Map<String, dynamic> json) {
    return LanCachePrefetchResult(
      totalMatched: (json['totalMatched'] as num?)?.toInt() ?? 0,
      queued: (json['queued'] as num?)?.toInt() ?? 0,
      skippedCached: (json['skippedCached'] as num?)?.toInt() ?? 0,
      skippedActive: (json['skippedActive'] as num?)?.toInt() ?? 0,
      skippedTooLarge: (json['skippedTooLarge'] as num?)?.toInt() ?? 0,
      skippedUnsupported: (json['skippedUnsupported'] as num?)?.toInt() ?? 0,
      truncated: json['truncated'] == true,
      nodeName: json['nodeName'] as String?,
    );
  }

  String toChineseSummary() {
    if (totalMatched == 0) return '未在媒体库中找到可缓存的文件';
    if (queued > 0) {
      final extra = skippedCached > 0 ? '，另有 $skippedCached 个已在局域网缓存' : '';
      return '已加入局域网缓存队列 $queued 个文件$extra';
    }
    if (skippedCached == totalMatched) {
      return '全部 $skippedCached 个文件已在局域网缓存中，播放将直接走局域网直连';
    }
    if (skippedActive > 0) {
      return '已有 $skippedActive 个文件正在缓存下载中';
    }
    if (skippedTooLarge > 0) {
      return '文件超过节点缓存上限（$skippedTooLarge 个）';
    }
    return '无可新增缓存（匹配 $totalMatched，已缓存 $skippedCached，不支持 $skippedUnsupported）';
  }
}

class LanCacheNodeStatus {
  const LanCacheNodeStatus({
    required this.downloaderId,
    required this.online,
    required this.lanServe,
    required this.cacheUsedBytes,
    required this.cacheMaxBytes,
    required this.cachedCount,
    required this.activeCount,
    required this.queuedCount,
    this.nodeName,
    this.lanUrl,
  });

  final String downloaderId;
  final String? nodeName;
  final bool online;
  final bool lanServe;
  final String? lanUrl;
  final int cacheUsedBytes;
  final int cacheMaxBytes;
  final int cachedCount;
  final int activeCount;
  final int queuedCount;

  factory LanCacheNodeStatus.fromJson(Map<String, dynamic> json) {
    final active = json['active'] as List<dynamic>? ?? const [];
    final queued = json['queued'] as List<dynamic>? ?? const [];
    return LanCacheNodeStatus(
      downloaderId: json['downloaderId'] as String? ?? '',
      nodeName: json['nodeName'] as String?,
      online: json['online'] == true,
      lanServe: json['lanServe'] == true,
      lanUrl: json['lanUrl'] as String?,
      cacheUsedBytes: (json['cacheUsedBytes'] as num?)?.toInt() ?? 0,
      cacheMaxBytes: (json['cacheMaxBytes'] as num?)?.toInt() ?? 0,
      cachedCount: (json['cachedCount'] as num?)?.toInt() ?? 0,
      activeCount: active.length,
      queuedCount: queued.length,
    );
  }
}

String formatBytesGiB(int bytes) {
  if (bytes <= 0) return '0 GB';
  final gib = bytes / (1024 * 1024 * 1024);
  if (gib >= 10) return '${gib.toStringAsFixed(1)} GB';
  return '${gib.toStringAsFixed(2)} GB';
}

int? extractTmdbId(Map<String, dynamic>? providerIds) {
  if (providerIds == null || providerIds.isEmpty) return null;
  for (final entry in providerIds.entries) {
    if (entry.key.toLowerCase() == 'tmdb') {
      final raw = entry.value?.toString().trim();
      if (raw != null && raw.isNotEmpty) {
        return int.tryParse(raw);
      }
    }
  }
  return null;
}

class AirtroveLanCacheClient {
  AirtroveLanCacheClient({
    required String baseUrl,
    required String apiKey,
    http.Client? client,
  })  : _baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _apiKey = apiKey.trim(),
        _client = client ?? http.Client();

  final String _baseUrl;
  final String _apiKey;
  final http.Client _client;

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  Uri _buildEndpoint(String path) {
    final parsed = Uri.tryParse('$_baseUrl$path');
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw const FormatException('Airtrove 网页地址格式无效，请以 http:// 或 https:// 开头');
    }
    return parsed;
  }

  Map<String, dynamic> _decodeJsonObject(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {}
    throw const FormatException('服务端返回了非 JSON 响应，请检查 Airtrove 网页地址是否正确');
  }

  Future<LanCachePrefetchResult> prefetch({
    required String mediaType,
    required int tmdbId,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final uri = _buildEndpoint('/api/lan-cache/prefetch');
    final body = <String, dynamic>{
      'mediaType': mediaType,
      'tmdbId': tmdbId,
      if (seasonNumber != null) 'seasonNumber': seasonNumber,
      if (episodeNumber != null) 'episodeNumber': episodeNumber,
    };
    final res = await _client
        .post(uri, headers: _headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception(_extractErrorMessage(res.statusCode, res.body));
    }
    return LanCachePrefetchResult.fromJson(_decodeJsonObject(res.body));
  }

  Future<List<LanCacheNodeStatus>> fetchStatus() async {
    final uri = _buildEndpoint('/api/lan-cache/status');
    final res = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 12));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception(_extractErrorMessage(res.statusCode, res.body));
    }
    final decoded = _decodeJsonObject(res.body);
    final nodes = decoded['nodes'] as List<dynamic>? ?? const [];
    return nodes
        .whereType<Map<String, dynamic>>()
        .map(LanCacheNodeStatus.fromJson)
        .toList(growable: false);
  }

  static String _extractErrorMessage(int status, String body) {
    try {
      final map = jsonDecode(body);
      if (map is Map<String, dynamic>) {
        final detail = (map['detail'] ?? map['title'] ?? map['error'])?.toString();
        if (detail != null && detail.isNotEmpty) {
          return 'HTTP $status: $detail';
        }
      }
    } catch (_) {}
    return 'HTTP $status';
  }

  void close() => _client.close();
}
