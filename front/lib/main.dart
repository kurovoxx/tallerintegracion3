import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import 'core/database/app_database_manager.dart';
import 'core/services/authed_client.dart';
import 'core/services/insecure_http.dart';
import 'core/services/mobile_notifications.dart';
import 'core/services/note_links.dart';
import 'core/services/session_expiry_navigation.dart';
import 'core/services/session_manager.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/main_shell.dart';
import 'features/auth/login_screen.dart';
import 'features/notes/note_copy_runner.dart';

Future<void> main() async {
  // Confianza por huella del certificado de Pillán en desktop/móvil.
  // En web el navegador valida TLS. Debe ir antes de cualquier http.Client.
  configurePillanCertificateTrust();
  WidgetsFlutterBinding.ensureInitialized();
  // Modo de color guardado (neobrutalista por defecto, o UCT).
  await AppThemeController.load();
  SessionManager.onSessionExpired = sessionExpiredNavigator(appNavigatorKey);
  final hasPersistedSession = await AuthedHttp.restorePersistedSession();
  // Enlace compartido `/notes/<uuid>` (pathname o hash): se conserva el
  // destino aunque el usuario deba iniciar sesión primero.
  final initialNoteId = extractDeepLinkedNoteId(Uri.base);
  if (MobileNotifications.supported) {
    await MobileNotifications.instance.initializePush();
  }
  unawaited(
    MobileNotifications.instance.clearOtherSession(
      SessionManager.currentUserId,
    ),
  );
  runApp(
    TallerIntegracionApp(
      home: hasPersistedSession
          ? MainShell(
              userData: SessionManager.user,
              initialIndex: 0,
              initialNoteId: initialNoteId,
            )
          : LoginScreen(initialNoteId: initialNoteId),
    ),
  );
}

class TallerIntegracionApp extends StatefulWidget {
  const TallerIntegracionApp({super.key, this.home});

  final Widget? home;

  @override
  State<TallerIntegracionApp> createState() => _TallerIntegracionAppState();
}

class _TallerIntegracionAppState extends State<TallerIntegracionApp>
    with WidgetsBindingObserver {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Cierre controlado de SQLite: espera operaciones en vuelo antes de que
    // el proceso termine (evita "isolate channel connection was closed").
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await AppDatabaseManager.instance.close();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AuthedHttp.refreshIfExpired());
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // El tema se recalcula al cambiar el modo de color (neobrutalista/UCT).
    return ValueListenableBuilder<AppColorMode>(
      valueListenable: AppThemeController.mode,
      builder: (context, _, _) => MaterialApp(
        title: 'Sigma Academy',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        navigatorKey: appNavigatorKey,
        // Avisos que sobreviven a la pantalla (p. ej. una copia que termina
        // después de volver atrás).
        scaffoldMessengerKey: appScaffoldMessengerKey,
        home: widget.home ?? const LoginScreen(),
      ),
    );
  }
}
