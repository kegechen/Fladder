import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:fladder/airtrove/airtrove_settings_provider.dart';
import 'package:fladder/airtrove/lan_cache_service.dart';
import 'package:fladder/airtrove/remote_keyboard_overlay.dart';
import 'package:fladder/screens/settings/settings_list_tile.dart';
import 'package:fladder/screens/settings/widgets/settings_label_divider.dart';
import 'package:fladder/screens/settings/widgets/settings_list_group.dart';
import 'package:fladder/screens/shared/fladder_notification_overlay.dart';
import 'package:fladder/screens/shared/outlined_text_field.dart';

List<Widget> buildAirtroveSettingsSection(BuildContext context, WidgetRef ref) {
  final settings = ref.watch(airtroveSettingsProvider);
  final kbRuntime = ref.watch(remoteKeyboardRuntimeProvider);

  return settingsListGroup(
    context,
    const SettingsLabelDivider(label: 'Airtrove 局域网与电视键盘'),
    [
      SettingsListTile(
        label: const Text('Airtrove 网页地址'),
        subLabel: Text(
          settings.webUrl.isEmpty ? '未配置（用于详情页一键缓存到家里局域网）' : settings.webUrl,
        ),
        trailing: const Icon(IconsaxPlusLinear.global),
        onTap: () => showAirtroveTextPromptDialog(
          context: context,
          title: 'Airtrove 网页地址',
          hint: 'https://your-airtrove.example.com',
          initialValue: settings.webUrl,
          onSaved: (value) => ref.read(airtroveSettingsProvider.notifier).setWebUrl(value),
        ),
      ),
      SettingsListTile(
        label: const Text('Airtrove API Key'),
        subLabel: Text(
          settings.apiKey.isEmpty
              ? '未配置（在 Airtrove 网页设置中生成 atk_...）'
              : '已保存（${settings.apiKey.length >= 6 ? '${settings.apiKey.substring(0, 6)}****' : '****'}）',
        ),
        trailing: const Icon(IconsaxPlusLinear.key),
        onTap: () => showAirtroveTextPromptDialog(
          context: context,
          title: 'Airtrove API Key',
          hint: 'atk_...',
          initialValue: settings.apiKey,
          isPassword: true,
          onSaved: (value) => ref.read(airtroveSettingsProvider.notifier).setApiKey(value),
        ),
      ),
      SettingsListTile(
        label: const Text('局域网缓存节点状态'),
        subLabel: const Text('查看家里下载节点在线状态、已缓存片数与空间'),
        trailing: const Icon(IconsaxPlusLinear.wifi_square),
        onTap: () => _showLanCacheStatusDialog(context, settings),
      ),
      if (!kIsWeb) ...[
        SettingsListTile(
          label: const Text('手机移动键盘（扫码帮电视输入）'),
          subLabel: Text(
            settings.remoteKeyboardEnabled
                ? (kbRuntime.running
                    ? '运行中 ${kbRuntime.displayAddress}（已连 ${kbRuntime.connectedClients} 台手机）'
                    : '启动中...')
                : '关闭（电视端建议开启，任意输入框均可手机扫码输入）',
          ),
          onTap: () => ref
              .read(airtroveSettingsProvider.notifier)
              .setRemoteKeyboardEnabled(!settings.remoteKeyboardEnabled),
          trailing: Switch(
            value: settings.remoteKeyboardEnabled,
            onChanged: (value) => ref.read(airtroveSettingsProvider.notifier).setRemoteKeyboardEnabled(value),
          ),
        ),
        if (settings.remoteKeyboardEnabled && kbRuntime.running && kbRuntime.pairUrl.isNotEmpty)
          SettingsListTile(
            label: const Text('查看手机键盘配对二维码'),
            subLabel: Text(kbRuntime.displayAddress),
            trailing: const Icon(IconsaxPlusLinear.scan_barcode),
            onTap: () => _showRemoteKeyboardQrDialog(context, kbRuntime),
          ),
      ],
    ],
  );
}

Future<void> showAirtroveTextPromptDialog({
  required BuildContext context,
  required String title,
  required String hint,
  required String initialValue,
  bool isPassword = false,
  required Future<void> Function(String value) onSaved,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => _AirtroveTextPromptDialog(
      title: title,
      hint: hint,
      initialValue: initialValue,
      isPassword: isPassword,
      onSaved: onSaved,
    ),
  );
}

class _AirtroveTextPromptDialog extends StatefulWidget {
  const _AirtroveTextPromptDialog({
    required this.title,
    required this.hint,
    required this.initialValue,
    required this.isPassword,
    required this.onSaved,
  });

  final String title;
  final String hint;
  final String initialValue;
  final bool isPassword;
  final Future<void> Function(String value) onSaved;

  @override
  State<_AirtroveTextPromptDialog> createState() => _AirtroveTextPromptDialogState();
}

class _AirtroveTextPromptDialogState extends State<_AirtroveTextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialValue);
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleSave(String value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.onSaved(value);
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: OutlinedTextField(
          controller: _controller,
          label: widget.title,
          placeHolder: widget.hint,
          autoFocus: true,
          keyboardType: widget.isPassword ? TextInputType.visiblePassword : TextInputType.url,
          onSubmitted: _handleSave,
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : () => _handleSave(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

Future<void> _showLanCacheStatusDialog(BuildContext context, AirtroveSettings settings) async {
  if (!settings.hasLanCacheApi) {
    FladderSnack.show('请先配置 Airtrove 网页地址与 API Key');
    return;
  }

  final client = AirtroveLanCacheClient(baseUrl: settings.webUrl, apiKey: settings.apiKey);
  try {
    final nodes = await client.fetchStatus();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('家里局域网缓存节点'),
        content: SizedBox(
          width: 420,
          child: nodes.isEmpty
              ? const Text('当前未检测到启用的下载节点。')
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    for (final node in nodes)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: Theme.of(dialogContext).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            Text(
                              '${node.nodeName ?? (node.downloaderId.length > 8 ? node.downloaderId.substring(0, 8) : node.downloaderId)} · ${node.online ? '在线' : '离线'}',
                              style: Theme.of(dialogContext).textTheme.titleSmall,
                            ),
                            if (node.lanUrl != null && node.lanUrl!.isNotEmpty)
                              Text('局域网入口：${node.lanUrl}/jellyfin', style: Theme.of(dialogContext).textTheme.bodySmall),
                            Text(
                              '已缓存：${node.cachedCount} 个文件（${formatBytesGiB(node.cacheUsedBytes)} / ${formatBytesGiB(node.cacheMaxBytes)}）',
                              style: Theme.of(dialogContext).textTheme.bodySmall,
                            ),
                            if (node.activeCount > 0 || node.queuedCount > 0)
                              Text(
                                '正在拉取：${node.activeCount} 个，排队：${node.queuedCount} 个',
                                style: Theme.of(dialogContext).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  } catch (e) {
    FladderSnack.show('查询局域网缓存状态失败：$e');
  } finally {
    client.close();
  }
}

Future<void> _showRemoteKeyboardQrDialog(BuildContext context, RemoteKeyboardRuntimeState runtime) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: const Text('手机扫码当电视键盘'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Container(
            width: 220,
            height: 220,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: PrettyQrView(
              qrImage: QrImage(
                QrCode.fromData(data: runtime.pairUrl, errorCorrectLevel: QrErrorCorrectLevel.M),
              ),
              decoration: PrettyQrDecoration(
                shape: PrettyQrSmoothSymbol(color: Colors.black),
              ),
            ),
          ),
          Text(runtime.displayAddress, style: Theme.of(dialogContext).textTheme.bodyMedium),
          const Text(
            '用手机相机、微信或浏览器扫码即可打开遥控键盘。\n打开后，在电视上选中任意输入框即可用手机打字或粘贴。',
            textAlign: TextAlign.center,
          ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
