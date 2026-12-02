class Config {
// flutter serve web static file
  static String webStaticIp = "127.0.0.1";
  static int webStaticPort = 9000;

  // 修改上面的变量名称
  static String iotManagerGrpcIp = "api.iot-manager.iothub.cloud";
  // static int iotManagerGrpcPort = 8881;
  static int iotManagerGrpcPort = 50051;
  static String iotManagerHttpIp = "api.iot-manager.iothub.cloud";

  // 本机网关的grpc地址
  static String gatewayGrpcIp = "127.0.0.1";
  static int gatewayGrpcPort = 55443;

  // 访问端后台服务（进程内的 openiothub_service）在本机的地址：端口映射、内置网页都经它访问
  static String webgRpcIp = "127.0.0.1";
//http的api，目前主要是vnc的websocket（/proxy/ws/connect/websockify）
//  Go 动态库（本机网关仍在用）会占用它写死的 2080，所以这里错开；
//  启动时若端口被占用会改成实际监听的端口，见 OpenIoTHubServiceHolder.start
  static int webRestfulPort = 2081;

  static String mdnsBaseTcpService = '_tcp.local.';
  static String mdnsBaseUdpService = '_udp.local.';

  static String mdnsTypeExplorer = '_services._dns-sd._udp';

  static String mdnsIoTDeviceService = '_iotdevice._tcp';
  static String mdnsGatewayService = '_openiothub-gateway._tcp';
}
