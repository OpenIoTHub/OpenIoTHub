import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openiothub_service/openiothub_service.dart';

String _b64(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// 测试用的进程内「服务器 + 网关」，只监听 127.0.0.1：
/// 接受访问端登录，随后在同一条连接上扮演网关（yamux Server），
/// 处理 TCP 连接、探活、端口状态检查、mDNS 浏览与删除令牌这几种请求。
///
/// 用 openiothub_service 导出的协议栈写成，思路同该包自己的 test/fake_gateway.dart，
/// 这里只保留应用适配层测试需要的部分（没有 UDP API，所以 P2P 不会建立）。
class FakeGateway {
  FakeGateway._(this._server, this.runId);

  static int _seq = 0;

  static Future<FakeGateway> start() async {
    final server = await RawServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final gateway = FakeGateway._(
      server,
      'bbbbbbbb-0000-4000-8000-${(++_seq).toString().padLeft(12, '0')}',
    );
    server.listen(
      (socket) => gateway._onLogin(SocketConn(socket)),
      onError: (Object _) {},
    );
    return gateway;
  }

  final RawServerSocket _server;
  final String runId;

  /// mDNSFind 的应答：按服务类型返回条目。
  List<MdnsResult> Function(String service)? mdns;

  int loginCount = 0;
  int deleteJwtRequests = 0;
  final List<String> tcpTargets = <String>[];
  final Set<Conn> _conns = <Conn>{};
  final List<YamuxSession> _sessions = <YamuxSession>[];

  int get port => _server.port;

  /// 指向本假网关的访问端令牌（签名无效但结构合法，访问端不验签）。
  String get token =>
      '${_b64({'alg': 'HS256', 'typ': 'JWT'})}.${_b64({
        'RunId': runId,
        'Host': '127.0.0.1',
        'TcpPort': port,
        'KcpPort': port,
        'TlsPort': 0,
        'GrpcPort': 0,
        'UDPApiPort': 0,
        'KCPApiPort': 0,
        'Permission': ['openiothub'],
        'Txts': <String, String>{},
        'exp': 2000000000,
        'nbf': 1700000000,
      })}.c2lnbmF0dXJl';

  Future<void> close() async {
    await _server.close();
    for (final session in _sessions.toList()) {
      await session.close();
    }
    for (final conn in _conns.toList()) {
      await closeQuietly(conn);
    }
  }

  Future<void> _onLogin(SocketConn conn) async {
    _conns.add(conn);
    try {
      final login = await readMsg(conn, timeout: const Duration(seconds: 5));
      if (login is! OpenIoTHubLogin) throw StateError('expected login');
      loginCount++;
      await writeMsg(conn, const CheckStatusResponse(code: 0));
      final sub = await readMsg(conn, timeout: const Duration(seconds: 5));
      if (sub is! NewSubSession) throw StateError('expected NewSubSession');
      _serve(YamuxSession.server(conn));
    } catch (_) {
      await closeQuietly(conn);
    }
  }

  void _serve(YamuxSession mux) {
    _sessions.add(mux);
    () async {
      try {
        while (true) {
          final stream = await mux.acceptStream();
          unawaited(_serveStream(stream).catchError((Object _) {}));
        }
      } catch (_) {
        _sessions.remove(mux);
      }
    }();
  }

  Future<void> _serveStream(Conn stream) async {
    final Message msg;
    try {
      msg = await readMsg(stream, timeout: const Duration(seconds: 10));
    } catch (_) {
      await closeQuietly(stream);
      return;
    }
    switch (msg) {
      case ConnectTCP():
        tcpTargets.add('${msg.targetIP}:${msg.targetPort}');
        final SocketConn target;
        try {
          target = await SocketConn.connect(
            msg.targetIP,
            msg.targetPort,
            timeout: const Duration(seconds: 3),
          );
        } catch (_) {
          await closeQuietly(stream);
          return;
        }
        _conns.add(target);
        await join(stream, target);
        _conns.remove(target);
      case Ping():
        await writeMsg(stream, const Pong());
        await closeQuietly(stream);
      case CheckStatusRequest():
        var code = 1;
        final idx = msg.addr.lastIndexOf(':');
        try {
          final c = await SocketConn.connect(
            msg.addr.substring(0, idx),
            int.parse(msg.addr.substring(idx + 1)),
            timeout: const Duration(seconds: 2),
          );
          await c.close();
          code = 0;
        } catch (_) {}
        await writeMsg(stream, CheckStatusResponse(code: code));
        await closeQuietly(stream);
      case NewService():
        if (msg.type == 'mDNSFind') {
          final cfg = jsonDecode(msg.config) as Map<String, dynamic>;
          final list = mdns?.call(cfg['Service'] as String) ?? <MdnsResult>[];
          await writeMsg(
            stream,
            JsonResponse(
              code: 0,
              msg: 'Success',
              result: jsonEncode([for (final r in list) r.toJson()]),
            ),
          );
        } else {
          await writeMsg(
            stream,
            const JsonResponse(code: 1, msg: 'not supported'),
          );
        }
        await closeQuietly(stream);
      case DeleteGatewayJwt():
        deleteJwtRequests++;
        await writeMsg(stream, const OK());
        await closeQuietly(stream);
      default:
        await closeQuietly(stream);
    }
  }
}

/// 本机回显服务（扮演网关局域网里的目标）。
class EchoServer {
  EchoServer._(this._server);

  static Future<EchoServer> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final echo = EchoServer._(server);
    server.listen((socket) {
      echo._sockets.add(socket);
      socket.listen(
        socket.add,
        onError: (Object _) {},
        onDone: () {
          echo._sockets.remove(socket);
          socket.destroy();
        },
      );
    });
    return echo;
  }

  final ServerSocket _server;
  final Set<Socket> _sockets = <Socket>{};

  int get port => _server.port;

  Future<void> close() async {
    await _server.close();
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
  }
}

/// 取一个当前没有被监听的本机端口。
Future<int> unusedPort() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = server.port;
  await server.close();
  return port;
}

/// 轮询直到 [condition] 成立；超时则失败。
Future<void> waitUntil(
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  String reason = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('waitUntil: $reason', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
