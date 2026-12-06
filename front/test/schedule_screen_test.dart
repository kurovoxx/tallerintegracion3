import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/schedule_screen.dart';

void main() {
  Future<void> pumpSchedule(
    WidgetTester tester,
    Size size, {
    SocialService? socialService,
    AcademicApi? academicApi,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: ScheduleScreen(
          socialService: socialService,
          academicApi: academicApi,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('renderiza la matriz semanal expandida en desktop', (
    tester,
  ) async {
    await pumpSchedule(tester, const Size(1440, 1000));

    expect(find.text('HORARIO SEMESTRAL'), findsOneWidget);
    expect(find.text('SEMANA'), findsOneWidget);
    expect(find.text('POR DÍA'), findsOneWidget);
    expect(find.text('CÁLCULO III'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renderiza la vista diaria compacta y abre el detalle de clase', (
    tester,
  ) async {
    await pumpSchedule(tester, const Size(430, 900));

    final mondayChip = find.textContaining(RegExp(r'^LUN '));
    expect(mondayChip, findsOneWidget);
    await tester.tap(mondayChip);
    await tester.pumpAndSettle();

    final block = find.text('CÁLCULO III');
    expect(block, findsOneWidget);

    await tester.ensureVisible(block);
    await tester.pumpAndSettle();
    await tester.tap(block, warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('REGISTRO DE MATRIZ · SIGMA ACADEMY'), findsOneWidget);

    await tester.tap(find.text('CERRAR FICHA'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'matriz semanal compacta con scroll horizontal y cambio de vista',
    (tester) async {
      await pumpSchedule(tester, const Size(430, 900));

      await tester.tap(find.text('SEMANA'));
      await tester.pumpAndSettle();
      expect(find.text('MATRIZ SEMANAL'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('POR DÍA'));
      await tester.pumpAndSettle();
      expect(find.text('DÍA'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('matriz semanal en tablet usa columnas desplazables', (
    tester,
  ) async {
    await pumpSchedule(tester, const Size(800, 1000));

    expect(find.text('MATRIZ SEMANAL'), findsOneWidget);
    expect(find.text('CÁLCULO III'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'matriz expandida conserva el ancho mínimo de día con scroll lateral',
    (tester) async {
      await pumpSchedule(tester, const Size(1030, 1000));

      expect(find.text('MATRIZ SEMANAL'), findsOneWidget);
      final horizontalScrollable = find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.right,
      );
      expect(horizontalScrollable, findsWidgets);
      final position = tester
          .state<ScrollableState>(horizontalScrollable.first)
          .position;
      expect(position.maxScrollExtent, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('el calendario mensual muestra y abre eventos personales', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final now = DateTime.now();
    String pad(int value, int width) => value.toString().padLeft(width, '0');
    final eventDate =
        '${pad(now.year, 4)}-${pad(now.month, 2)}-${pad(now.day, 2)}';
    final academicApi = AcademicApi(
      client: MockClient((request) async {
        if (request.url.path == '/calendar-events') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'event-1',
                  'title': 'Entregar informe',
                  'type': 'delivery',
                  'event_date': eventDate,
                  'description': 'Subir el archivo final',
                },
              ],
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'items': []}), 200);
      }),
      baseUrl: 'http://academic',
    );
    final socialService = SocialService(
      client: MockClient((request) async {
        expect(request.url.path, '/groups/me');
        return http.Response('[]', 200);
      }),
    );
    addTearDown(academicApi.dispose);
    addTearDown(socialService.dispose);

    await pumpSchedule(
      tester,
      const Size(430, 900),
      socialService: socialService,
      academicApi: academicApi,
    );
    await tester.tap(find.text('MES'));
    await tester.pumpAndSettle();

    expect(find.text('Entregar informe'), findsOneWidget);
    final addButton = find.text('AGREGAR EVENTO PERSONAL');
    expect(addButton, findsOneWidget);
    await tester.ensureVisible(addButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('AGREGAR EVENTO PERSONAL'));
    await tester.pumpAndSettle();

    expect(find.text('NUEVO EVENTO PERSONAL'), findsOneWidget);
    expect(find.text('Título'), findsOneWidget);
    expect(find.text('GUARDAR EVENTO'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'el calendario mensual muestra evaluaciones por curso con color',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final today = DateUtils.dateOnly(DateTime.now());
      final academicApi = AcademicApi(
        client: MockClient((request) async {
          Object body = {'items': []};
          if (request.url.path == '/curricula') {
            body = {
              'items': [
                {'id': 'curriculum-1', 'name': 'Malla'},
              ],
            };
          } else if (request.url.path == '/curricula/curriculum-1/subjects') {
            body = {
              'items': [
                {
                  'id': 'subject-1',
                  'curriculum_id': 'curriculum-1',
                  'name': 'Cálculo III',
                  'status': 'in_progress',
                },
              ],
            };
          } else if (request.url.path == '/subjects/subject-1/grades') {
            body = {
              'items': [
                {
                  'grade': {
                    'id': 'grade-1',
                    'subject_id': 'subject-1',
                    'name': 'Certamen 1',
                    'scheduled_date': _dateString(today),
                    'weight': 0.5,
                  },
                  'children': [
                    {
                      'id': 'grade-1-part-a',
                      'subject_id': 'subject-1',
                      'parent_grade_id': 'grade-1',
                      'name': 'Parte A',
                      'scheduled_date': _dateString(today),
                      'weight': 1,
                    },
                  ],
                },
              ],
            };
          }
          return http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
        baseUrl: 'http://academic',
      );
      final socialService = _CalendarSocialService(
        groups: const [],
        meetings: const {},
        sprintSheets: const {},
      );
      addTearDown(academicApi.dispose);
      addTearDown(socialService.dispose);

      await pumpSchedule(
        tester,
        const Size(1440, 1000),
        socialService: socialService,
        academicApi: academicApi,
      );
      await tester.tap(find.text('MES'));
      await tester.pumpAndSettle();

      expect(find.text('Certamen 1'), findsOneWidget);
      expect(find.text('Parte A'), findsOneWidget);
      expect(find.text('EVALUACIÓN'), findsNWidgets(2));
      expect(find.text('Cálculo III'), findsNWidgets(2));
      for (final title in ['Certamen 1', 'Parte A']) {
        final stripe = tester.widget<Container>(
          find.byKey(
            ValueKey('calendar-event-color-evaluation-Cálculo III-$title'),
          ),
        );
        expect(stripe.color, isNotNull);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('telefono angosto soporta la ficha de detalle sin desbordes', (
    tester,
  ) async {
    await pumpSchedule(tester, const Size(320, 800));

    await tester.tap(find.textContaining(RegExp(r'^LUN ')));
    await tester.pumpAndSettle();

    final block = find.text('CÁLCULO III');
    await tester.ensureVisible(block);
    await tester.pumpAndSettle();
    await tester.tap(block, warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'vista mensual selecciona fechas y muestra reuniones y fines de sprint vigentes',
    (tester) async {
      final today = DateUtils.dateOnly(DateTime.now());
      final yesterday = today.subtract(const Duration(days: 1));
      final tomorrow = today.add(const Duration(days: 1));
      final socialService = _CalendarSocialService(
        groups: const [
          MyGroup(groupId: 'g1', name: 'Grupo Alfa', role: 'member'),
        ],
        meetings: {
          'g1': [
            MeetingItem(
              id: 'm-today',
              title: 'Reunión de hoy',
              scheduledAt: today,
            ),
            MeetingItem(
              id: 'm-yesterday',
              title: 'Reunión pasada',
              scheduledAt: yesterday,
            ),
            MeetingItem(
              id: 'm-tomorrow',
              title: 'Reunión de mañana',
              scheduledAt: DateTime(
                tomorrow.year,
                tomorrow.month,
                tomorrow.day,
                12,
              ),
            ),
          ],
        },
        sprintSheets: {
          'g1': [
            SprintSheetInfo(
              id: 's-today',
              name: 'Sprint de hoy',
              periodEnd: _dateString(today),
            ),
            SprintSheetInfo(
              id: 's-yesterday',
              name: 'Sprint pasado',
              periodEnd: _dateString(yesterday),
            ),
            SprintSheetInfo(
              id: 's-tomorrow',
              name: 'Sprint de mañana',
              periodEnd: _dateString(tomorrow),
            ),
          ],
        },
      );
      addTearDown(socialService.dispose);

      await pumpSchedule(
        tester,
        const Size(1440, 1000),
        socialService: socialService,
      );

      await tester.tap(find.text('MES'));
      await tester.pumpAndSettle();

      expect(find.text('CALENDARIO MENSUAL'), findsOneWidget);
      expect(find.text('Reunión de hoy'), findsOneWidget);
      expect(find.text('Fin de Sprint de hoy'), findsOneWidget);
      expect(find.text('Reunión pasada'), findsNothing);
      expect(find.text('Fin de Sprint pasado'), findsNothing);
      expect(socialService.requestedFrom['g1'], today);

      await tester.tap(find.text('${tomorrow.day}').first);
      await tester.pumpAndSettle();
      expect(find.text('Reunión de mañana'), findsOneWidget);
      expect(find.text('Fin de Sprint de mañana'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('vista mensual compacta no desborda en pantalla angosta', (
    tester,
  ) async {
    final socialService = _CalendarSocialService(
      groups: const [],
      meetings: const {},
      sprintSheets: const {},
    );
    addTearDown(socialService.dispose);

    await pumpSchedule(
      tester,
      const Size(320, 800),
      socialService: socialService,
    );
    await tester.tap(find.text('MES'));
    await tester.pumpAndSettle();

    expect(find.text('CALENDARIO MENSUAL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

String _dateString(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

class _CalendarSocialService extends SocialService {
  _CalendarSocialService({
    required this.groups,
    required this.meetings,
    required this.sprintSheets,
  });

  final List<MyGroup> groups;
  final Map<String, List<MeetingItem>> meetings;
  final Map<String, List<SprintSheetInfo>> sprintSheets;
  final Map<String, DateTime?> requestedFrom = {};

  @override
  Future<List<MyGroup>> listMyGroups() async => groups;

  @override
  Future<List<MeetingItem>> listMeetings(
    String groupId, {
    DateTime? from,
  }) async {
    requestedFrom[groupId] = from;
    return meetings[groupId] ?? const [];
  }

  @override
  Future<List<SprintSheetInfo>> listSprintSheets(String groupId) async =>
      sprintSheets[groupId] ?? const [];
}
