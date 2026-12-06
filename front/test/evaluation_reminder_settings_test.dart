// 5_4_4: interruptor de recordatorios de evaluaciones por correo.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/evaluation_reminder_settings.dart';

/// Backend simulado de /notification-settings/me con estado persistente.
class _FakeBackend {
  _FakeBackend({this.stored = true});

  bool stored;
  bool failGet = false;
  bool failPatch = false;
  final List<bool> patches = [];

  AcademicApi api() => AcademicApi(
    client: MockClient((request) async {
      expect(request.url.path, '/notification-settings/me');
      if (request.method == 'GET') {
        if (failGet) throw http.ClientException('sin red');
        return _json({'evaluation_email_reminders': stored});
      }
      expect(request.method, 'PATCH');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final value = body['evaluation_email_reminders'] as bool;
      patches.add(value);
      if (failPatch) throw http.ClientException('sin red');
      stored = value;
      return _json({'evaluation_email_reminders': stored});
    }),
    baseUrl: 'http://academic',
  );

  static http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  Future<void> pump(WidgetTester tester, AcademicApi api) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: EvaluationReminderSettings(api: api)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Switch switchOf(WidgetTester tester) => tester.widget<Switch>(
    find.byKey(const ValueKey('evaluation-reminders-switch')),
  );

  testWidgets('muestra el estado guardado en el backend (activado)', (
    tester,
  ) async {
    final backend = _FakeBackend(stored: true);
    final api = backend.api();
    addTearDown(api.dispose);
    await pump(tester, api);

    expect(switchOf(tester).value, isTrue);
    expect(find.text('ACTIVADOS'), findsOneWidget);
    // La descripción refleja la ventana de tres días del worker.
    expect(find.textContaining('hoy, mañana y pasado mañana'), findsOneWidget);
  });

  testWidgets('muestra el estado guardado en el backend (desactivado)', (
    tester,
  ) async {
    final backend = _FakeBackend(stored: false);
    final api = backend.api();
    addTearDown(api.dispose);
    await pump(tester, api);

    expect(switchOf(tester).value, isFalse);
    expect(find.text('DESACTIVADOS'), findsOneWidget);
  });

  testWidgets(
    'desactivar persiste con PATCH y se mantiene al volver a entrar',
    (tester) async {
      final backend = _FakeBackend(stored: true);
      final api = backend.api();
      addTearDown(api.dispose);
      await pump(tester, api);

      await tester.tap(
        find.byKey(const ValueKey('evaluation-reminders-switch')),
      );
      await tester.pumpAndSettle();
      expect(backend.patches, [false]);
      expect(switchOf(tester).value, isFalse);
      expect(find.text('DESACTIVADOS'), findsOneWidget);

      // Volver a entrar: se desmonta y se vuelve a consultar el backend.
      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester, api);
      expect(switchOf(tester).value, isFalse);
    },
  );

  testWidgets('error al guardar revierte el interruptor y avisa', (
    tester,
  ) async {
    final backend = _FakeBackend(stored: true)..failPatch = true;
    final api = backend.api();
    addTearDown(api.dispose);
    await pump(tester, api);

    await tester.tap(find.byKey(const ValueKey('evaluation-reminders-switch')));
    await tester.pumpAndSettle();
    expect(backend.patches, [false]);
    expect(backend.stored, isTrue);
    expect(switchOf(tester).value, isTrue);
    expect(
      find.byKey(const ValueKey('evaluation-reminders-error')),
      findsOneWidget,
    );
  });

  testWidgets('error al cargar muestra aviso y permite reintentar', (
    tester,
  ) async {
    final backend = _FakeBackend(stored: false)..failGet = true;
    final api = backend.api();
    addTearDown(api.dispose);
    await pump(tester, api);

    expect(
      find.byKey(const ValueKey('evaluation-reminders-switch')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('evaluation-reminders-error')),
      findsOneWidget,
    );

    backend.failGet = false;
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pumpAndSettle();
    expect(switchOf(tester).value, isFalse);
    expect(
      find.byKey(const ValueKey('evaluation-reminders-error')),
      findsNothing,
    );
  });

  // Mi Perfil en 360 px deja ~280 px para la tarjeta; con texto al 200 %
  // ni el interruptor ni el aviso de error pueden desbordar.
  for (final scale in [1.0, 2.0]) {
    for (final failing in [false, true]) {
      testWidgets(
        'no desborda en 280 px (texto ${(scale * 100).toInt()}%, ${failing ? 'error' : 'cargado'})',
        (tester) async {
          final backend = _FakeBackend()..failGet = failing;
          final api = backend.api();
          addTearDown(api.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: Center(
                      child: SizedBox(
                        width: 280,
                        child: EvaluationReminderSettings(api: api),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
