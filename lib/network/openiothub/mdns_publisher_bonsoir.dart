import 'package:bonsoir/bonsoir.dart';
import 'package:openiothub/network/logging/network_log.dart';
import 'package:openiothub_service/openiothub_service.dart'
    show MdnsPublisher, MdnsRegistration;

/// 创建一条 Bonsoir 广播；测试里替换成不走平台通道的假实现。
typedef BonsoirBroadcastFactory =
    BonsoirActionHandler<BonsoirBroadcastEvent> Function(
      BonsoirService service,
    );

BonsoirActionHandler<BonsoirBroadcastEvent> _defaultBroadcastFactory(
  BonsoirService service,
) => BonsoirBroadcast(service: service, printLogs: false);

/// 用 bonsoir 实现 openiothub_service 的本机 mDNS 发布接口：
/// 会话把网关局域网里的 mDNS 服务映射成本地端口后，把同名服务发布到本机所在的局域网。
///
/// 是否启用见 [OpenIoTHubServiceHolder.publishRemoteMdnsToLan]。
class BonsoirMdnsPublisher implements MdnsPublisher {
  BonsoirMdnsPublisher({BonsoirBroadcastFactory? broadcastFactory})
    : _broadcastFactory = broadcastFactory ?? _defaultBroadcastFactory;

  final BonsoirBroadcastFactory _broadcastFactory;
  final Map<String, BonsoirActionHandler<BonsoirBroadcastEvent>> _broadcasts =
      <String, BonsoirActionHandler<BonsoirBroadcastEvent>>{};

  /// 当前正在广播的记录数。
  int get activeCount => _broadcasts.length;

  static String _key(MdnsRegistration r) =>
      '${r.instance}|${r.type}|${r.domain}|${r.port}';

  /// 把 `key=value` 形式的 TXT 记录转成 bonsoir 的属性表（没有 `=` 的项值为空串）。
  static Map<String, String> txtToAttributes(List<String> txt) {
    final attributes = <String, String>{};
    for (final item in txt) {
      final idx = item.indexOf('=');
      if (idx == 0 || item.isEmpty) continue;
      if (idx < 0) {
        attributes[item] = '';
      } else {
        attributes[item.substring(0, idx)] = item.substring(idx + 1);
      }
    }
    return attributes;
  }

  /// 把一条发布请求转成 bonsoir 的服务描述；类型不是 `_xxx._tcp` / `_xxx._udp` 时返回 null。
  static BonsoirService? toBonsoirService(MdnsRegistration registration) {
    // 网关报上来的类型可能带域名后缀或结尾的点（如 `_http._tcp.local.`）
    var type = registration.type;
    while (type.endsWith('.')) {
      type = type.substring(0, type.length - 1);
    }
    if (type.endsWith('.local')) {
      type = type.substring(0, type.length - '.local'.length);
    }
    final parts = type.split('.');
    if (parts.length != 2 ||
        !parts[0].startsWith('_') ||
        (parts[1] != '_tcp' && parts[1] != '_udp')) {
      return null;
    }
    if (registration.instance.isEmpty ||
        registration.port <= 0 ||
        registration.port > 65535) {
      return null;
    }
    return BonsoirService(
      name: registration.instance,
      type: type,
      port: registration.port,
      attributes: txtToAttributes(registration.txt),
    );
  }

  @override
  Future<void> publish(MdnsRegistration registration) async {
    final key = _key(registration);
    if (_broadcasts.containsKey(key)) return;
    final service = toBonsoirService(registration);
    if (service == null) {
      netLog('BonsoirMdnsPublisher', 'skip $registration');
      return;
    }
    final broadcast = _broadcastFactory(service);
    _broadcasts[key] = broadcast;
    try {
      await broadcast.ready;
      await broadcast.start();
    } catch (_) {
      _broadcasts.remove(key);
      try {
        await broadcast.stop();
      } catch (_) {}
      // 交给调用方（会话）记录日志；它不会因此中断端口映射
      rethrow;
    }
  }

  @override
  Future<void> unpublish(MdnsRegistration registration) async {
    final broadcast = _broadcasts.remove(_key(registration));
    if (broadcast == null) return;
    await broadcast.stop();
  }

  /// 停止全部广播（服务关闭时兜底）。
  Future<void> stopAll() async {
    final all = _broadcasts.values.toList();
    _broadcasts.clear();
    for (final broadcast in all) {
      try {
        await broadcast.stop();
      } catch (e) {
        netLog('BonsoirMdnsPublisher', 'stop failed: $e');
      }
    }
  }
}
