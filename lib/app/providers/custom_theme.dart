import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:openiothub/core/openiothub_constants.dart';
import 'package:openiothub/utils/app/openiothub_desktop_layout.dart';
import 'package:system_theme/system_theme.dart';

/// 主题模式枚举
enum AppThemeMode {
  /// 自动模式，跟随系统设置
  automatic,

  /// 浅色模式
  light,

  /// 深色模式
  dark;

  /// 从字符串转换为枚举
  static AppThemeMode fromString(String value) {
    switch (value.toLowerCase()) {
      case 'automatic':
        return AppThemeMode.automatic;
      case 'light':
        return AppThemeMode.light;
      case 'dark':
        return AppThemeMode.dark;
      default:
        return AppThemeMode.automatic;
    }
  }

  /// 转换为字符串（用于持久化）
  String toValue() {
    switch (this) {
      case AppThemeMode.automatic:
        return 'automatic';
      case AppThemeMode.light:
        return 'light';
      case AppThemeMode.dark:
        return 'dark';
    }
  }

  /// 转换为 Flutter 的 ThemeMode
  ThemeMode toThemeMode() {
    switch (this) {
      case AppThemeMode.automatic:
        return ThemeMode.system;
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
    }
  }
}

/// SharedPreferences 键名常量
class _ThemeKeys {
  // 使用旧的键名以保持向后兼容性
  static const String themeMode = 'theme'; // 保持与旧代码兼容
  static const String themeColor = 'theme_color';
  static const String useSystemAccent = 'theme_use_system_accent';
}

/// 自定义主题管理器
///
/// 负责管理应用的主题模式（浅色/深色/自动）和主题颜色
/// 使用 ChangeNotifier 实现状态管理，支持 Provider 模式
class CustomTheme with ChangeNotifier {
  AppThemeMode _themeMode = AppThemeMode.automatic;
  bool _useSystemAccent = true;
  Color _customPrimaryColor = ThemeUtils.defaultPrimaryForCurrentPlatform;
  bool _isInitialized = false;
  StreamSubscription<SystemAccentColor>? _systemAccentSubscription;

  /// 是否已初始化
  bool get isInitialized => _isInitialized;

  /// 当前主题模式
  AppThemeMode get themeMode => _themeMode;

  /// 是否使用系统强调色（[system_theme]）
  bool get useSystemAccent => _useSystemAccent;

  /// 用户上次选择的固定主题色（非「跟随系统」时的色值；跟随系统时仍保留供切换回来）
  Color get customPrimaryColor => _customPrimaryColor;

  /// 当前生效的主色：跟随系统时为 [SystemTheme.accentColor.accent]
  Color get primaryColor =>
      _useSystemAccent ? SystemTheme.accentColor.accent : _customPrimaryColor;

  /// 当前主题模式对应的字符串值（向后兼容）
  @Deprecated('使用 themeMode 代替')
  String get themeValue => _themeMode.toValue();

  /// 构造函数
  ///
  /// 注意：初始化是异步的，使用 [initialize] 方法确保数据已加载
  CustomTheme() {
    _initialize();
  }

  @override
  void dispose() {
    _systemAccentSubscription?.cancel();
    super.dispose();
  }

  void _attachSystemAccentListener() {
    _systemAccentSubscription?.cancel();
    _systemAccentSubscription = null;
    if (!_useSystemAccent) return;
    _systemAccentSubscription = SystemTheme.onChange.listen((_) {
      notifyListeners();
    });
  }

  /// 异步初始化主题数据
  ///
  /// 从 SharedPreferences 加载保存的主题模式和颜色
  Future<void> initialize() async {
    if (_isInitialized) return;
    await _loadThemeData();
  }

  /// 内部初始化方法
  Future<void> _initialize() async {
    try {
      await _loadThemeData();
    } catch (e) {
      // 初始化失败时使用默认值
      debugPrint('Failed to initialize theme: $e');
    }
  }

  /// 从 SharedPreferences 加载主题数据
  Future<void> _loadThemeData() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // 加载主题模式；无记录时视为全新安装，默认「跟随系统」亮暗并写入 prefs
      final themeModeString = prefs.getString(_ThemeKeys.themeMode);
      if (themeModeString != null) {
        _themeMode = AppThemeMode.fromString(themeModeString);
      } else {
        _themeMode = AppThemeMode.automatic;
        await prefs.setString(
          _ThemeKeys.themeMode,
          AppThemeMode.automatic.toValue(),
        );
      }

      final useSystemPref = prefs.getBool(_ThemeKeys.useSystemAccent);
      final colorValue = prefs.getInt(_ThemeKeys.themeColor);
      if (useSystemPref != null) {
        _useSystemAccent = useSystemPref;
        if (colorValue != null) {
          _customPrimaryColor = Color(colorValue);
        }
      } else {
        // 旧版仅保存了 theme_color：视为用户显式选色
        if (colorValue != null) {
          _useSystemAccent = false;
          _customPrimaryColor = Color(colorValue);
          await prefs.setBool(_ThemeKeys.useSystemAccent, false);
        } else {
          // 全新安装：默认使用 system_theme 提供的系统强调色
          _useSystemAccent = true;
          _customPrimaryColor = ThemeUtils.defaultPrimaryForCurrentPlatform;
          await prefs.setBool(_ThemeKeys.useSystemAccent, true);
          await SystemTheme.accentColor.load();
        }
      }

      _isInitialized = true;
      _attachSystemAccentListener();
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading theme data: $e');
      _isInitialized = true; // 即使失败也标记为已初始化，使用默认值
      _attachSystemAccentListener();
    }
  }

  /// 设置主题模式
  ///
  /// [mode] 要设置的主题模式
  Future<void> setThemeMode(AppThemeMode mode) async {
    if (_themeMode == mode) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      _themeMode = mode;
      await prefs.setString(_ThemeKeys.themeMode, mode.toValue());
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting theme mode: $e');
      rethrow;
    }
  }

  /// 设置主题模式（字符串形式，向后兼容）
  ///
  /// [value] 主题模式字符串：'automatic', 'light', 或 'dark'
  @Deprecated('使用 setThemeMode(AppThemeMode) 代替')
  Future<void> setThemeValue(String value) async {
    await setThemeMode(AppThemeMode.fromString(value));
  }

  /// 设置主题颜色
  ///
  /// [color] 要设置的主题颜色
  Future<void> setThemeColor(Color color) async {
    if (!_useSystemAccent && _customPrimaryColor == color) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      _useSystemAccent = false;
      _customPrimaryColor = color;
      await prefs.setBool(_ThemeKeys.useSystemAccent, false);
      await prefs.setInt(_ThemeKeys.themeColor, color.toARGB32());
      _attachSystemAccentListener();
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting theme color: $e');
      rethrow;
    }
  }

  /// 使用系统强调色（与系统设置一致，桌面端可由 [SystemTheme.onChange] 更新）
  Future<void> setUseSystemAccent() async {
    if (_useSystemAccent) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      _useSystemAccent = true;
      await prefs.setBool(_ThemeKeys.useSystemAccent, true);
      _attachSystemAccentListener();
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting system accent: $e');
      rethrow;
    }
  }

  /// 设置主题颜色（直接设置，不持久化）
  ///
  /// 注意：此方法不会保存到 SharedPreferences，仅用于临时设置
  /// 使用 [setThemeColor] 来持久化设置
  set primaryColor(Color color) {
    if (!_useSystemAccent && _customPrimaryColor == color) return;
    _useSystemAccent = false;
    _customPrimaryColor = color;
    _attachSystemAccentListener();
    notifyListeners();
  }

  /// 获取当前主题模式对应的 ThemeMode
  ThemeMode getThemeMode() {
    return _themeMode.toThemeMode();
  }

  /// 判断当前是否为浅色主题
  ///
  /// 如果主题模式为自动，则根据系统设置判断
  bool isLightTheme() {
    switch (_themeMode) {
      case AppThemeMode.automatic:
        return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.light;
      case AppThemeMode.light:
        return true;
      case AppThemeMode.dark:
        return false;
    }
  }

  /// 获取主题值（向后兼容方法）
  ///
  /// 从 SharedPreferences 读取，如果不存在则返回当前值
  @Deprecated('使用 themeMode 属性代替')
  Future<String> getThemeValue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final themeValuePrefs = prefs.getString(_ThemeKeys.themeMode);
      return themeValuePrefs ?? _themeMode.toValue();
    } catch (e) {
      debugPrint('Error getting theme value: $e');
      return _themeMode.toValue();
    }
  }
}

/// 主题数据生成器
///
/// 提供静态方法用于生成浅色和深色主题数据
class CustomThemes {
  /// 获取浅色主题
  ///
  /// [primaryColor] 主题的主色调
  static ThemeData getLightTheme(Color primaryColor) {
    return ThemeData(
      useMaterial3: false, // 保持 Material 2 风格
      brightness: Brightness.light,
      visualDensity:
          openIoTHubUseDesktopHomeLayout
              ? VisualDensity.compact
              : VisualDensity.standard,
      primarySwatch: _createMaterialColor(primaryColor),
      primaryColor: primaryColor,
      colorScheme: ColorScheme.light(
        primary: primaryColor,
        secondary: primaryColor,
      ),
      textTheme: _buildTextTheme(Brightness.light),
      iconTheme: IconThemeData(color: primaryColor),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.fromLTRB(16, 0, 16, 0),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        selectedItemColor: primaryColor,
        unselectedItemColor: Colors.grey,
        backgroundColor: Colors.white,
        elevation: 8,
        selectedLabelStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: const TextStyle(fontSize: 11),
      ),
      bottomAppBarTheme: const BottomAppBarThemeData(color: Colors.white),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primaryColor,
        foregroundColor: Colors.white,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: primaryColor,
        foregroundColor: Colors.white,
        elevation: 0,
        systemOverlayStyle: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          systemNavigationBarColor: Colors.white,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  /// 获取深色主题
  ///
  /// [primaryColor] 主题的主色调
  static ThemeData getDarkTheme(Color primaryColor) {
    const Color darkSurfaceColor = Color(0xFF121212);
    const Color darkAccentColor = Color(0xFF1E1E1E);

    return ThemeData(
      useMaterial3: false, // 保持 Material 2 风格
      brightness: Brightness.dark,
      visualDensity:
          openIoTHubUseDesktopHomeLayout
              ? VisualDensity.compact
              : VisualDensity.standard,
      primarySwatch: _createMaterialColor(primaryColor),
      primaryColor: darkAccentColor,
      scaffoldBackgroundColor: darkSurfaceColor,
      colorScheme: ColorScheme.dark(
        primary: primaryColor,
        secondary: primaryColor,
        surface: darkSurfaceColor,
      ),
      textTheme: _buildTextTheme(Brightness.dark),
      iconTheme: IconThemeData(color: primaryColor),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.fromLTRB(16, 0, 16, 0),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        selectedItemColor: primaryColor,
        unselectedItemColor: Colors.grey,
        backgroundColor: darkAccentColor,
        elevation: 8,
        selectedLabelStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: const TextStyle(fontSize: 11),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: darkAccentColor,
        foregroundColor: Colors.white,
        elevation: 0,
        systemOverlayStyle: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          systemNavigationBarColor: Colors.black,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 2,
        color: darkAccentColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  /// 统一文字主题：标题 16 加粗，副标题/正文灰色
  static TextTheme _buildTextTheme(Brightness brightness) {
    final base =
        brightness == Brightness.dark
            ? Typography.material2018().white
            : Typography.material2018().black;
    final grey =
        brightness == Brightness.dark ? const Color(0xFFB0B0B0) : Colors.grey;
    return TextTheme(
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.bold,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.bold,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: base.bodyLarge?.copyWith(fontSize: 16),
      bodyMedium: base.bodyMedium?.copyWith(fontSize: 14),
      bodySmall: base.bodySmall?.copyWith(fontSize: 12, color: grey),
      labelLarge: base.labelLarge?.copyWith(fontSize: 14),
    );
  }

  /// 将 Color 转换为 MaterialColor
  ///
  /// 生成包含不同深浅度的 MaterialColor，用于 Material Design 组件
  /// [color] 基础颜色
  static MaterialColor _createMaterialColor(Color color) {
    final List<double> strengths = <double>[0.05];
    final Map<int, Color> swatch = <int, Color>{};
    final int r = (color.r * 255.0).round() & 0xff;
    final int g = (color.g * 255.0).round() & 0xff;
    final int b = (color.b * 255.0).round() & 0xff;

    // 生成不同强度的颜色
    for (int i = 1; i < 10; i++) {
      strengths.add(0.1 * i);
    }

    for (final double strength in strengths) {
      final double ds = 0.5 - strength;
      swatch[(strength * 1000).round()] = Color.fromRGBO(
        r + ((ds < 0 ? r : (255 - r)) * ds).round(),
        g + ((ds < 0 ? g : (255 - g)) * ds).round(),
        b + ((ds < 0 ? b : (255 - b)) * ds).round(),
        1,
      );
    }
    return MaterialColor(color.toARGB32(), swatch);
  }
}
