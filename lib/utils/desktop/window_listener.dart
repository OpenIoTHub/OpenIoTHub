import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:window_manager/window_manager.dart';

/// 桌面端窗口事件监听器。关闭窗口时先关闭访问端服务（断开网关会话、释放端口映射），
/// 再直接退出进程，避免本机网关所在的 Go FFI 后台 Isolate 在主窗口关闭后残留。
class OpenIoTHubWindowListener extends WindowListener {
  bool _closing = false;

  @override
  void onWindowClose() {
    debugPrint('onWindowClose');
    if (_closing) return;
    _closing = true;
    unawaited(_closeServiceAndExit());
  }

  Future<void> _closeServiceAndExit() async {
    try {
      // 窗口已经在关闭了，这里只做尽力而为的清理：超时也照常退出，剩下的连接由系统回收
      await OpenIoTHubServiceHolder.close().timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('onWindowClose: $e');
    }
    exit(0);
  }
}
