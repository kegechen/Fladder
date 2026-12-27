import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

class RemoteFocusSnapshot {
  const RemoteFocusSnapshot({
    required this.active,
    this.focusId = 0,
    this.label = '',
    this.value = '',
    this.isPassword = false,
    this.length = 0,
  });

  final bool active;
  final int focusId;
  final String label;
  final String value;
  final bool isPassword;
  final int length;

  Map<String, dynamic> toMessage() => {
        'type': 'focus',
        'active': active,
        'focusId': focusId,
        'label': label,
        // Never echo password plaintext back to remote clients.
        'value': isPassword ? '' : value,
        'isPassword': isPassword,
        'length': length,
      };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is RemoteFocusSnapshot &&
            other.active == active &&
            other.focusId == focusId &&
            other.label == label &&
            other.value == value &&
            other.isPassword == isPassword &&
            other.length == length);
  }

  @override
  int get hashCode => Object.hash(active, focusId, label, value, isPassword, length);
}

class RemoteKeyboardCommand {
  const RemoteKeyboardCommand({
    required this.type,
    this.text = '',
    this.submit = false,
    this.dir = '',
  });

  final String type;
  final String text;
  final bool submit;
  final String dir;

  static RemoteKeyboardCommand? tryParse(dynamic raw) {
    if (raw is! String) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final type = decoded['type']?.toString() ?? '';
      if (type.isEmpty) return null;
      return RemoteKeyboardCommand(
        type: type,
        text: decoded['text']?.toString() ?? '',
        submit: decoded['submit'] == true,
        dir: decoded['dir']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

class RemoteKeyboardServer {
  RemoteKeyboardServer({
    required this.onCommand,
    required this.onClientsChanged,
  });

  final void Function(RemoteKeyboardCommand command) onCommand;
  final void Function(int connectedCount) onClientsChanged;

  HttpServer? _server;
  String _token = '';
  String _lanIp = '';
  int _port = 0;
  final Set<WebSocket> _sockets = {};
  RemoteFocusSnapshot _latestFocus = const RemoteFocusSnapshot(active: false);

  bool get isRunning => _server != null;
  String get lanIp => _lanIp;
  int get port => _port;
  String get token => _token;
  int get connectedCount => _sockets.length;

  String get displayAddress => (_lanIp.isNotEmpty && _port > 0) ? 'http://$_lanIp:$_port' : '';

  String get pairUrl => (_lanIp.isNotEmpty && _port > 0 && _token.isNotEmpty)
      ? 'http://$_lanIp:$_port/?t=$_token'
      : '';

  Future<bool> start({int preferredPort = 18921}) async {
    if (kIsWeb) return false;
    if (_server != null) return true;

    _token = _generateToken();
    _lanIp = await detectPrimaryLanIpv4() ?? '';
    if (_lanIp.isEmpty) {
      _lanIp = '127.0.0.1';
    }

    HttpServer? bound;
    try {
      bound = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort, shared: true);
    } catch (_) {
      try {
        bound = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: true);
      } catch (_) {
        return false;
      }
    }

    _server = bound;
    _port = bound.port;
    bound.listen(_handleRequest, onError: (_) {});
    return true;
  }

  Future<bool> refreshLanIp() async {
    final ip = await detectPrimaryLanIpv4();
    if (ip != null && ip.isNotEmpty && ip != _lanIp) {
      _lanIp = ip;
      return true;
    }
    return false;
  }

  Future<void> stop() async {
    final sockets = _sockets.toList(growable: false);
    _sockets.clear();
    for (final ws in sockets) {
      try {
        await ws.close();
      } catch (_) {}
    }
    onClientsChanged(0);
    final srv = _server;
    _server = null;
    _port = 0;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  void updateFocus(RemoteFocusSnapshot snapshot) {
    if (snapshot == _latestFocus) return;
    _latestFocus = snapshot;
    final payload = jsonEncode(snapshot.toMessage());
    for (final ws in _sockets.toList(growable: false)) {
      try {
        ws.add(payload);
      } catch (_) {
        _removeSocket(ws);
      }
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final res = request.response;
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');

    final reqToken = request.uri.queryParameters['t'] ?? '';
    if (!_constantTimeEquals(reqToken, _token)) {
      res.statusCode = HttpStatus.forbidden;
      res.headers.contentType = ContentType.text;
      res.write('Invalid or missing pairing token. Please rescan the QR code on TV.');
      await res.close();
      return;
    }

    final path = request.uri.path;
    if (path == '/ws') {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        res.statusCode = HttpStatus.badRequest;
        await res.close();
        return;
      }
      try {
        final ws = await WebSocketTransformer.upgrade(request);
        _sockets.add(ws);
        onClientsChanged(_sockets.length);
        ws.add(jsonEncode(_latestFocus.toMessage()));
        ws.listen(
          (data) {
            final cmd = RemoteKeyboardCommand.tryParse(data);
            if (cmd != null) {
              onCommand(cmd);
            }
          },
          onDone: () => _removeSocket(ws),
          onError: (_) => _removeSocket(ws),
        );
      } catch (_) {}
      return;
    }

    if (path == '/' || path == '/index.html') {
      res.statusCode = HttpStatus.ok;
      res.headers.contentType = ContentType.html;
      res.write(_buildMobileKeyboardHtml(_token));
      await res.close();
      return;
    }

    res.statusCode = HttpStatus.notFound;
    await res.close();
  }

  void _removeSocket(WebSocket ws) {
    if (_sockets.remove(ws)) {
      onClientsChanged(_sockets.length);
    }
  }

  static String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(12, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length || a.isEmpty) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static Future<String?> detectPrimaryLanIpv4() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      String? fallback;
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('tun') || name.contains('utun') || name.contains('tailscale') || name.contains('docker')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final b = addr.rawAddress;
          if (b.length != 4) continue;
          if (b[0] == 192 && b[1] == 168) return addr.address;
          if (b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31)) {
            fallback ??= addr.address;
          }
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  static String _buildMobileKeyboardHtml(String token) {
    final jsToken = jsonEncode(token);
    return '''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<title>电视遥控键盘 · Airtrove Player</title>
<style>
  :root { color-scheme: dark; --bg:#0d1117; --card:#161b22; --border:#30363d; --accent:#38bdf8; --ok:#22c55e; --text:#f0f6fc; --muted:#8b949e; }
  * { box-sizing: border-box; }
  body { margin:0; padding:16px; background:var(--bg); color:var(--text); font:15px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC","Noto Sans SC",sans-serif; }
  .wrap { max-width:520px; margin:0 auto; display:flex; flex-direction:column; gap:12px; }
  .header { display:flex; align-items:center; justify-content:space-between; }
  .title { font-size:17px; font-weight:700; }
  .status { font-size:12px; padding:4px 10px; border-radius:999px; background:#21262d; color:var(--muted); }
  .status.ok { background:rgba(34,197,94,.18); color:var(--ok); }
  .card { background:var(--card); border:1px solid var(--border); border-radius:14px; padding:14px; display:flex; flex-direction:column; gap:10px; }
  .field-meta { display:flex; justify-content:space-between; align-items:center; font-size:13px; color:var(--muted); gap:8px; }
  .field-label { color:var(--accent); font-weight:600; word-break:break-all; }
  textarea { width:100%; min-height:92px; resize:vertical; border-radius:10px; border:1px solid var(--border); background:#0d1117; color:var(--text); padding:12px; font-size:16px; outline:none; }
  textarea:focus { border-color:var(--accent); }
  .row { display:flex; gap:8px; flex-wrap:wrap; }
  button { flex:1; min-height:44px; border:1px solid var(--border); border-radius:10px; background:#21262d; color:var(--text); font-size:15px; font-weight:600; cursor:pointer; touch-action:manipulation; }
  button:active { transform:scale(.98); }
  button.primary { background:var(--accent); color:#04131c; border-color:transparent; }
  button.ok { background:var(--ok); color:#052010; border-color:transparent; }
  .toggle { display:flex; align-items:center; justify-content:space-between; font-size:13px; color:var(--muted); }
  .dpad { display:grid; grid-template-columns:repeat(3,1fr); gap:8px; max-width:260px; margin:4px auto 0; width:100%; }
  .dpad .empty { visibility:hidden; }
  .tip { font-size:12px; color:var(--muted); text-align:center; }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="title">电视遥控键盘</div>
    <div id="status" class="status">连接中...</div>
  </div>
  <div class="card">
    <div class="field-meta">
      <span>当前焦点：<span id="fieldLabel" class="field-label">未选中输入框</span></span>
      <span id="fieldBadge"></span>
    </div>
    <textarea id="input" placeholder="在这里输入或粘贴网址、用户名、应用密码、片名..." autocomplete="off" autocapitalize="off" spellcheck="false"></textarea>
    <div class="toggle">
      <label><input type="checkbox" id="liveSync"> 实时同步（边打字边填入电视）</label>
      <span id="charCount">0 字</span>
    </div>
    <div class="row">
      <button class="primary" id="btnSend">填入电视</button>
      <button class="ok" id="btnSubmit">填入并确定</button>
    </div>
    <div class="row">
      <button id="btnPaste">粘贴剪贴板</button>
      <button id="btnBackspace">退格</button>
      <button id="btnClear">清空</button>
    </div>
  </div>
  <div class="card">
    <div class="field-meta"><span>简易方向遥控</span><span>切换下一个输入框</span></div>
    <div class="dpad">
      <button class="empty"></button>
      <button data-nav="up">↑</button>
      <button class="empty"></button>
      <button data-nav="left">←</button>
      <button class="primary" data-nav="ok">确定</button>
      <button data-nav="right">→</button>
      <button data-nav="back">返回</button>
      <button data-nav="down">↓</button>
      <button id="btnEnter">回车</button>
    </div>
  </div>
  <div class="tip">电视上选中任意输入框即可通过手机输入；密码框不会回传明文，仅支持单向填入。</div>
</div>
<script>
const TOKEN = $jsToken;
const statusEl = document.getElementById('status');
const labelEl = document.getElementById('fieldLabel');
const badgeEl = document.getElementById('fieldBadge');
const inputEl = document.getElementById('input');
const liveEl = document.getElementById('liveSync');
const countEl = document.getElementById('charCount');
let ws = null;
let composing = false;
let lastFocusId = -1;

function updateCount() { countEl.textContent = inputEl.value.length + ' 字'; }
inputEl.addEventListener('compositionstart', () => { composing = true; });
inputEl.addEventListener('compositionend', () => {
  composing = false;
  updateCount();
  if (liveEl.checked) send({ type: 'set_text', text: inputEl.value });
});
inputEl.addEventListener('input', () => {
  updateCount();
  if (liveEl.checked && !composing) send({ type: 'set_text', text: inputEl.value });
});

function send(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(obj));
  }
}

function connect() {
  const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
  ws = new WebSocket(proto + '//' + location.host + '/ws?t=' + encodeURIComponent(TOKEN));
  ws.onopen = () => { statusEl.textContent = '已连接电视'; statusEl.className = 'status ok'; };
  ws.onclose = () => { statusEl.textContent = '已断开，重连中...'; statusEl.className = 'status'; setTimeout(connect, 1500); };
  ws.onerror = () => { try { ws.close(); } catch (_) {} };
  ws.onmessage = (ev) => {
    try {
      const msg = JSON.parse(ev.data);
      if (msg.type === 'focus') {
        if (!msg.active) {
          lastFocusId = -1;
          labelEl.textContent = '未选中输入框';
          badgeEl.textContent = '';
          return;
        }
        const lbl = msg.label || '文本输入框';
        const fid = typeof msg.focusId === 'number' ? msg.focusId : 0;
        labelEl.textContent = lbl;
        badgeEl.textContent = msg.isPassword ? ('密码框 · ' + (msg.length || 0) + '位') : '';
        if (fid !== lastFocusId) {
          lastFocusId = fid;
          inputEl.value = msg.isPassword ? '' : (msg.value || '');
          updateCount();
        }
      }
    } catch (_) {}
  };
}

document.getElementById('btnSend').onclick = () => send({ type: 'set_text', text: inputEl.value, submit: false });
document.getElementById('btnSubmit').onclick = () => send({ type: 'set_text', text: inputEl.value, submit: true });
document.getElementById('btnClear').onclick = () => { inputEl.value = ''; updateCount(); send({ type: 'clear' }); };
document.getElementById('btnBackspace').onclick = () => {
  if (inputEl.value.length > 0) {
    const chars = Array.from(inputEl.value);
    chars.pop();
    inputEl.value = chars.join('');
    updateCount();
  }
  send({ type: 'backspace' });
};
document.getElementById('btnEnter').onclick = () => send({ type: 'submit' });
document.getElementById('btnPaste').onclick = async () => {
  try {
    const text = await navigator.clipboard.readText();
    if (text) {
      inputEl.value = text;
      updateCount();
      send({ type: 'set_text', text });
    }
  } catch (_) {
    inputEl.focus();
    alert('当前浏览器限制自动读剪贴板，请直接长按上方输入框粘贴后点「填入电视」');
  }
};
document.querySelectorAll('[data-nav]').forEach((btn) => {
  btn.onclick = () => send({ type: 'nav', dir: btn.getAttribute('data-nav') });
});
connect();
</script>
</body>
</html>''';
  }
}
