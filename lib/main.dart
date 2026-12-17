import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:hive_flutter/adapters.dart';
import 'package:safirah/services/update_service.dart';
import 'package:upgrader/upgrader.dart';
import 'core/network/remote_request.dart';
import 'core/notifications/firebase_messaging_service.dart';
import 'core/notifications/notification_bootstrap.dart';
import 'core/state/app_restart_controller.dart';
import 'core/state/app_startup_shell.dart';
import 'package:safirah/injection.dart' as di;
import 'core/database/sync_auto_runner.dart';
import 'core/database/sync_failed_notifier.dart';
import 'core/monitoring/firebase_monitoring_service.dart';
import 'core/theme/theme.dart';
import 'core/widgets/bottomNavbar/bottom_navigation_bar_of_mange_league_widget.dart';
import 'core/widgets/bottomNavbar/bottom_navigation_bar_widget.dart';
import 'features/notifications/presentation/state_mangment/notifications_riverpod.dart';
import 'features/profile/presentation/riverpod/setting_riverpod.dart';
import 'features/shop/category/data/model/category_data.dart';
import 'features/shop/home/data/model/section_data.dart';
import 'features/shop/home/data/model/section_with_product_data.dart';
import 'features/shop/productManagement/detailsProducts/data/model/color_data.dart';
import 'features/shop/productManagement/detailsProducts/data/model/discount_model.dart';
import 'features/shop/productManagement/detailsProducts/data/model/paginated_products_list_data.dart';
import 'features/shop/productManagement/detailsProducts/data/model/product_data.dart';
import 'features/shop/shoppingBag/cart/presentation/riverpod/cart_riverpod.dart';
import 'generated/l10n.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'services/auth/auth.dart';
import 'features/authorization/authorization_sync_runner.dart';
import 'core/deep_links/deep_link_service.dart';
import 'features/splash/presentation/pages/app_launch_splash_page.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);

  // 1. Explicit Firebase Core Initialization
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
    if (kDebugMode) {
      print('✅ [FirebaseCore]: Firebase initialized successfully.');
    }
  } catch (e, stack) {
    if (kDebugMode) {
      print('⚠️ [FirebaseCore] initializeApp error: $e\n$stack');
    }
  }

  // 2. Initialize Crashlytics & Performance Monitoring
  await FirebaseMonitoringService.init();

  // 3. Dispatch a real non-fatal test error in debug mode to verify Firebase Console
  if (kDebugMode) {
    await FirebaseMonitoringService.testCrashReporting();
  }

  // 4. Initialize notifications asynchronously without blocking app launch
  unawaited(NotificationBootstrap.I.init(debug: kDebugMode));

  RemoteRequest.initDio();
  await Hive.initFlutter();
  Hive.registerAdapter(SectionAndProductDataAdapter());
  Hive.registerAdapter(SectionDataAdapter());
  Hive.registerAdapter(PaginatedProductsListAdapter());
  Hive.registerAdapter(CategoryDataAdapter());
  Hive.registerAdapter(ProductDataAdapter());
  Hive.registerAdapter(ColorOfProductDataAdapter());
  Hive.registerAdapter(DiscountModelAdapter());
  await di.init();
  await Auth().onInit();
  runApp(const AppRestartController(child: MyApp()));
}
class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key});

  @override
  ConsumerState<MyApp> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp> {
  SyncAutoRunner? _syncAutoRunner;
  SyncFailedNotifier? _syncFailedNotifier;
  AuthorizationSyncRunner? _authorizationSyncRunner;
  late final Upgrader _upgrader;

  @override
  void initState() {
    // Start deep link listener as early as possible.
    // ignore: discarded_futures
    DeepLinkService.I.start();

    FirebaseMessagingService.I.getDeviceToken().then((t) {
      if (t != null) {
        debugPrint('Device Token: $t -----');
        debugPrint('Device Token: ${Auth().token}');
        Auth().setFcmToken(t);
      }
    });

    // ✅ مزامنة احترافية (عند التشغيل + عند رجوع النت)
    // تم تجميع المنطق في خدمة واحدة SyncAutoRunner لسهولة الصيانة ومنع التكرار.
    Future.microtask(() async {
      _syncAutoRunner = di.sl<SyncAutoRunner>();
      await _syncAutoRunner!.start();

      // ✅ Authorization: sync roles->permissions on app start + on connectivity regained
      _authorizationSyncRunner = di.sl<AuthorizationSyncRunner>();
      await _authorizationSyncRunner!.start();

      // ✅ مراقبة أخطاء المزامنة المتأخرة (FAILED) وعرضها للمستخدم
      _syncFailedNotifier = SyncFailedNotifier(
        db: di.sl(),
        navigatorKey: appNavigatorKey,
      )..start();
    });

    if (Auth().loggedIn) {
      FirebaseMessagingService.I.onRefreshUnread = () {
        ref.read(unreadCountProvider.notifier).refresh();
      };
      FirebaseMessagingService.I.onSetUnread = (c) {
        ref.read(unreadCountProvider.notifier).set(c);
      };
      Future.microtask(() => ref.read(unreadCountProvider.notifier).refresh());
      Future.microtask(() => ref.read(getCartCountProvider.notifier).refresh());
    } else {
      FirebaseMessagingService.I.onRefreshUnread = null;
      FirebaseMessagingService.I.onSetUnread = null;
    }
    super.initState();
    _upgrader = Upgrader(
      //debugDisplayAlways: true,
      debugLogging: true,
      durationUntilAlertAgain: const Duration(
        days: 1,
      ),
      countryCode: 'US',
      languageCode: 'en',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      GooglePlayUpdateService.checkForUpdate();
    });
  }

  @override
  void dispose() {
    FirebaseMessagingService.I.onRefreshUnread = null;
    FirebaseMessagingService.I.onSetUnread = null;
    // ignore: discarded_futures
    DeepLinkService.I.dispose();
    // ignore: unawaited_futures
    _syncAutoRunner?.dispose();
    // ignore: unawaited_futures
    _authorizationSyncRunner?.dispose();
    // ignore: unawaited_futures
    _syncFailedNotifier?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locale = ref.watch(languageProvider);
    return ScreenUtilInit(
      designSize: const Size(360, 690),
      minTextAdapt: false,
      splitScreenMode: false,
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        navigatorObservers: [
          FirebaseMonitoringService.navigationObserver,
        ],
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: const [
          S.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [
          Locale('ar'),
        ],
        theme: lightTheme,

        builder: (context, child) {
          if (!Platform.isIOS) return child!;

          return UpgradeAlert(
            navigatorKey: appNavigatorKey,
            upgrader: _upgrader,
            dialogStyle: UpgradeDialogStyle.cupertino,
            showIgnore: false,
            showLater: true,
            showReleaseNotes: true,
            child: child!,
          );
        },

        home: AppLaunchSplashPage(
          onSplashFinished: DeepLinkService.I.markSplashCompleted,
          child: const _StartupAppShellGate(),
        ),
      ),
    );



    // return ScreenUtilInit(
    //   designSize: const Size(360, 690),
    //   minTextAdapt: false,
    //   splitScreenMode: false,
    //   child: MaterialApp(
    //     navigatorKey: appNavigatorKey,
    //
    //     debugShowCheckedModeBanner: false,
    //     locale: locale,
    //     localizationsDelegates: const [
    //       S.delegate,
    //       GlobalMaterialLocalizations.delegate,
    //       GlobalWidgetsLocalizations.delegate,
    //       GlobalCupertinoLocalizations.delegate,
    //     ],
    //     supportedLocales: const [
    //       Locale('ar'),
    //       //Locale('en'),
    //     ],
    //     theme: lightTheme,
    //     home:Platform.isIOS? UpgradeAlert(
    //       dialogStyle: UpgradeDialogStyle.cupertino,
    //       upgrader: Upgrader(
    //           debugDisplayAlways: true,
    //           debugLogging: true
    //
    //       ),
    //
    //       child: AppLaunchSplashPage(
    //         onSplashFinished: DeepLinkService.I.markSplashCompleted,
    //         child: _StartupAppShellGate(),
    //       ),
    //     ):AppLaunchSplashPage(
    //       onSplashFinished: DeepLinkService.I.markSplashCompleted,
    //       child: _StartupAppShellGate(),
    //     ),
    //   ),
    // );
  }
}

class _StartupAppShellGate extends StatefulWidget {
  const _StartupAppShellGate();

  @override
  State<_StartupAppShellGate> createState() => _StartupAppShellGateState();
}

class _StartupAppShellGateState extends State<_StartupAppShellGate> {
  AppStartupSection? _startupSection;
  bool _didReportDeepLinkReady = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadStartupSection);
  }

  Future<void> _loadStartupSection() async {
    final startupSection = await AppStartupShellPreference.resolveInitialSection();
    if (!mounted) return;

    setState(() {
      _startupSection = startupSection;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_startupSection != null && !_didReportDeepLinkReady) {
      _didReportDeepLinkReady = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        DeepLinkService.I.markStartupShellReady();
      });
    }

    switch (_startupSection) {
      case AppStartupSection.shop:
        return const BottomNavigationBarWidget();
      case AppStartupSection.leagues:
        return const BottomNavigationBarOfMangeLeagueWidget();
      case null:
        return const SizedBox.expand(
          key: ValueKey('startup-shell-loading'),
        );
    }
  }
}

