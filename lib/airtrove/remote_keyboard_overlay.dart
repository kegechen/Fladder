import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:fladder/airtrove/airtrove_settings_provider.dart';
import 'package:fladder/airtrove/remote_keyboard_server.dart';
import 'package:fladder/screens/shared/outlined_text_field.dart';

class RemoteKeyboardRuntimeState {
  const RemoteKeyboardRuntimeState({
    this.running = false,
    this.pairUrl = '',
    this.displayAddress = '',
    this.connectedClients = 0,
    this.inputFocused = false,
    this.focusedLabel = '',
  });

  final bool running;
  final String pairUrl;
  final String displayAddress;
  final int connectedClients;
  final bool inputFocused;
  final String focusedLabel;

  RemoteKeyboardRuntimeState copyWith({
    bool? running,
    String? pairUrl,
    String? displayAddress,
    int? connectedClients,
    bool? inputFocused,
    String? focusedLabel,
  }) {
    return RemoteKeyboardRuntimeState(
      running: running ?? this.running,
      pairUrl: pairUrl ?? this.pairUrl,
      displayAddress: displayAddress ?? this.displayAddress,
      connectedClients: connectedClients ?? this.connectedClients,
      inputFocused: inputFocused ?? this.inputFocused,
      focusedLabel: focusedLabel ?? this.focusedLabel,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is RemoteKeyboardRuntimeState &&
            other.running == running &&
            other.pairUrl == pairUrl &&
            other.displayAddress == displayAddress &&
            other.connectedClients == connectedClients &&
            other.inputFocused == inputFocused &&
            other.focusedLabel == focusedLabel);
  }

  @override
  int get hashCode => Object.hash(running, pairUrl, displayAddress, connectedClients, inputFocused, focusedLabel);
}

final remoteKeyboardRuntimeProvider = StateProvider<RemoteKeyboardRuntimeState>(
  (ref) => const RemoteKeyboardRuntimeState(),
);

class _EditableTarget {
  const _EditableTarget({
    required this.editable,
    required this.label,
    required this.isPassword,
    this.outlinedField,
  });

  final EditableTextState editable;
  final String label;
  final bool isPassword;
  final OutlinedTextField? outlinedField;
}

class RemoteKeyboardOverlay extends ConsumerStatefulWidget {
  const RemoteKeyboardOverlay({
    required this.child,
    super.key,
  });

  final Widget child;

  @override
  ConsumerState<RemoteKeyboardOverlay> createState() => _RemoteKeyboardOverlayState();
}

class _RemoteKeyboardOverlayState extends ConsumerState<RemoteKeyboardOverlay> {
  RemoteKeyboardServer? _server;
  _EditableTarget? _activeTarget;
  TextEditingController? _listenedController;
  int _lifecycleEpoch = 0;
  int _focusSeq = 0;
  bool _focusRefreshPending = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_scheduleFocusSync);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_syncServerLifecycle(ref.read(airtroveSettingsProvider)));
    });
  }

  @override
  void dispose() {
    _lifecycleEpoch++;
    FocusManager.instance.removeListener(_scheduleFocusSync);
    _detachControllerListener();
    unawaited(_server?.stop());
    super.dispose();
  }

  Future<void> _syncServerLifecycle(AirtroveSettings settings) async {
    if (kIsWeb) return;
    final epoch = ++_lifecycleEpoch;

    if (!settings.remoteKeyboardEnabled) {
      await _server?.stop();
      if (epoch != _lifecycleEpoch) return;
      _server = null;
      if (mounted) {
        _setRuntimeState(const RemoteKeyboardRuntimeState());
      }
      return;
    }

    if (_server != null && _server!.isRunning && _server!.port == settings.remoteKeyboardPort) {
      if (_server!.lanIp == '127.0.0.1') {
        await _maybeRefreshLanIp();
      }
      return;
    }

    await _server?.stop();
    if (epoch != _lifecycleEpoch || !mounted) return;

    final srv = RemoteKeyboardServer(
      onCommand: _handleRemoteCommand,
      onClientsChanged: (count) {
        if (!mounted || epoch != _lifecycleEpoch) return;
        _updateRuntimeState((s) => s.copyWith(connectedClients: count));
      },
    );
    final ok = await srv.start(preferredPort: settings.remoteKeyboardPort);
    if (epoch != _lifecycleEpoch || !mounted) {
      await srv.stop();
      return;
    }
    if (ok) {
      _server = srv;
      _updateRuntimeState(
        (s) => s.copyWith(
          running: true,
          pairUrl: srv.pairUrl,
          displayAddress: srv.displayAddress,
          connectedClients: srv.connectedCount,
        ),
      );
      _syncFocusNow();
    }
  }

  Future<void> _maybeRefreshLanIp() async {
    final srv = _server;
    if (srv == null || !srv.isRunning || srv.lanIp != '127.0.0.1') return;
    final epoch = _lifecycleEpoch;
    final updated = await srv.refreshLanIp();
    if (updated && mounted && epoch == _lifecycleEpoch) {
      _updateRuntimeState(
        (s) => s.copyWith(
          pairUrl: srv.pairUrl,
          displayAddress: srv.displayAddress,
        ),
      );
    }
  }

  void _setRuntimeState(RemoteKeyboardRuntimeState next) {
    final notifier = ref.read(remoteKeyboardRuntimeProvider.notifier);
    if (notifier.state != next) {
      notifier.state = next;
    }
  }

  void _updateRuntimeState(RemoteKeyboardRuntimeState Function(RemoteKeyboardRuntimeState) updater) {
    final notifier = ref.read(remoteKeyboardRuntimeProvider.notifier);
    final next = updater(notifier.state);
    if (next != notifier.state) {
      notifier.state = next;
    }
  }

  void _scheduleFocusSync() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      _syncFocusNow();
      return;
    }
    if (_focusRefreshPending) return;
    _focusRefreshPending = true;
    scheduleMicrotask(() {
      _focusRefreshPending = false;
      if (mounted) _syncFocusNow();
    });
  }

  void _syncFocusNow() {
    if (!mounted) return;
    final target = _resolveFocusedEditable();
    final changed = target?.editable != _activeTarget?.editable;
    _activeTarget = target;
    if (changed) {
      if (target != null) {
        _focusSeq++;
        unawaited(_maybeRefreshLanIp());
      }
      _attachControllerListener(target?.editable.widget.controller);
    }

    final snapshot = target == null
        ? const RemoteFocusSnapshot(active: false)
        : RemoteFocusSnapshot(
            active: true,
            focusId: _focusSeq,
            label: target.label,
            value: target.editable.widget.controller.text,
            isPassword: target.isPassword,
            length: target.editable.widget.controller.text.length,
          );

    _server?.updateFocus(snapshot);
    final inputFocused = target != null;
    final focusedLabel = target?.label ?? '';
    _updateRuntimeState((s) {
      if (s.inputFocused == inputFocused && s.focusedLabel == focusedLabel) {
        return s;
      }
      return s.copyWith(inputFocused: inputFocused, focusedLabel: focusedLabel);
    });
  }

  void _attachControllerListener(TextEditingController? controller) {
    if (_listenedController == controller) return;
    _detachControllerListener();
    _listenedController = controller;
    controller?.addListener(_onControllerTextChanged);
  }

  void _detachControllerListener() {
    try {
      _listenedController?.removeListener(_onControllerTextChanged);
    } catch (_) {}
    _listenedController = null;
  }

  void _onControllerTextChanged() {
    final target = _activeTarget;
    if (target == null || !target.editable.mounted) return;
    final text = target.editable.widget.controller.text;
    _server?.updateFocus(
      RemoteFocusSnapshot(
        active: true,
        focusId: _focusSeq,
        label: target.label,
        value: text,
        isPassword: target.isPassword,
        length: text.length,
      ),
    );
  }

  _EditableTarget? _resolveFocusedEditable() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null || !ctx.mounted) return null;

    EditableTextState? editable;
    if (ctx is StatefulElement && ctx.state is EditableTextState) {
      editable = ctx.state as EditableTextState;
    }
    editable ??= ctx.findAncestorStateOfType<EditableTextState>();

    final outlined = ctx.findAncestorWidgetOfExactType<OutlinedTextField>();
    if (editable == null && outlined != null) {
      // On Android TV D-pad mode, focus sits on OutlinedTextField's _wrapperFocus while EditableText
      // is nested 18-25+ elements deep inside ExcludeFocusTraversal -> TextField -> InputDecorator.
      editable = _findDescendantEditable(ctx, maxDepth: 64);
    }

    if (editable == null || !editable.mounted) return null;

    String label = outlined?.label?.trim() ?? outlined?.placeHolder?.trim() ?? '';
    if (label.isEmpty) {
      final decorator = editable.context.findAncestorWidgetOfExactType<InputDecorator>();
      label = decorator?.decoration.labelText?.trim() ??
          decorator?.decoration.hintText?.trim() ??
          '';
    }
    final isPassword = editable.widget.obscureText ||
        editable.widget.keyboardType == TextInputType.visiblePassword ||
        outlined?.keyboardType == TextInputType.visiblePassword;

    return _EditableTarget(
      editable: editable,
      label: label.isEmpty ? '文本输入框' : label,
      isPassword: isPassword,
      outlinedField: outlined,
    );
  }

  EditableTextState? _findDescendantEditable(BuildContext root, {int maxDepth = 64}) {
    EditableTextState? found;
    void walk(Element element, int depth) {
      if (found != null || depth > maxDepth) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren((child) => walk(child, depth + 1));
    }

    if (root is Element) {
      walk(root, 0);
    }
    return found;
  }

  void _handleRemoteCommand(RemoteKeyboardCommand cmd) {
    if (!mounted) return;
    // Run on microtask + request frame explicitly so idle 0 FPS TV screens update immediately.
    scheduleMicrotask(() {
      if (!mounted) return;
      switch (cmd.type) {
        case 'set_text':
          _applyText(cmd.text, submit: cmd.submit);
        case 'clear':
          _applyText('', submit: false);
        case 'backspace':
          final target = _activeTarget ?? _resolveFocusedEditable();
          if (target != null && target.editable.mounted) {
            final chars = target.editable.widget.controller.text.characters;
            if (chars.isNotEmpty) {
              _applyText(chars.skipLast(1).toString(), submit: false);
            }
          }
        case 'submit':
          _submitActive();
        case 'nav':
          _handleNav(cmd.dir);
      }
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  void _applyText(String text, {required bool submit}) {
    final target = _activeTarget ?? _resolveFocusedEditable();
    if (target == null || !target.editable.mounted) return;

    final controller = target.editable.widget.controller;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    target.editable.widget.onChanged?.call(text);

    if (submit) {
      _submitActive(overrideText: text);
    }
  }

  void _submitActive({String? overrideText}) {
    final target = _activeTarget ?? _resolveFocusedEditable();
    if (target == null || !target.editable.mounted) return;
    final text = overrideText ?? target.editable.widget.controller.text;
    if (target.outlinedField?.onSubmitted != null) {
      target.outlinedField!.onSubmitted!(text);
    } else if (target.editable.widget.onSubmitted != null) {
      target.editable.widget.onSubmitted!(text);
    } else {
      target.editable.performAction(target.editable.widget.textInputAction ?? TextInputAction.done);
    }
  }

  void _handleNav(String dir) {
    final primary = FocusManager.instance.primaryFocus;
    switch (dir) {
      case 'up':
        primary?.focusInDirection(TraversalDirection.up);
      case 'down':
        primary?.focusInDirection(TraversalDirection.down);
      case 'left':
        primary?.focusInDirection(TraversalDirection.left);
      case 'right':
        primary?.focusInDirection(TraversalDirection.right);
      case 'ok':
        final ctx = primary?.context;
        if (ctx != null && ctx.mounted) {
          Actions.maybeInvoke(ctx, const ActivateIntent());
        }
      case 'back':
        final ctx = primary?.context;
        if (ctx != null && ctx.mounted) {
          unawaited(Navigator.maybePop(ctx));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AirtroveSettings>(airtroveSettingsProvider, (prev, next) {
      if (prev?.remoteKeyboardEnabled != next.remoteKeyboardEnabled ||
          prev?.remoteKeyboardPort != next.remoteKeyboardPort) {
        unawaited(_syncServerLifecycle(next));
      }
    });

    final runtime = ref.watch(remoteKeyboardRuntimeProvider);
    final showCard = runtime.running && runtime.inputFocused && runtime.pairUrl.isNotEmpty;

    return Stack(
      children: [
        widget.child,
        if (showCard)
          Positioned(
            top: MediaQuery.paddingOf(context).top + 12,
            right: 12,
            child: ExcludeFocus(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 230),
                child: Material(
                  color: Colors.black.withValues(alpha: 0.86),
                  borderRadius: BorderRadius.circular(14),
                  elevation: 8,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: runtime.connectedClients > 0
                            ? Colors.greenAccent.withValues(alpha: 0.6)
                            : Colors.white24,
                      ),
                    ),
                    child: runtime.connectedClients > 0
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 8,
                            children: [
                              const Icon(IconsaxPlusBold.mobile, size: 18, color: Colors.greenAccent),
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text(
                                      '手机键盘已连接',
                                      style: TextStyle(
                                        color: Colors.greenAccent,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      runtime.focusedLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 6,
                                children: [
                                  const Icon(IconsaxPlusLinear.keyboard, size: 15, color: Colors.lightBlueAccent),
                                  Flexible(
                                    child: Text(
                                      '手机扫码输入 · ${runtime.focusedLabel}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Container(
                                width: 112,
                                height: 112,
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: PrettyQrView(
                                  qrImage: QrImage(
                                    QrCode.fromData(
                                      data: runtime.pairUrl,
                                      errorCorrectLevel: QrErrorCorrectLevel.L,
                                    ),
                                  ),
                                  decoration: PrettyQrDecoration(
                                    shape: PrettyQrSmoothSymbol(color: Colors.black),
                                  ),
                                ),
                              ),
                              Text(
                                runtime.displayAddress,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white70, fontSize: 10),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
