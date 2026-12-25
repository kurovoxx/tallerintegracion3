import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';

/// FCM entrega los mensajes con notification cuando la app está cerrada.
/// En primer plano la presentación queda a cargo de MobileNotifications.
class PushMessaging {
  static const _key = 'push.registeredToken';
  FirebaseMessaging? _messaging;
  String? _registered;
  DateTime? _renewAt;
  final inboxRequested = ValueNotifier(false);
  final tokenChanged = ValueNotifier(0);

  Future<void> initialize(
    Future<void> Function(RemoteMessage) foreground,
    BackgroundMessageHandler background,
  ) async {
    try {
      await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;
      _messaging = messaging;
      messaging.onTokenRefresh.listen((token) {
        if (token == _registered) return;
        _registered = null;
        tokenChanged.value++;
      }, onError: (Object _) => _registered = null);
      FirebaseMessaging.onMessage.listen((message) {
        if (message.data['screen'] == 'inbox') {
          unawaited(foreground(message));
        }
      });
      FirebaseMessaging.onBackgroundMessage(background);
      FirebaseMessaging.onMessageOpenedApp.listen(_open);
      final initial = await messaging.getInitialMessage();
      if (initial != null) _open(initial);
    } catch (_) {
      debugPrint('FCM no disponible. Se mantienen los avisos locales.');
    }
  }

  void _open(RemoteMessage message) {
    if (message.data['screen'] == 'inbox') inboxRequested.value = true;
  }

  Future<bool> _update(String jwt, String token, {bool remove = false}) async {
    final uri = Uri.parse('$socialApiBaseUrl/push/device');
    final method = remove ? http.delete : http.put;
    final response = await method(
      uri,
      headers: {
        'Authorization': 'Bearer $jwt',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'token': token}),
    ).timeout(const Duration(seconds: 5));
    return response.statusCode == 204;
  }

  Future<bool> register(SharedPreferences prefs, String? jwt) async {
    final messaging = _messaging;
    if (messaging == null || jwt == null) return false;
    if (_registered != null && DateTime.now().isBefore(_renewAt!)) return true;
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS &&
          await messaging.getAPNSToken() == null) {
        return false;
      }
      await messaging.setAutoInitEnabled(true);
      final token = await messaging.getToken().timeout(
        const Duration(seconds: 8),
      );
      if (token == null || !await _update(jwt, token)) return false;
      final previous = prefs.getString(_key);
      if (previous != null && previous != token) {
        await _update(jwt, previous, remove: true);
      }
      await prefs.setString(_key, token);
      _registered = token;
      _renewAt = DateTime.now().add(const Duration(days: 1));
      return true;
    } catch (_) {
      debugPrint('No se pudo registrar FCM. Se reintentará al sincronizar.');
      return false;
    }
  }

  Future<void> unregister(SharedPreferences prefs, String? jwt) async {
    _registered = null;
    final token = prefs.getString(_key);
    if (token != null && jwt != null) {
      try {
        await _update(jwt, token, remove: true);
      } catch (_) {
        // También se invalida en Firebase si Social no está disponible.
      }
    }
    try {
      await _messaging?.setAutoInitEnabled(false);
      await _messaging?.deleteToken().timeout(const Duration(seconds: 5));
    } catch (_) {
      debugPrint('No se pudo invalidar el token FCM.');
    }
    await prefs.remove(_key);
  }
}
