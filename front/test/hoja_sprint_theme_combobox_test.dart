import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';

SocialService _mockService() {
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.servicePath;
      Object body = {};
      if (path.endsWith('/workspace')) {
        body = {
          'group': {'id': _gid, 'name': 'G', 'role': 'admin'},
          'sprint_sheet': {
            'sheets': [
              {
                'id': 's1',
                'name': 'Sprint 1',
                'period_start': '2026-11-06',
                'period_end': '2026-11-09',
              },
              {
                'id': 's2',
                'name': 'Sprint 2',
                'period_start': '2026-11-10',
                'period_end': '2026-11-15',
              },
            ],
            'tasks': [
              {
                'id': 't1',
                'sheet_id': 's1',
                'title':
                    'Diseñar vista completa con un título bastante largo para probar hover',
                'assigned_to': 'u1',
                'priority': 'alta',
                'status': 'listo',
                'estimated_hours': 4,
              },
              {
                'id': 't2',
                'sheet_id': 's1',
                'title': 'Probar temas',
                'assigned_to': 'u1',
                'priority': 'media',
                'status': 'en_proceso',
                'estimated_hours': 2,
              },
            ],
          },
        };
      } else if (path.endsWith('/members')) {
        body = [
          {
            'id': 'm1',
            'user_id': 'u1',
            'display_name': 'Ana Soto',
            'role': 'admin',
          },
          {
            'id': 'm2',
            'user_id': 'u2',
            'display_name': 'Beto Rojas',
            'role': 'member',
          },
        ];
      } else if (path.endsWith('/hours')) {
        body = {
          'data': [
            {'task_id': 't1', 'log_date': '2026-11-06', 'hours': 2},
          ],
          'total_hours': 2,
        };
      }
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'sprint_task_desc:$_gid:t1': 'Descripción de prueba guardada.',
    });
    AppThemeController.mode.value = AppColorMode.neobrutalist;
  });

  tearDown(() {
    AppThemeController.mode.value = AppColorMode.neobrutalist;
  });

  test('AppTheme.light tematiza menús y colorScheme en ambos modos', () {
    final neoTheme = AppTheme.light;
    expect(neoTheme.colorScheme.primary, AppPalette.neobrutalist.primary);
    expect(neoTheme.popupMenuTheme.color, AppPalette.neobrutalist.surface);
    expect(neoTheme.popupMenuTheme.elevation, 0);
    expect(
      (neoTheme.popupMenuTheme.shape as RoundedRectangleBorder).side.color,
      AppPalette.neobrutalist.outline,
    );

    AppThemeController.mode.value = AppColorMode.uct;
    final uctTheme = AppTheme.light;
    expect(uctTheme.colorScheme.primary, AppPalette.uct.primary);
    expect(uctTheme.colorScheme.secondary, AppPalette.uct.accentYellow);
    expect(uctTheme.popupMenuTheme.color, AppPalette.uct.surface);
    expect(uctTheme.popupMenuTheme.elevation, 0);
    expect(
      (uctTheme.popupMenuTheme.shape as RoundedRectangleBorder).side.color,
      AppPalette.uct.outline,
    );
  });

  for (final mode in AppColorMode.values) {
    testWidgets(
      'Hoja de sprint, combobox, descripción, Excel e integrantes en modo ${mode.name}',
      (tester) async {
        AppThemeController.mode.value = mode;
        await SessionManager.saveSession('jwt', {'id': 'u1'});
        addTearDown(SessionManager.clear);
        final service = _mockService();
        addTearDown(service.dispose);

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ValueListenableBuilder<AppColorMode>(
            valueListenable: AppThemeController.mode,
            builder: (_, _, _) => MaterialApp(
              theme: AppTheme.light,
              home: SprintSheetScreen(groupId: _gid, service: service),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('HORAS ASIGNADAS'), findsOneWidget);
        expect(find.text('HORAS USADAS'), findsNWidgets(2));
        expect(find.text('HORAS RESTANTES'), findsNWidgets(2));
        expect(find.text('REGISTRO DE TAREAS'), findsOneWidget);
        // Sin botón suelto AGREGAR SPRINT ni botón de recargar.
        expect(find.text('AGREGAR SPRINT'), findsNothing);
        expect(find.byIcon(Icons.refresh_rounded), findsNothing);

        // Contraste de tokens por modo activo.
        final usedLabel = tester.widget<Text>(find.text('HORAS USADAS').first);
        expect(usedLabel.style?.color, AppColors.infoInk);
        final headerUsed = tester.widget<Text>(find.text('HORAS USADAS').last);
        expect(headerUsed.style?.color, AppColors.onAccent);

        // Hover sobre título largo expande el texto en un overlay sin excepciones.
        final longTitle = find.textContaining('Diseñar vista completa');
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(longTitle.first));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('bastante largo para probar hover'),
          findsAtLeastNWidgets(2),
        );
        await gesture.moveTo(const Offset(5, 5));
        await tester.pumpAndSettle();

        // Flecha limpia expande y colapsa la descripción inline bajo la fila.
        expect(find.text('Descripción de prueba guardada.'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('task-desc-t1')));
        await tester.pumpAndSettle();
        expect(find.text('Descripción de prueba guardada.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('task-desc-t1')));
        await tester.pumpAndSettle();
        expect(find.text('Descripción de prueba guardada.'), findsNothing);

        // Tarea sin descripción muestra texto en cursiva "Sin descripción".
        await tester.tap(find.byKey(const ValueKey('task-desc-t2')));
        await tester.pumpAndSettle();
        expect(find.text('Sin descripción'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('task-desc-t2')));
        await tester.pumpAndSettle();

        // Botón Excel renderiza ícono vectorial propio y abre pop-up.
        final excelButton = find.byKey(const ValueKey('sprint-excel-button'));
        expect(
          find.descendant(
            of: excelButton,
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
        );
        await tester.tap(excelButton);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('import-sprint-tasks')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('download-sprint-template')),
          findsOneWidget,
        );
        await tester.tap(find.text('CERRAR'));
        await tester.pumpAndSettle();

        // Agregar tarea por integrante preselecciona a ese integrante.
        await tester.tap(find.byKey(const ValueKey('add-task-member-u2')));
        await tester.pumpAndSettle();
        expect(find.text('NUEVA TAREA'), findsOneWidget);
        expect(find.text('Beto Rojas'), findsWidgets);
        await tester.tap(find.text('CANCELAR'));
        await tester.pumpAndSettle();

        // El selector despliega fechas, check y CREAR SPRINT con selector de integrantes.
        await tester.tap(find.byKey(const ValueKey('real-sprint-selector')));
        await tester.pumpAndSettle();
        expect(find.text('CREAR SPRINT'), findsOneWidget);
        expect(find.textContaining('06/11/26 → 09/11/26'), findsOneWidget);
        expect(find.textContaining('10/11/26 → 15/11/26'), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('create-sprint-option')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('sprint-member-picker')), findsOneWidget);
        expect(find.text('2 de 2 integrantes en este sprint'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('sprint-member-search')),
          'beto',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('sprint-member-option-u2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('sprint-member-option-u1')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('sprint-members-none')));
        await tester.pumpAndSettle();
        expect(find.text('1 de 2 integrantes en este sprint'), findsOneWidget);
        await tester.tap(find.text('CANCELAR'));
        await tester.pumpAndSettle();

        // Selector de prioridad tematizado.
        await tester.tap(find.text('ALTA').first);
        await tester.pumpAndSettle();
        expect(find.text('MEDIA'), findsWidgets);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('NeobrutalistSelectField admite expand false y subtitle', (
    tester,
  ) async {
    String selected = 'a';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Row(
              children: [
                NeobrutalistSelectField<String>(
                  value: selected,
                  expand: false,
                  backgroundColor: AppColors.surface,
                  dialogTitle: 'Elegir',
                  options: const [
                    NeobrutalistSelectOption<String>(
                      value: 'a',
                      label: 'Opción A',
                      subtitle: 'Detalle A',
                    ),
                    NeobrutalistSelectOption<String>(
                      value: 'b',
                      label: 'Opción B',
                      subtitle: 'Detalle B',
                    ),
                  ],
                  onChanged: (v) => setState(() => selected = v),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Opción A'));
    await tester.pumpAndSettle();
    expect(find.text('Detalle B'), findsOneWidget);
    await tester.tap(find.text('Opción B'));
    await tester.pumpAndSettle();
    expect(selected, 'b');
    expect(tester.takeException(), isNull);
  });
}
