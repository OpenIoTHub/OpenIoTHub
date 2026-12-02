import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openiothub/app/service/local_gateway_service.dart';
import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/core/storage/shared_preferences_keys.dart';
import 'package:openiothub/network/gateway/gateway_login_manager.dart';
import 'package:openiothub/network/openiothub/mdns_publisher_bonsoir.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub_service/openiothub_service.dart'
    show MdnsRegistration, NoopMdnsPublisher;
import 'package:shared_preferences/shared_preferences.dart';

/// bonsoir 在单元测试里没有原生实现。这里把方法通道接成空实现，
/// 让网关的 publish / unpublish 走完 Dart 侧逻辑。
const _bonsoirChannel = MethodChannel('fr.skyost.bonsoir');

String _b64(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// 指向 127.0.0.1 的网关令牌。签名无效但结构合法；网关不验签，
/// 也只会去连本机，不会访问线上服务器。
String _localGatewayToken(String runId) =>
    '${_b64({'alg': 'HS256', 'typ': 'JWT'})}.${_b64({
      'RunId': runId,
      'Host': '127.0.0.1',
      'TcpPort': 1,
      'KcpPort': 0,
      'TlsPort': 0,
      'GrpcPort': 0,
      'UDPApiPort': 0,
      'KCPApiPort': 0,
      'Permission': ['gateway'],
      'Txts': <String, String>{},
    })}.c2lnbmF0dXJl';

Future<int> _unusedPort() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = server.port;
  await server.close();
  return port;
}

Future<bool> _canConnect(int port) async {
  try {
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 2),
    );
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

/// 不用 [HttpClient]：测试绑定会把它拦成一律 400。
Future<int> _httpStatus(int port) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  try {
    socket.write(
      'GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n',
    );
    final bytes = await socket.fold<List<int>>(
      <int>[],
      (previous, chunk) => previous..addAll(chunk),
    );
    final line = utf8.decode(bytes).split('\r\n').first;
    return int.parse(line.split(' ')[1]);
  } finally {
    await socket.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late int savedGrpcPort;
  late int savedHttpPort;
  late int savedWebPort;

  setUp(() {
    savedGrpcPort = Config.gatewayGrpcPort;
    savedHttpPort = Config.gatewayHttpPort;
    savedWebPort = Config.webRestfulPort;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_bonsoirChannel, (call) async => null);
  });

  tearDown(() async {
    await OpenIoTHubServiceHolder.close();
    Config.gatewayGrpcPort = savedGrpcPort;
    Config.gatewayHttpPort = savedHttpPort;
    Config.webRestfulPort = savedWebPort;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_bonsoirChannel, null);
  });

  test('默认端口：gRPC 55443、HTTP 34323、WebSocket API 2080', () {
    expect(Config.gatewayGrpcPort, 55443);
    expect(Config.gatewayHttpPort, 34323);
    expect(Config.webRestfulPort, 2080);
  });

  test('启动后监听 gRPC 与 HTTP，重复调用不另开端口', () async {
    final grpc = await _unusedPort();
    final http = await _unusedPort();
    Config.gatewayGrpcPort = grpc;
    Config.gatewayHttpPort = http;

    await startLocalGatewayService();

    final gateway = openIoTHubService.gateway;
    expect(gateway.isRunning, isTrue);
    expect(gateway.grpcPort, grpc);
    expect(gateway.httpPort, http);
    expect(gateway.loggedIn, isFalse);
    expect(await _canConnect(grpc), isTrue);
    expect(await _httpStatus(http), 200);

    final publisher = gateway.options.mdnsPublisher;
    expect(publisher, isA<BonsoirMdnsPublisher>());
    expect((publisher as BonsoirMdnsPublisher).activeCount, 1);
    expect(
      openIoTHubService.options.session.mdnsPublisher,
      isA<NoopMdnsPublisher>(),
    );
    // 没发布过的记录：unpublish 直接返回，不碰平台通道
    await publisher.unpublish(
      const MdnsRegistration(
        instance: 'none',
        type: '_openiothub-gateway._tcp',
        port: 1,
      ),
    );
    expect(publisher.activeCount, 1);

    await startLocalGatewayService();
    expect(openIoTHubService.gateway.grpcPort, grpc);
    expect(openIoTHubService.gateway.httpPort, http);
    expect(publisher.activeCount, 1);
  });

  test('本机登录走进程内 API，同一 RunId 再注入返回 code 1', () async {
    final grpc = await _unusedPort();
    final http = await _unusedPort();
    Config.gatewayGrpcPort = grpc;
    Config.gatewayHttpPort = http;
    await startLocalGatewayService();

    final before = await GatewayLoginManager.checkGatewayLoginStatus(
      '127.0.0.1',
      grpc,
    );
    expect(before.code, 0);
    expect(before.loginStatus, isFalse);
    expect(
      (await GatewayLoginManager.checkGatewayLoginStatus(
        'localhost',
        grpc,
      )).loginStatus,
      isFalse,
    );

    const runId = 'aaaaaaaa-0000-4000-8000-000000000001';
    final token = _localGatewayToken(runId);
    final first = await GatewayLoginManager.loginServerByToken(
      token,
      Config.gatewayGrpcIp,
      grpc,
    );
    expect(first.code, 0);
    expect(first.loginStatus, isTrue);
    expect(first.message, '登录成功！');

    final again = await GatewayLoginManager.loginServerByToken(
      token,
      'localhost',
      grpc,
    );
    expect(again.code, 1);
    expect(again.message, contains('already exists'));
    expect(again.loginStatus, isTrue);
    expect(
      (await GatewayLoginManager.checkGatewayLoginStatus(
        '127.0.0.1',
        grpc,
      )).loginStatus,
      isTrue,
    );

    // 登录后通告会先撤销再带上 run_id 重发。刷新是后台做的，等到只剩一条。
    final publisher =
        openIoTHubService.gateway.options.mdnsPublisher as BonsoirMdnsPublisher;
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (publisher.activeCount != 1 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(publisher.activeCount, 1);
  });

  test('监听端口与配置端口不同时，前者走 gRPC，后者走进程内', () async {
    final grpc = await _unusedPort();
    final http = await _unusedPort();
    // Config.gatewayGrpcPort 保持 55443，所以连到实际监听端口时不算本机快捷方式
    await startLocalGatewayService(grpcPort: grpc, httpPort: http);
    expect(Config.gatewayGrpcPort, isNot(grpc));

    final viaGrpc = await GatewayLoginManager.checkGatewayLoginStatus(
      '127.0.0.1',
      grpc,
    );
    expect(viaGrpc.code, 0);
    expect(viaGrpc.loginStatus, isFalse);

    // 配置端口上没有进程在听，仍然立刻从进程内 API 得到状态
    final local = await GatewayLoginManager.checkGatewayLoginStatus(
      '127.0.0.1',
      Config.gatewayGrpcPort,
    );
    expect(local.code, 0);
    expect(local.loginStatus, isFalse);

    const runId = 'aaaaaaaa-0000-4000-8000-000000000002';
    final loggedIn = await GatewayLoginManager.loginServerByToken(
      _localGatewayToken(runId),
      '127.0.0.1',
      Config.gatewayGrpcPort,
    );
    expect(loggedIn.code, 0);

    final viaGrpcAfter = await GatewayLoginManager.checkGatewayLoginStatus(
      '127.0.0.1',
      grpc,
    );
    expect(viaGrpcAfter.loginStatus, isTrue);
  });

  test('gRPC 端口被占用时仍能启动，HTTP 端口照常监听', () async {
    final occupied = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    addTearDown(occupied.close);
    final http = await _unusedPort();

    await startLocalGatewayService(grpcPort: occupied.port, httpPort: http);

    final gateway = openIoTHubService.gateway;
    expect(gateway.isRunning, isTrue);
    expect(gateway.grpcPort, 0);
    expect(gateway.httpPort, http);
    expect(await _httpStatus(http), 200);
    final status = await GatewayLoginManager.checkGatewayLoginStatus(
      '127.0.0.1',
      Config.gatewayGrpcPort,
    );
    expect(status.loginStatus, isFalse);
  });

  test('stop 释放端口，close 之后可以再启动', () async {
    final grpc = await _unusedPort();
    final http = await _unusedPort();
    await startLocalGatewayService(grpcPort: grpc, httpPort: http);
    final first = openIoTHubService;

    await stopLocalGatewayService();
    expect(openIoTHubService.gateway.isRunning, isFalse);
    expect(await _canConnect(grpc), isFalse);
    expect(await _canConnect(http), isFalse);

    await startLocalGatewayService(grpcPort: grpc, httpPort: http);
    expect(openIoTHubService, same(first));
    expect(openIoTHubService.gateway.grpcPort, grpc);

    await OpenIoTHubServiceHolder.close();
    expect(openIoTHubService, isNot(same(first)));
    await startLocalGatewayService(grpcPort: grpc, httpPort: http);
    expect(openIoTHubService.gateway.grpcPort, grpc);
    expect(await _canConnect(grpc), isTrue);
  });

  test('凭据被远端删除时清掉本地 gatewayJwt 和二维码', () async {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesKey.gatewayJwtKey: 'old-jwt',
      SharedPreferencesKey.qrCodeForMobileAddKey:
          'https://iothub.cloud/a/g?id=1',
      SharedPreferencesKey.userTokenKey: 'keep-me',
    });
    final callback = openIoTHubService.options.gateway.onGatewayJwtDeleted;
    expect(callback, isNotNull);

    callback!('run-deleted');
    await OpenIoTHubServiceHolder.pendingGatewayJwtDeletion;

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(SharedPreferencesKey.gatewayJwtKey), isFalse);
    expect(
      prefs.containsKey(SharedPreferencesKey.qrCodeForMobileAddKey),
      isFalse,
    );
    expect(prefs.getString(SharedPreferencesKey.userTokenKey), 'keep-me');
  });
}
