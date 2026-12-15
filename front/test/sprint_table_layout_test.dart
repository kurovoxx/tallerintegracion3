import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

const _gid = '11111111-1111-1111-1111-111111111111';

SocialService _service() {
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.servicePath;
      Object body = {};
      if (path.endsWith('/workspace')) {
        body = {
          'group': {'id': _gid},
          'sprint_sheet': {
            'sheets': [
              {
                'id': 'sheet-1',
                'name': 'Sprint Corto',
                'period_start': '2026-12-14',
                'period_end': '2026-12-18',
              },
            ],
            'tasks': [
              {
                'id': 'task-1',
                'sheet_id': 'sheet-1',
                'title': 'Tarea Ancha',
                'assigned_to': 'u',
                'estimated_hours': 5,
              },
            ],
          },
        };
      }
      if (path.endsWith('/members')) {
        body = [
          {
            'id': 'm',
            'user_id': 'u',
            'display_name': 'Persona',
            'role': 'member',
          },
        ];
      }
      if (path.endsWith('/hours')) {
        body = {'data': [], 'total_hours': 0};
      }
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
}

ScrollableState _tableScrollable(WidgetTester tester) {
  return tester.state<ScrollableState>(
    find.descendant(
      of: find.byKey(const ValueKey('sprint-date-scrollbar')),
      matching: find.byType(Scrollable),
    ),
  );
}

Future<void> _pumpSheet(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final service = _service();
  addTearDown(service.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: SprintSheetScreen(groupId: _gid, service: service),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('con pocos días la hoja llena el ancho de la tarjeta', (
    tester,
  ) async {
    await SessionManager.saveSession('jwt', {'id': 'u'});
    addTearDown(SessionManager.clear);

    await _pumpSheet(tester, const Size(1600, 1100));

    // Los cinco días se reparten el sobrante: no queda hueco a la derecha.
    expect(_tableScrollable(tester).position.maxScrollExtent, 0);
    expect(find.text('Tarea Ancha'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('con muchos días se arrastra en horizontal con el mouse', (
    tester,
  ) async {
    await SessionManager.saveSession('jwt', {'id': 'u'});
    addTearDown(SessionManager.clear);

    await _pumpSheet(tester, const Size(900, 900));
    final position = _tableScrollable(tester).position;
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.pixels, 0);

    // El arrastre funciona sobre la fila, no solo sobre la barra inferior.
    await tester.drag(
      find.text('Tarea Ancha'),
      const Offset(-180, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();

    expect(position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}
