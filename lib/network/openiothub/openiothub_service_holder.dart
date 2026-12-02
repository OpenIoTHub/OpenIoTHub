import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/core/storage/shared_preferences_keys.dart';
import 'package:openiothub/network/logging/network_log.dart';
import 'package:openiothub/network/openiothub/mdns_browser_multicast_dns.dart';
import 'package:openiothub/network/openiothub/mdns_publisher_bonsoir.dart';
import 'package:openiothub_service/openiothub_service.dart'
    show
        GatewayOptions,
        MdnsPublisher,
        NoopMdnsPublisher,
        OpenIoTHubService,
        ServiceOptions,
        SessionOptions;
import 'package:shared_preferences/shared_preferences.dart';

/// 访问端后台服务与内嵌网关的全局单例（纯 Dart，运行在 UI Isolate 里，进程内直接调用）。
///
/// 它替代了原先 Go 动态库在本机提供的访问端服务：
/// `SessionManagerClient` ↔ [OpenIoTHubService.sessionManager]、
/// `CommonDeviceManagerClient` ↔ [OpenIoTHubService.commonDeviceManager]、
/// `UtilsClient` ↔ [OpenIoTHubService.utils]，方法名与消息类型相同，出错仍抛 `GrpcError`。
OpenIoTHubService get openIoTHubService => OpenIoTHubServiceHolder.instance;

/// [openIoTHubService] 的创建、启动与关闭。
class OpenIoTHubServiceHolder {
  OpenIoTHubServiceHolder._();

  /// 是否把「网关局域网里的 mDNS 服务」映射成本地端口后，再用 bonsoir 发布到本机所在的局域网。
  ///
  /// 默认关闭，与一直以来的行为一致（Go 版里对应的 `RegistermDNS` 调用是注释掉的）。
  /// 打开后本应用自己的局域网发现（智能页、查找网关页）会把这些映射当成本地设备再发现一遍，
  /// 出现重复或被标成「本地」的条目，所以打开前需要先让这些页面识别并忽略本机发布的记录。
  static const bool publishRemoteMdnsToLan = false;

  /// 本机 WebSocket API 与各会话 SOCKS5 / HTTP 代理端口的监听地址。
  ///
  /// 应用自己只通过 `127.0.0.1` 使用它们，而且这些端口都没有认证，所以只监听回环地址
  /// （Go 版监听所有地址）。TCP 端口映射（手动添加的与 mDNS 自动映射的）不受此项影响，
  /// 仍与 Go 版一样监听所有地址。
  static final InternetAddress listenAddress = InternetAddress.loopbackIPv4;

  static OpenIoTHubService? _service;
  static BonsoirMdnsPublisher? _publisher;
  static BonsoirMdnsPublisher? _gatewayPublisher;
  static Future<int>? _starting;
  static Future<void>? _pendingGatewayJwtDeletion;

  /// 最近一次「网关凭据被远端删除」的清理。测试用来等 SharedPreferences 写完。
  @visibleForTesting
  static Future<void>? get pendingGatewayJwtDeletion =>
      _pendingGatewayJwtDeletion;

  /// 全局单例；首次访问时创建。创建本身不占用端口，也不产生网络访问。
  static OpenIoTHubService get instance => _service ??= _create();

  static void _log(String message) => netLog('OpenIoTHubService', message);

  static OpenIoTHubService _create() {
    final MdnsPublisher sessionPublisher;
    if (publishRemoteMdnsToLan) {
      sessionPublisher = _publisher = BonsoirMdnsPublisher();
    } else {
      sessionPublisher = const NoopMdnsPublisher();
    }
    // 网关通告自己用单独的发布器：会话那边默认不把远程 mDNS 再发布到本机局域网。
    final gatewayPublisher = _gatewayPublisher = BonsoirMdnsPublisher();
    return OpenIoTHubService(
      options: ServiceOptions(
        session: SessionOptions(
          proxyBindAddress: listenAddress,
          mdnsPublisher: sessionPublisher,
          log: _log,
        ),
        gateway: GatewayOptions(
          mdnsPublisher: gatewayPublisher,
          onGatewayJwtDeleted: _handleGatewayJwtDeleted,
        ),
        mdnsBrowser: MulticastDnsBrowser(),
        log: _log,
      ),
    );
  }

  /// 启动服务对外的监听：内置网页（VNC 等）使用的本机 WebSocket API。
  ///
  /// 重复调用只启动一次。优先使用 [Config.webRestfulPort]；该端口被占用时
  /// （例如桌面端同时开了两个实例）改用系统分配的端口，并把实际端口写回
  /// [Config.webRestfulPort]，内置网页的地址由它拼出。返回实际监听端口。
  static Future<int> start() {
    final starting = _starting;
    if (starting != null) return starting;
    final future = _startWebApi(instance);
    _starting = future;
    // 启动失败时复位，下次调用可以重试
    future.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_starting, future)) _starting = null;
      },
    );
    return future;
  }

  static Future<int> _startWebApi(OpenIoTHubService service) async {
    int port;
    try {
      port = await service.startWebApi(
        address: listenAddress,
        port: Config.webRestfulPort,
      );
    } on SocketException catch (e) {
      _log('web api port ${Config.webRestfulPort} unavailable: $e');
      port = await service.startWebApi(address: listenAddress, port: 0);
    }
    Config.webRestfulPort = port;
    _log('web api listening on ${listenAddress.address}:$port');
    return port;
  }

  /// 关闭服务：断开访问端会话与内嵌网关，释放端口映射、代理端口、WebSocket API
  /// 和 mDNS 通告。
  ///
  /// 之后再访问 [instance] 会得到一个全新的服务。
  static Future<void> close() async {
    final service = _service;
    final publisher = _publisher;
    final gatewayPublisher = _gatewayPublisher;
    _service = null;
    _publisher = null;
    _gatewayPublisher = null;
    _starting = null;
    _pendingGatewayJwtDeletion = null;
    if (service != null) await service.close();
    await publisher?.stopAll();
    await gatewayPublisher?.stopAll();
  }

  /// 用户在账号里删除了本网关：清掉 App 另外保存的 token，避免下次启动又登录回去。
  static void _handleGatewayJwtDeleted(String runId) {
    _pendingGatewayJwtDeletion = _clearStoredGatewayJwt(runId);
  }

  static Future<void> _clearStoredGatewayJwt(String runId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(SharedPreferencesKey.gatewayJwtKey);
      await prefs.remove(SharedPreferencesKey.qrCodeForMobileAddKey);
      _log('gateway jwt deleted ($runId), cleared stored credentials');
    } catch (e) {
      _log('clear stored gateway jwt failed: $e');
    }
  }
}
