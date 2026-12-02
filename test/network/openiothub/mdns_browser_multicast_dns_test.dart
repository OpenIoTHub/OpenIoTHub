import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multicast_dns/multicast_dns.dart';
import 'package:openiothub/network/openiothub/mdns_browser_multicast_dns.dart';

/// 不碰网络的假 mDNS 客户端：按「记录类型 + 名字」返回预置的记录。
class _FakeMDnsClient implements MDnsClient {
  _FakeMDnsClient(this.records, {this.failOnStart = false});

  final Map<String, List<ResourceRecord>> records;
  final bool failOnStart;
  bool started = false;
  bool stopped = false;
  final List<String> queries = <String>[];

  @override
  Future<Iterable<NetworkInterface>> allInterfacesFactory(
    InternetAddressType type,
  ) async => const <NetworkInterface>[];

  @override
  Future<void> start({
    InternetAddress? listenAddress,
    NetworkInterfacesFactory? interfacesFactory,
    int mDnsPort = 5353,
    InternetAddress? mDnsAddress,
    Function? onError,
  }) async {
    if (failOnStart) throw const SocketException('no multicast');
    started = true;
  }

  @override
  void stop() => stopped = true;

  @override
  Stream<T> lookup<T extends ResourceRecord>(
    ResourceRecordQuery query, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    final key = '${query.resourceRecordType}:${query.fullyQualifiedName}';
    queries.add(key);
    return Stream<T>.fromIterable(
      (records[key] ?? const <ResourceRecord>[]).whereType<T>(),
    );
  }
}

void main() {
  const ptr = ResourceRecordType.serverPointer;
  const srv = ResourceRecordType.service;
  const txt = ResourceRecordType.text;
  const a = ResourceRecordType.addressIPv4;
  const aaaa = ResourceRecordType.addressIPv6;
  final validUntil = DateTime.now()
      .add(const Duration(seconds: 120))
      .millisecondsSinceEpoch;

  test('按类型浏览：解析出实例名、主机、端口、TXT 与地址', () async {
    final client = _FakeMDnsClient({
      '$ptr:_http._tcp.local': [
        PtrResourceRecord(
          '_http._tcp.local',
          validUntil,
          domainName: 'My NAS._http._tcp.local',
        ),
        // 没有 SRV 记录的实例被丢弃
        PtrResourceRecord(
          '_http._tcp.local',
          validUntil,
          domainName: 'ghost._http._tcp.local',
        ),
      ],
      '$srv:My NAS._http._tcp.local': [
        SrvResourceRecord(
          'My NAS._http._tcp.local',
          validUntil,
          target: 'nas.local',
          port: 8080,
          priority: 0,
          weight: 0,
        ),
      ],
      '$txt:My NAS._http._tcp.local': [
        TxtResourceRecord(
          'My NAS._http._tcp.local',
          validUntil,
          text: 'name=NAS\nid=abc\n',
        ),
      ],
      '$a:nas.local': [
        IPAddressResourceRecord(
          'nas.local',
          validUntil,
          address: InternetAddress('192.168.1.20'),
        ),
      ],
      '$aaaa:nas.local': [
        IPAddressResourceRecord(
          'nas.local',
          validUntil,
          address: InternetAddress('fe80::1'),
        ),
      ],
    });
    final browser = MulticastDnsBrowser(clientFactory: () => client);

    // 结尾的点与 .local 后缀都能接受
    final results = await browser.browse(
      '_http._tcp.local.',
      const Duration(milliseconds: 50),
    );

    expect(results, hasLength(1));
    final r = results.single;
    expect(r.instance, 'My NAS');
    expect(r.service, '_http._tcp');
    expect(r.domain, 'local');
    expect(r.hostName, 'nas.local.');
    expect(r.port, 8080);
    expect(r.text, ['name=NAS', 'id=abc']);
    expect(r.addrIPv4, ['192.168.1.20']);
    expect(r.addrIPv6, ['fe80::1']);
    expect(r.ttl, greaterThan(0));
    expect(client.started, isTrue);
    expect(client.stopped, isTrue);
  });

  test('服务类型枚举：返回形如 _http._tcp.local 的类型名，不做解析', () async {
    final client = _FakeMDnsClient({
      '$ptr:_services._dns-sd._udp.local': [
        PtrResourceRecord(
          '_services._dns-sd._udp.local',
          validUntil,
          domainName: '_http._tcp.local',
        ),
        PtrResourceRecord(
          '_services._dns-sd._udp.local',
          validUntil,
          domainName: '_ssh._tcp.local.',
        ),
        // 重复的应答只算一次
        PtrResourceRecord(
          '_services._dns-sd._udp.local',
          validUntil,
          domainName: '_http._tcp.local',
        ),
      ],
    });
    final browser = MulticastDnsBrowser(clientFactory: () => client);

    final results = await browser.browse(
      '_services._dns-sd._udp',
      const Duration(milliseconds: 50),
    );

    expect(results.map((r) => r.instance).toSet(), {
      '_http._tcp.local',
      '_ssh._tcp.local',
    });
    expect(results.every((r) => r.addrIPv4.isEmpty && r.port == 0), isTrue);
    expect(client.queries, ['$ptr:_services._dns-sd._udp.local']);
    expect(client.stopped, isTrue);
  });

  test('客户端启动失败（没有组播权限等）时返回空列表', () async {
    final client = _FakeMDnsClient({}, failOnStart: true);
    final browser = MulticastDnsBrowser(clientFactory: () => client);

    final results = await browser.browse(
      '_http._tcp',
      const Duration(milliseconds: 50),
    );

    expect(results, isEmpty);
  });

  test('空类型直接返回空列表', () async {
    var created = 0;
    final browser = MulticastDnsBrowser(
      clientFactory: () {
        created++;
        return _FakeMDnsClient({});
      },
    );

    expect(
      await browser.browse(' . ', const Duration(milliseconds: 50)),
      isEmpty,
    );
    expect(created, 0);
  });
}
