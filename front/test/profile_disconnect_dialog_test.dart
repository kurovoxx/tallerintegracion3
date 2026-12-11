import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/profile_screen.dart';

/// «Desconectar Google Drive» es un procedimiento que solo ofrece acciones
/// reales: se sale con la «x» de la esquina y las acciones quedan ordenadas
/// de la más segura a la irreversible.
void main() {
  testWidgets('desconectar Drive: x para salir y acciones reordenadas', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'profile_google_drive_connected': true,
    });
    await SessionManager.saveSession('A', {'id': 'A'});
    final service = ProfileService(
      client: MockClient((request) async {
        if (request.url.servicePath.endsWith('/status')) {
          return http.Response('{"connected":true}', 200);
        }
        return http.Response(
          jsonEncode({'display_name': 'A', 'visibility': 'public'}),
          200,
        );
      }),
    );
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ProfileScreen(service: service)));
    await tester.pumpAndSettle();

    await tester.tap(find.text('DESCONECTAR').first);
    await tester.pumpAndSettle();

    final dialog = find.byType(NeobrutalistDialog);
    Finder inDialog(String text) =>
        find.descendant(of: dialog, matching: find.text(text));

    // Sin CANCELAR: la salida es la «x» de la esquina.
    expect(find.text('CANCELAR'), findsNothing);
    expect(find.byKey(const Key('dialog-close')), findsOneWidget);

    // Orden: copia local (recomendada) → desconectar → borrar todo (peligro).
    final backupY = tester.getTopLeft(
      inDialog('GUARDAR COPIA LOCAL Y DESCONECTAR'),
    ).dy;
    final disconnectY = tester.getTopLeft(inDialog('DESCONECTAR')).dy;
    final deleteY = tester.getTopLeft(inDialog('BORRAR TODOS LOS APUNTES')).dy;
    expect(backupY, lessThan(disconnectY));
    expect(disconnectY, lessThan(deleteY));

    // La «x» sale del procedimiento sin elegir ninguna acción.
    await tester.tap(find.byKey(const Key('dialog-close')));
    await tester.pumpAndSettle();
    expect(find.byType(NeobrutalistDialog), findsNothing);
    expect(find.text('CONECTADO'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    service.dispose();
    await SessionManager.clear();
  });
}
