import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:jaguar/jaguar.dart';
import 'package:jaguar_flutter_asset/jaguar_flutter_asset.dart';
import 'package:openiothub/app/service/internal_plugin_service.dart';
import 'package:openiothub/app/service/local_gateway_service.dart';
import 'package:openiothub/utils/app/check_auth.dart' as check;
import 'package:openiothub/ads/openiothub_ads.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub/network/openiothub_api.dart';
import 'package:openiothub/core/openiothub_constants.dart';
import 'package:openiothub_grpc_api/google/protobuf/wrappers.pb.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wechat_kit/wechat_kit.dart';

List<Map<String, bool>>? initList;

Future<void> init() async {
  await initBackgroundService();
  initForegroundService();
  initWakeLockService();
  try {
    await initAD();
  } catch (e) {
    debugPrint('initAD: $e');
  }
  initHttpAssets();
  initWechat();
  unawaited(Future.delayed(const Duration(milliseconds: 10), () {
    loadConfig();
    initGatewayService();
  }));
}

/// 启动后台服务：访问端服务与本机网关（都是进程内的 Dart 实现）。
Future<void> initBackgroundService() async {
  // 内置网页（VNC 等）要用的本机 WebSocket API。网关会话在 [loadConfig] 同步配置时建立。
  try {
    await OpenIoTHubServiceHolder.start();
  } catch (e, st) {
    debugPrint('initBackgroundService: $e\n$st');
  }
  // 本机网关只负责监听；是否用已保存的 JWT 登录由 [initGatewayService] 决定。
  await startLocalGatewayService();
}

Future<void> initHttpAssets() async {
  try {
    final server = Jaguar(
      address: Config.webStaticIp,
      port: Config.webStaticPort,
    );
    server.addRoute(serveFlutterAssets());
    await server.serve(logRequests: true);
    server.log.onRecord.listen((r) => debugPrint('==serve-log：$r'));
  } catch (e) {
    debugPrint('initHttpAssets: $e');
  }
}

Future<void> initWechat() async {
  bool agreed = await check.agreedPrivacyPolicy();
  // 如果同意了隐私政策或者不是安卓平台则初始化wechat_kit
  if (agreed || Platform.isIOS) {
    WechatKitPlatform.instance.registerApp(
      appId: WeChatConfig.wechatAppId,
      universalLink: WeChatConfig.wechatUniversalLink,
    );
  }
}

Future<void> loadConfig() async {
  if (!(await check.userSignedIn())) {
    return;
  }
  // 异步拉取配置与云端别名；别名写入本地后由 [CnameRefreshSignal] 通知列表刷新展示名。
  unawaited(_loadConfigChain());
}

Future<void> _loadConfigChain() async {
  try {
    await CnameManager.loadAllCnameFromRemote();
    final StringValue config = await UserManager.getAllConfig();
    await UtilApi.ping();
    await UtilApi.syncConfigWithJsonConfig(config.value);
  } catch (e, stackTrace) {
    debugPrint('loadConfig: $e');
    debugPrint('$stackTrace');
  }
}

Future<void> initAD() async {
  if (!Platform.isAndroid && !Platform.isIOS) {
    return;
  }
  initList = await initGTADsAD();
}

/// 仅做插件初始化与「关闭时」清理：前台服务在应用进入后台时再启动，回到前台或进程结束时停止，
/// 避免用户退出应用后通知仍残留、需再次打开才消失的问题。
Future<void> initForegroundService() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final bool? forgeRound = prefs.getBool(SharedPreferencesKey.forgeRoundTaskEnable);
  try {
    if (Platform.isAndroid && forgeRound != null && forgeRound) {
      InternalPluginService.instance.init();
    } else {
      await InternalPluginService.instance.stop();
    }
    await _syncWakeLockWithPrefs(prefs);
  } catch (e) {
    debugPrint('initForegroundService: $e');
  }
}

Future<void> _syncWakeLockWithPrefs(SharedPreferences prefs) async {
  final bool? wakeLockEnabled = prefs.getBool(SharedPreferencesKey.wakeLockEnabled);
  WakelockPlus.toggle(enable: wakeLockEnabled == true);
}

/// Android：开启「前台保活」时，仅在进入后台时启动前台服务，回到前台时停止；
/// [AppLifecycleState.detached] 时无论开关如何都尝试停止服务，避免进程结束后通知残留。
Future<void> handleAndroidForegroundServiceLifecycle(AppLifecycleState state) async {
  if (!Platform.isAndroid) {
    return;
  }

  debugPrint('[OpenIoTHub][lifecycle] $state');

  if (state == AppLifecycleState.detached) {
    try {
      final bool running = await InternalPluginService.instance.isRunningService;
      debugPrint('[OpenIoTHub][lifecycle] detached, isRunningService=$running');
      if (running) {
        await InternalPluginService.instance.stop();
      }
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _syncWakeLockWithPrefs(prefs);
    } catch (e) {
      debugPrint('handleAndroidForegroundServiceLifecycle detached: $e');
    }
    return;
  }

  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final bool forgeRound =
      prefs.getBool(SharedPreferencesKey.forgeRoundTaskEnable) == true;
  if (!forgeRound) {
    debugPrint('[OpenIoTHub][lifecycle] forgeRound off, skip FGS sync');
    return;
  }

  try {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        debugPrint('[OpenIoTHub][lifecycle] background -> start FGS if needed');
        InternalPluginService.instance.init();
        if (!await InternalPluginService.instance.isRunningService) {
          await InternalPluginService.instance.start();
        }
        WakelockPlus.enable();
        break;
      case AppLifecycleState.resumed:
        debugPrint('[OpenIoTHub][lifecycle] resumed -> stop FGS if running');
        if (await InternalPluginService.instance.isRunningService) {
          await InternalPluginService.instance.stop();
        }
        await _syncWakeLockWithPrefs(prefs);
        break;
      case AppLifecycleState.detached:
      case AppLifecycleState.inactive:
        break;
    }
  } catch (e) {
    debugPrint('handleAndroidForegroundServiceLifecycle: $e');
  }
}

Future<void> initGatewayService() async {
  SharedPreferences prefs = await SharedPreferences.getInstance();
  bool? autoStartGateway = prefs.getBool(SharedPreferencesKey.startGatewayWhenAppStart);
  try {
    if (autoStartGateway == null || autoStartGateway) {
      if (prefs.containsKey(SharedPreferencesKey.gatewayJwtKey) &&
          prefs.containsKey(SharedPreferencesKey.qrCodeForMobileAddKey)) {
        var gatewayJwt = prefs.getString(SharedPreferencesKey.gatewayJwtKey)!;
        await GatewayLoginManager.loginServerByToken(
          gatewayJwt,
          Config.gatewayGrpcIp,
          Config.gatewayGrpcPort,
        );
      }
    }
  } catch (e) {
    debugPrint('initGatewayService: $e');
  }
}

Future<void> initWakeLockService() async {
  SharedPreferences prefs = await SharedPreferences.getInstance();
  bool? wakeLockEnabled = prefs.getBool(SharedPreferencesKey.wakeLockEnabled);
  try {
    if (wakeLockEnabled != null) {
      WakelockPlus.toggle(enable: wakeLockEnabled);
    }
  } catch (e) {
    debugPrint('initWakeLockService: $e');
  }
}
