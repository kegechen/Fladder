import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/airtrove/airtrove_settings_provider.dart';
import 'package:fladder/airtrove/lan_cache_service.dart';
import 'package:fladder/screens/shared/fladder_notification_overlay.dart';
import 'package:fladder/widgets/shared/selectable_icon_button.dart';

class AirtroveLanCacheButton extends ConsumerStatefulWidget {
  const AirtroveLanCacheButton({
    required this.mediaType,
    required this.providerIds,
    this.seasonNumber,
    this.episodeNumber,
    super.key,
  });

  final String mediaType; // 'movie' or 'series'
  final Map<String, dynamic>? providerIds;
  final int? seasonNumber;
  final int? episodeNumber;

  @override
  ConsumerState<AirtroveLanCacheButton> createState() => _AirtroveLanCacheButtonState();
}

class _AirtroveLanCacheButtonState extends ConsumerState<AirtroveLanCacheButton> {
  bool _busy = false;
  bool _cachedHint = false;

  Future<void> _triggerPrefetch() async {
    if (_busy) return;
    final settings = ref.read(airtroveSettingsProvider);
    if (!settings.hasLanCacheApi) {
      FladderSnack.show('请先在「设置 → Airtrove 局域网」配置 Airtrove 网页地址和 API Key');
      return;
    }
    final tmdbId = extractTmdbId(widget.providerIds);
    if (tmdbId == null) {
      FladderSnack.show('当前条目缺少 TMDB ID，无法发起局域网缓存');
      return;
    }

    setState(() => _busy = true);
    final client = AirtroveLanCacheClient(
      baseUrl: settings.webUrl,
      apiKey: settings.apiKey,
    );
    try {
      final result = await client.prefetch(
        mediaType: widget.mediaType,
        tmdbId: tmdbId,
        seasonNumber: widget.seasonNumber,
        episodeNumber: widget.episodeNumber,
      );
      if (mounted) {
        setState(() {
          _cachedHint = result.queued > 0 || result.skippedCached > 0 || result.skippedActive > 0;
        });
      }
      FladderSnack.show(result.toChineseSummary(), duration: const Duration(seconds: 5));
    } catch (e) {
      FladderSnack.show('局域网缓存失败：$e', duration: const Duration(seconds: 5));
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tmdbId = extractTmdbId(widget.providerIds);
    if (tmdbId == null) return const SizedBox.shrink();

    return Tooltip(
      message: '缓存到家里局域网',
      child: SelectableIconButton(
        onPressed: _triggerPrefetch,
        selected: _cachedHint,
        refreshOnEnd: false,
        selectedIcon: IconsaxPlusBold.wifi_square,
        icon: IconsaxPlusLinear.cloud_change,
      ),
    );
  }
}
