import 'dart:async';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';
import 'package:openiothub/network/logging/network_log.dart';
import 'package:openiothub_service/openiothub_service.dart'
    show MdnsBrowser, MdnsResult;

/// 创建一个 mDNS 客户端；测试里替换成不碰网络的假实现。
typedef MDnsClientFactory = MDnsClient Function();

MDnsClient _defaultClientFactory() => MDnsClient(
  rawDatagramSocketFactory:
      (
        dynamic host,
        int port, {
        bool reuseAddress = true,
        bool reusePort = false,
        int ttl = 1,
      }) {
        // Android / Windows 的 dart:io 不支持 reusePort，传 true 会直接绑定失败
        final canReusePort =
            Platform.isMacOS || Platform.isIOS || Platform.isLinux;
        return RawDatagramSocket.bind(
          host,
          port,
          reuseAddress: true,
          reusePort: canReusePort,
          ttl: ttl,
        );
      },
);

/// 用 multicast_dns 实现 openiothub_service 的本机 mDNS 浏览接口
/// （`UtilApi.getAllmDNSServiceList` / `getOnemDNSServiceList` 用）。
///
/// 纯 Dart（直接收发 5353 端口的组播报文），返回的字段与网关 `mDNSFind` 的结果同形。
/// 任何失败（没有组播权限、网卡不可用等）都只记日志并返回空列表，
/// 例如 iOS 上应用没有 multicast 授权时。
class MulticastDnsBrowser implements MdnsBrowser {
  MulticastDnsBrowser({MDnsClientFactory? clientFactory})
    : _clientFactory = clientFactory ?? _defaultClientFactory;

  final MDnsClientFactory _clientFactory;

  /// 服务类型枚举用的特殊类型名。
  static const String serviceTypeEnumeration = '_services._dns-sd._udp';

  /// 去掉结尾的点与 `.local` 后缀，得到 `_http._tcp` 这样的类型名。
  static String normalizeType(String type) {
    var t = type.trim();
    while (t.endsWith('.')) {
      t = t.substring(0, t.length - 1);
    }
    if (t.endsWith('.local')) {
      t = t.substring(0, t.length - '.local'.length);
    }
    return t;
  }

  static String _trimDot(String name) {
    var n = name;
    while (n.endsWith('.')) {
      n = n.substring(0, n.length - 1);
    }
    return n;
  }

  @override
  Future<List<MdnsResult>> browse(String type, Duration timeout) async {
    final service = normalizeType(type);
    if (service.isEmpty) return <MdnsResult>[];
    final client = _clientFactory();
    try {
      await client.start(
        onError: (Object e) => netLog('MulticastDnsBrowser', 'socket: $e'),
      );
      final pointers = await client
          .lookup<PtrResourceRecord>(
            ResourceRecordQuery.serverPointer('$service.local'),
            timeout: timeout,
          )
          .map((ptr) => _trimDot(ptr.domainName))
          .toSet();
      if (service == serviceTypeEnumeration) {
        // 返回的是服务类型，形如 `_http._tcp.local`，没有地址
        return [
          for (final name in pointers)
            MdnsResult(instance: name, service: service, domain: 'local'),
        ];
      }
      final results = await Future.wait(
        pointers.map((name) => _resolve(client, service, name, timeout)),
      );
      return results.whereType<MdnsResult>().toList();
    } catch (e) {
      netLog('MulticastDnsBrowser', 'browse $type failed: $e');
      return <MdnsResult>[];
    } finally {
      try {
        client.stop();
      } catch (_) {}
    }
  }

  /// 流上的第一条记录；到超时都没有时返回 null。
  static Future<T?> _first<T extends ResourceRecord>(Stream<T> stream) async {
    await for (final record in stream) {
      return record;
    }
    return null;
  }

  /// 把一个服务实例（`名字._http._tcp.local`）解析成主机、端口、TXT 与地址。
  Future<MdnsResult?> _resolve(
    MDnsClient client,
    String service,
    String fullName,
    Duration timeout,
  ) async {
    try {
      final srvFuture = _first(
        client.lookup<SrvResourceRecord>(
          ResourceRecordQuery.service(fullName),
          timeout: timeout,
        ),
      );
      final txtFuture = _first(
        client.lookup<TxtResourceRecord>(
          ResourceRecordQuery.text(fullName),
          timeout: timeout,
        ),
      );
      final srv = await srvFuture;
      final txt = await txtFuture;
      if (srv == null) return null;
      final host = _trimDot(srv.target);
      final v4Future = client
          .lookup<IPAddressResourceRecord>(
            ResourceRecordQuery.addressIPv4(host),
            timeout: timeout,
          )
          .map((r) => r.address.address)
          .toSet();
      final v6Future = client
          .lookup<IPAddressResourceRecord>(
            ResourceRecordQuery.addressIPv6(host),
            timeout: timeout,
          )
          .map((r) => r.address.address)
          .toSet();
      final v4 = await v4Future;
      final v6 = await v6Future;
      final suffix = '.$service.local';
      final instance = fullName.endsWith(suffix)
          ? fullName.substring(0, fullName.length - suffix.length)
          : fullName;
      final ttlMs = srv.validUntil - DateTime.now().millisecondsSinceEpoch;
      return MdnsResult(
        instance: instance,
        service: service,
        domain: 'local',
        // 与 Go zeroconf 的 HostName 一致：带结尾的点
        hostName: '$host.',
        port: srv.port,
        text: [
          if (txt != null)
            for (final line in txt.text.split('\n'))
              if (line.isNotEmpty) line,
        ],
        ttl: ttlMs > 0 ? ttlMs ~/ 1000 : 0,
        addrIPv4: v4.toList(),
        addrIPv6: v6.toList(),
      );
    } catch (e) {
      netLog('MulticastDnsBrowser', 'resolve $fullName failed: $e');
      return null;
    }
  }
}
