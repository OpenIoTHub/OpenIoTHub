import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub_grpc_api/google/protobuf/wrappers.pb.dart';
import 'package:openiothub_grpc_api/proto/mobile/mobile.pb.dart';

import 'support/fake_gateway.dart';

/// 本机的一个非回环 IPv4 地址；没有（未联网）时返回 null。
Future<InternetAddress?> _lanAddress() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
  );
  for (final nic in interfaces) {
    for (final address in nic.addresses) {
      if (!address.isLoopback && !address.isLinkLocal) return address;
    }
  }
  return null;
}

Future<bool> _canConnect(InternetAddress address, int port) async {
  try {
    final socket = await Socket.connect(
      address,
      port,
      timeout: const Duration(seconds: 2),
    );
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  late int savedPort;

  setUp(() {
    savedPort = Config.webRestfulPort;
  });

  tearDown(() async {
    await OpenIoTHubServiceHolder.close();
    Config.webRestfulPort = savedPort;
  });

  test('openIoTHubService 是全局单例，close 之后重新创建', () async {
    final first = openIoTHubService;
    expect(openIoTHubService, same(first));
    expect(OpenIoTHubServiceHolder.instance, same(first));
    // 只创建、不启动时不占用端口
    expect(first.webApiPort, 0);

    await OpenIoTHubServiceHolder.close();
    expect(openIoTHubService, isNot(same(first)));
  });

  test('start 在回环地址上打开 WebSocket API，重复调用只启动一次', () async {
    Config.webRestfulPort = await unusedPort();
    final expected = Config.webRestfulPort;

    final port = await OpenIoTHubServiceHolder.start();
    expect(port, expected);
    expect(Config.webRestfulPort, expected);
    expect(openIoTHubService.webApiPort, expected);
    expect(await OpenIoTHubServiceHolder.start(), expected);

    expect(await _canConnect(InternetAddress.loopbackIPv4, port), isTrue);
    final lan = await _lanAddress();
    if (lan != null) {
      expect(
        await _canConnect(lan, port),
        isFalse,
        reason: 'WebSocket API 不应在局域网地址 ${lan.address} 上可达',
      );
    }
  });

  test('首选端口被占用时改用系统分配的端口，并写回 Config.webRestfulPort', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    Config.webRestfulPort = occupied.port;

    final port = await OpenIoTHubServiceHolder.start();

    expect(port, isNot(occupied.port));
    expect(port, greaterThan(0));
    expect(Config.webRestfulPort, port);
    expect(await _canConnect(InternetAddress.loopbackIPv4, port), isTrue);
  });

  test('close 释放 WebSocket API 端口，之后可以再次 start', () async {
    Config.webRestfulPort = await unusedPort();
    final port = await OpenIoTHubServiceHolder.start();

    await OpenIoTHubServiceHolder.close();
    expect(await _canConnect(InternetAddress.loopbackIPv4, port), isFalse);

    expect(await OpenIoTHubServiceHolder.start(), port);
  });

  test('会话的 SOCKS5 / HTTP 代理端口只监听回环地址', () async {
    final gateway = await FakeGateway.start();
    addTearDown(gateway.close);

    final sessions = openIoTHubService.sessionManager;
    await sessions.createOneSession(SessionConfig(token: gateway.token));
    final runId = StringValue(value: gateway.runId);
    final socks = (await sessions.getOneSOCKS5PortByRunId(runId)).value.toInt();
    final http = (await sessions.getOneHttpProxyPortByRunId(
      runId,
    )).value.toInt();

    expect(socks, greaterThan(0));
    expect(http, greaterThan(0));
    expect(await _canConnect(InternetAddress.loopbackIPv4, socks), isTrue);
    expect(await _canConnect(InternetAddress.loopbackIPv4, http), isTrue);
    final lan = await _lanAddress();
    if (lan != null) {
      expect(await _canConnect(lan, socks), isFalse);
      expect(await _canConnect(lan, http), isFalse);
    }
  });
}
