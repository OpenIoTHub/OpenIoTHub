class Config {
  // flutter serve web static file
  static String webStaticIp = "127.0.0.1";
  static int webStaticPort = 9000;

  // 修改上面的变量名称
  static String iotManagerGrpcIp = "api.iot-manager.iothub.cloud";
  // static int iotManagerGrpcPort = 8881;
  static int iotManagerGrpcPort = 50051;
  static String iotManagerHttpIp = "api.iot-manager.iothub.cloud";

  // 本机网关的 grpc 地址，以及内置扫码页端口（与 Go 版 gateway-go 相同）
  static String gatewayGrpcIp = "127.0.0.1";
  static int gatewayGrpcPort = 55443;
  static int gatewayHttpPort = 34323;

  // 访问端后台服务（进程内的 openiothub_service）在本机的地址：端口映射、内置网页都经它访问
  static String webgRpcIp = "127.0.0.1";
  //http的api，目前主要是vnc的websocket（/proxy/ws/connect/websockify）
  //  启动时若端口被占用会改成实际监听的端口，见 OpenIoTHubServiceHolder.start
  static int webRestfulPort = 2080;

  static String mdnsBaseTcpService = '_tcp.local.';
  static String mdnsBaseUdpService = '_udp.local.';

  static String mdnsTypeExplorer = '_services._dns-sd._udp';

  static String mdnsIoTDeviceService = '_iotdevice._tcp';
  static String mdnsGatewayService = '_openiothub-gateway._tcp';
}
