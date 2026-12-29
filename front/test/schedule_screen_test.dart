import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/schedule_screen.dart';

void main() {
  Future<void> pumpSchedule(
    WidgetTester tester,
    Size size, {
    SocialService? socialService,
    AcademicApi? academicApi,
    DateTime Function()? clock,
    double left = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Padding(
          padding: EdgeInsets.only(left: left),
          child: ScheduleScreen(
            socialService: socialService,
            academicApi: academicApi,
            clock: clock,
          ),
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
    // El scroll llega al borde derecho de la ventana; el contenido se centra
    // dentro de su ancho máximo.
    final scroll = tester.getRect(find.byType(SingleChildScrollView).first);
    expect(scroll.left, 0);
    expect(scroll.right, 1440);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renderiza la vista diaria compacta y abre el detalle de clase', (
    tester,
  ) async {
    await pumpSchedule(tester, const Size(430, 900));

    final mondayChip = find.byKey(const ValueKey('schedule-day-1'));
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

      // Integración con 5_4_1: la subnota se muestra con su nota padre y la
      // tarjeta indica el ramo y el estado (textos validados en la vista
      // mensual); la franja conserva el color del ramo (PR #155).
      expect(find.text('Certamen 1'), findsOneWidget);
      expect(find.text('Certamen 1 › Parte A'), findsOneWidget);
      expect(find.text('EVALUACIÓN ACADÉMICA'), findsNWidgets(2));
      expect(find.text('Cálculo III · Pendiente'), findsNWidgets(2));
      for (final title in ['Certamen 1', 'Certamen 1 › Parte A']) {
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

    await tester.tap(find.byKey(const ValueKey('schedule-day-1')));
    await tester.pumpAndSettle();

    final block = find.text('CÁLCULO III');
    await tester.ensureVisible(block);
    await tester.pumpAndSettle();
    await tester.tap(block, warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 5_4_1: la vista mensual carga el mes mostrado con from/to, incluidas
  // las reuniones y fines de sprint ya pasados de ese mes (antes solo
  // mostraba desde hoy), y recarga al cambiar de mes.
  testWidgets(
    'vista mensual muestra reuniones y sprints del mes, incluidos los pasados, y recarga al cambiar de mes',
    (tester) async {
      final today = DateUtils.dateOnly(DateTime.now());
      final monthStart = DateTime(today.year, today.month);
      final nextMonth = DateTime(today.year, today.month + 1);
      final afterNext = DateTime(today.year, today.month + 2);
      final firstDay = DateTime(today.year, today.month, 1, 10);
      final socialService = _CalendarSocialService(
        groups: const [
          MyGroup(groupId: 'g1', name: 'Grupo Alfa', role: 'member'),
        ],
        meetings: {
          'g1': [
            MeetingItem(
              id: 'm-today',
              title: 'Reunión de hoy',
              scheduledAt: today.add(const Duration(hours: 12)),
            ),
            MeetingItem(
              id: 'm-first',
              title: 'Reunión del día 1',
              scheduledAt: firstDay,
            ),
            MeetingItem(
              id: 'm-next',
              title: 'Reunión del mes siguiente',
              scheduledAt: DateTime(nextMonth.year, nextMonth.month, 3, 15),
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
              id: 's-first',
              name: 'Sprint del día 1',
              periodEnd: _dateString(firstDay),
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
      expect(socialService.requestedFrom['g1'], monthStart);
      expect(socialService.requestedTo['g1'], nextMonth);

      // Día 1 del mes (pasado salvo que hoy sea 1): también se muestra.
      await tester.tap(find.text('1').first);
      await tester.pumpAndSettle();
      expect(find.text('Reunión del día 1'), findsOneWidget);
      expect(find.text('Fin de Sprint del día 1'), findsOneWidget);

      // Mes siguiente: nueva consulta y sus reuniones.
      await tester.tap(find.byTooltip('Mes siguiente'));
      await tester.pumpAndSettle();
      expect(socialService.requestedFrom['g1'], nextMonth);
      expect(socialService.requestedTo['g1'], afterNext);
      await tester.tap(find.text('3').first);
      await tester.pumpAndSettle();
      expect(find.text('Reunión del mes siguiente'), findsOneWidget);
      expect(find.text('Reunión de hoy'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  // 5_4_1: evaluaciones académicas reales (notas con fecha) en la vista
  // mensual, distinguidas de un evento personal de tipo "exam".
  testWidgets(
    'vista mensual muestra evaluaciones académicas reales distintas de los eventos personales',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final today = DateUtils.dateOnly(DateTime.now());
      final academicApi = _academicApiWith(
        grades: [
          _gradeNode(
            id: 'g1',
            name: 'Certamen 1',
            date: today,
            children: [
              {
                'id': 'g1a',
                'subject_id': 's1',
                'parent_grade_id': 'g1',
                'name': 'Parte A',
                'weight': 0.5,
                'scheduled_date': '${_dateString(today)}T00:00:00Z',
              },
            ],
          ),
          _gradeNode(
            id: 'g2',
            name: 'Control calificado',
            date: today,
            score: 55,
          ),
        ],
        personalEvents: [
          {
            'id': 'p1',
            'title': 'Repasar para el certamen',
            'type': 'exam',
            'event_date': _dateString(today),
          },
        ],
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
      await tester.tap(find.text('${today.day}').first);
      await tester.pumpAndSettle();

      expect(find.text('Certamen 1'), findsOneWidget);
      expect(find.text('Certamen 1 › Parte A'), findsOneWidget);
      expect(find.text('Control calificado'), findsOneWidget);
      expect(find.text('EVALUACIÓN ACADÉMICA'), findsNWidgets(3));
      expect(find.text('Cálculo II · Pendiente'), findsNWidgets(2));
      expect(find.text('Cálculo II · Nota 5.5'), findsOneWidget);
      // El evento personal "exam" no se presenta como evaluación académica.
      expect(find.text('Repasar para el certamen'), findsOneWidget);
      expect(find.text('PERSONAL · PRUEBA (PERSONAL)'), findsOneWidget);
      // Leyenda de colores.
      expect(find.text('Evaluación'), findsOneWidget);
      expect(find.text('Reunión'), findsOneWidget);
      expect(find.text('Fin de sprint'), findsOneWidget);
      expect(find.text('Personal'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  // 5_4_1: advertencia en la vista semanal con las evaluaciones pendientes
  // de la semana mostrada (una calificada no cuenta).
  testWidgets(
    'la vista semanal advierte las evaluaciones pendientes de la semana',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final today = DateUtils.dateOnly(DateTime.now());
      final academicApi = _academicApiWith(
        grades: [
          _gradeNode(id: 'g1', name: 'Certamen semanal', date: today),
          _gradeNode(id: 'g2', name: 'Ya calificada', date: today, score: 60),
          _gradeNode(
            id: 'g3',
            name: 'Muy lejana',
            date: today.add(const Duration(days: 30)),
          ),
        ],
      );
      addTearDown(academicApi.dispose);

      await pumpSchedule(
        tester,
        const Size(1440, 1000),
        academicApi: academicApi,
      );
      await tester.pumpAndSettle();

      final warning = find.byKey(const ValueKey('week-evaluation-warning'));
      expect(warning, findsOneWidget);
      expect(
        find.text('Tienes 1 evaluación pendiente esta semana.'),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: warning,
          matching: find.textContaining('Cálculo II: Certamen semanal'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Ya calificada'), findsNothing);
      expect(find.textContaining('Muy lejana'), findsNothing);
      // La matriz semanal sigue renderizando.
      expect(find.text('MATRIZ SEMANAL'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('sin evaluaciones en la semana no hay advertencia', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final academicApi = _academicApiWith(grades: const []);
    addTearDown(academicApi.dispose);

    await pumpSchedule(
      tester,
      const Size(1440, 1000),
      academicApi: academicApi,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('week-evaluation-warning')), findsNothing);
    expect(find.byKey(const ValueKey('day-evaluation-marker')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Indicadores de la vista mensual: uno por tipo presente, color saturado
  // con contorno y coherentes con la leyenda, en ambas paletas.
  for (final mode in AppColorMode.values) {
    testWidgets('indicadores del mes visibles y distinguibles (${mode.name})', (
      tester,
    ) async {
      AppThemeController.mode.value = mode;
      addTearDown(
        () => AppThemeController.mode.value = AppColorMode.neobrutalist,
      );
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final now = DateUtils.dateOnly(DateTime.now());
      final first = DateTime(now.year, now.month, 1); // los 4 tipos
      final second = DateTime(now.year, now.month, 2); // 3 evaluaciones
      final third = DateTime(now.year, now.month, 3); // reunión + personal
      final fourth = DateTime(now.year, now.month, 4); // solo fin de sprint
      final fifth = DateTime(now.year, now.month, 5); // sin eventos
      final academicApi = _academicApiWith(
        grades: [
          _gradeNode(id: 'e1', name: 'Control', date: first),
          _gradeNode(id: 'e2', name: 'Certamen A', date: second),
          _gradeNode(id: 'e3', name: 'Certamen B', date: second),
          _gradeNode(id: 'e4', name: 'Certamen C', date: second),
        ],
        personalEvents: [
          {
            'id': 'p1',
            'title': 'Estudiar',
            'type': 'other',
            'event_date': _dateString(first),
          },
          {
            'id': 'p2',
            'title': 'Repaso',
            'type': 'reminder',
            'event_date': _dateString(third),
          },
        ],
      );
      final socialService = _CalendarSocialService(
        groups: const [
          MyGroup(groupId: 'g1', name: 'Grupo Alfa', role: 'member'),
        ],
        meetings: {
          'g1': [
            MeetingItem(
              id: 'm1',
              title: 'Daily',
              scheduledAt: first.add(const Duration(hours: 10)),
            ),
            MeetingItem(
              id: 'm2',
              title: 'Planning',
              scheduledAt: third.add(const Duration(hours: 11)),
            ),
          ],
        },
        sprintSheets: {
          'g1': [
            SprintSheetInfo(
              id: 's1',
              name: 'Sprint 1',
              periodEnd: _dateString(first),
            ),
            SprintSheetInfo(
              id: 's2',
              name: 'Sprint 2',
              periodEnd: _dateString(fourth),
            ),
          ],
        },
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

      String iso(DateTime d) => d.toIso8601String().substring(0, 10);
      Finder marker(DateTime d, String type) =>
          find.byKey(ValueKey('calendar-day-marker-${iso(d)}-$type'));
      Finder markersOf(DateTime d) => find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(
              'calendar-day-marker-${iso(d)}-',
            ),
      );
      BoxDecoration deco(Finder f) =>
          tester
                  .widget<Container>(
                    find.descendant(of: f, matching: find.byType(Container)),
                  )
                  .decoration!
              as BoxDecoration;

      const types = ['evaluation', 'meeting', 'sprintEnd', 'personal'];
      expect(markersOf(first), findsNWidgets(4));
      final colors = <Color>{};
      for (final type in types) {
        expect(marker(first, type), findsOneWidget);
        final d = deco(marker(first, type));
        colors.add(d.color!);
        // Contorno oscuro: visible sobre blanco y sobre el amarillo.
        final border = d.border! as Border;
        expect(border.top.width, greaterThanOrEqualTo(1.5));
        expect(border.top.color, AppColors.text);
        // Mismo color que la leyenda.
        expect(
          deco(find.byKey(ValueKey('calendar-legend-marker-$type'))).color,
          d.color,
        );
        expect(tester.getSize(marker(first, type)).width, 10);
      }
      expect(colors, hasLength(4), reason: 'los 4 tipos con colores distintos');
      // Ningún indicador usa el blanco de la celda.
      expect(colors.contains(AppColors.surface), isFalse);

      // Varias evaluaciones: un solo indicador del tipo, cantidad accesible.
      expect(markersOf(second), findsOneWidget);
      expect(marker(second, 'evaluation'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('3 evaluaciones')), findsOneWidget);
      expect(markersOf(third), findsNWidgets(2));
      expect(marker(third, 'meeting'), findsOneWidget);
      expect(marker(third, 'personal'), findsOneWidget);
      expect(markersOf(fourth), findsOneWidget);
      expect(marker(fourth, 'sprintEnd'), findsOneWidget);
      expect(markersOf(fifth), findsNothing);

      // Seleccionar el día sigue funcionando y muestra sus eventos.
      await tester.tap(find.text('2').first);
      await tester.pumpAndSettle();
      expect(find.text('Certamen B'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cuatro indicadores no desbordan una celda en 320 px', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final now = DateUtils.dateOnly(DateTime.now());
    final day = DateTime(now.year, now.month, 1);
    final academicApi = _academicApiWith(
      grades: [_gradeNode(id: 'e1', name: 'Control', date: day)],
      personalEvents: [
        {
          'id': 'p1',
          'title': 'Estudiar',
          'type': 'other',
          'event_date': _dateString(day),
        },
      ],
    );
    final socialService = _CalendarSocialService(
      groups: const [MyGroup(groupId: 'g1', name: 'Grupo', role: 'member')],
      meetings: {
        'g1': [
          MeetingItem(
            id: 'm1',
            title: 'Daily',
            scheduledAt: day.add(const Duration(hours: 9)),
          ),
        ],
      },
      sprintSheets: {
        'g1': [
          SprintSheetInfo(
            id: 's1',
            name: 'Sprint 1',
            periodEnd: _dateString(day),
          ),
        ],
      },
    );
    addTearDown(academicApi.dispose);
    addTearDown(socialService.dispose);

    await pumpSchedule(
      tester,
      const Size(320, 800),
      socialService: socialService,
      academicApi: academicApi,
    );
    await tester.tap(find.text('MES'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // ---------------------------------------------------------------------
  // Fase 13: mes, semana y día con la misma fuente de eventos.
  // ---------------------------------------------------------------------
  group('vistas unificadas (5_4_1)', () {
    // Reloj fijo: domingo 6 de diciembre de 2026, 10:00. La semana visible va
    // del domingo 6 al sábado 12, así que el lunes 7 y el miércoles 9 siempre
    // quedan dentro de la misma semana y en el mismo mes: el resultado no
    // depende del día en que se ejecute CI (antes el lunes podía quedar en el
    // pasado y la evaluación pendiente pasaba a contarse como "atrasada").
    final clockNow = DateTime(2026, 12, 6, 10);
    final today = DateUtils.dateOnly(clockNow);
    // Semana visible: domingo a sábado que contiene hoy (como _dateForDay).
    final weekStart = today.subtract(Duration(days: today.weekday % 7));
    final monday = weekStart.add(const Duration(days: 1));
    final tuesday = weekStart.add(const Duration(days: 2));
    final wednesday = weekStart.add(const Duration(days: 3));
    String iso(DateTime d) => _dateString(d);
    Finder byKeyPrefix(String prefix) => find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith(prefix),
    );

    Future<_CountingSocialService> setup(
      WidgetTester tester, {
      List<Map<String, dynamic>>? personalEvents,
      _CountingSocialService? social,
      Size size = const Size(1440, 1000),
    }) async {
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final academicApi = _academicApiWith(
        grades: [
          _gradeNode(id: 'e1', name: 'Certamen lunes', date: monday),
          _gradeNode(
            id: 'e2',
            name: 'Control calificado',
            date: wednesday,
            score: 60,
          ),
        ],
        personalEvents:
            personalEvents ??
            [
              {
                'id': 'p1',
                'title': 'Estudiar en grupo',
                'type': 'other',
                'event_date': iso(monday),
              },
            ],
      );
      final socialService =
          social ??
          _CountingSocialService(
            groups: const [
              MyGroup(groupId: 'g1', name: 'Grupo Alfa', role: 'member'),
            ],
            meetings: {
              'g1': [
                MeetingItem(
                  id: 'm1',
                  title: 'Daily',
                  scheduledAt: monday.add(const Duration(hours: 10)),
                ),
              ],
            },
            sprintSheets: {
              'g1': [
                SprintSheetInfo(
                  id: 's1',
                  name: 'Sprint 3',
                  periodEnd: iso(wednesday),
                ),
              ],
            },
          );
      addTearDown(academicApi.dispose);
      addTearDown(socialService.dispose);
      await pumpSchedule(
        tester,
        size,
        socialService: socialService,
        academicApi: academicApi,
        clock: () => clockNow,
      );
      await tester.pumpAndSettle();
      return socialService;
    }

    testWidgets(
      'semana: marcadores por día con los colores del mes, reunión en su hora y advertencia intacta',
      (tester) async {
        await setup(tester);
        expect(find.text('MATRIZ SEMANAL'), findsOneWidget);
        // Lunes: evaluación, reunión y personal; miércoles: evaluación
        // (calificada) y fin de sprint; martes: nada.
        for (final type in ['evaluation', 'meeting', 'personal']) {
          expect(
            find.byKey(ValueKey('week-day-marker-${iso(monday)}-$type')),
            findsOneWidget,
            reason: 'lunes $type',
          );
        }
        expect(
          find.byKey(ValueKey('week-day-marker-${iso(monday)}-sprintEnd')),
          findsNothing,
        );
        for (final type in ['evaluation', 'sprintEnd']) {
          expect(
            find.byKey(ValueKey('week-day-marker-${iso(wednesday)}-$type')),
            findsOneWidget,
            reason: 'miércoles $type',
          );
        }
        expect(byKeyPrefix('week-day-marker-${iso(tuesday)}-'), findsNothing);
        // Mismo color que la leyenda/indicador del mes (por tipo).
        BoxDecoration deco(Finder f) =>
            tester
                    .widget<Container>(
                      find.descendant(of: f, matching: find.byType(Container)),
                    )
                    .decoration!
                as BoxDecoration;
        expect(
          deco(
            find.byKey(ValueKey('week-day-marker-${iso(monday)}-meeting')),
          ).color,
          AppColors.accentBlue,
        );
        expect(
          deco(
            find.byKey(ValueKey('week-day-marker-${iso(monday)}-evaluation')),
          ).color,
          AppColors.error,
        );
        // Solo la reunión tiene hora: una marca a las 10:00; las demás
        // (sin hora) no se ubican en la grilla.
        expect(byKeyPrefix('timed-event-'), findsOneWidget);
        expect(
          find.byKey(ValueKey('timed-event-${iso(monday)}-10:00-Daily')),
          findsOneWidget,
        );
        // La advertencia sigue contando solo pendientes (la calificada no).
        expect(
          find.text('Tienes 1 evaluación pendiente esta semana.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'día: con horario y sin horario, cambia de día sin arrastrar eventos y muestra la calificada',
      (tester) async {
        await setup(tester);
        await tester.tap(find.text('POR DÍA'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining(RegExp('^LUN ')).first);
        await tester.pumpAndSettle();
        final activities = find.byKey(const ValueKey('day-activities'));
        expect(activities, findsOneWidget);
        Finder inDay(String text) =>
            find.descendant(of: activities, matching: find.text(text));
        expect(inDay('CON HORARIO'), findsOneWidget);
        expect(inDay('ACTIVIDADES SIN HORARIO'), findsOneWidget);
        expect(inDay('Daily'), findsOneWidget);
        expect(inDay('Certamen lunes'), findsOneWidget);
        expect(inDay('Estudiar en grupo'), findsOneWidget);
        expect(
          find.byKey(ValueKey('timed-event-${iso(monday)}-10:00-Daily')),
          findsOneWidget,
        );

        await tester.tap(find.textContaining(RegExp('^MIÉ ')).first);
        await tester.pumpAndSettle();
        expect(inDay('Daily'), findsNothing);
        expect(inDay('Certamen lunes'), findsNothing);
        expect(inDay('CON HORARIO'), findsNothing);
        expect(inDay('Control calificado'), findsOneWidget);
        expect(inDay('Cálculo II · Nota 6.0'), findsOneWidget);
        expect(inDay('Fin de Sprint 3'), findsOneWidget);
        expect(byKeyPrefix('timed-event-'), findsNothing);

        await tester.tap(find.textContaining(RegExp('^MAR ')).first);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: activities,
            matching: find.textContaining('Sin evaluaciones, reuniones'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'mismo evento con la misma identidad en mes, semana y día, sin duplicados ni solicitudes extra',
      (tester) async {
        final social = await setup(tester);
        final weekMonths = {
          DateTime(weekStart.year, weekStart.month),
          DateTime(
            weekStart.add(const Duration(days: 6)).year,
            weekStart.add(const Duration(days: 6)).month,
          ),
        }.length;
        expect(social.meetingCalls, weekMonths);

        // Semana → día → semana: sin nuevas solicitudes.
        await tester.tap(find.text('POR DÍA'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('SEMANA'));
        await tester.pumpAndSettle();
        expect(social.meetingCalls, weekMonths);

        // Mes: mismo evento, mismo tipo; ningún duplicado.
        await tester.tap(find.text('MES'));
        await tester.pumpAndSettle();
        if (monday.month == today.month) {
          expect(
            find.byKey(ValueKey('calendar-day-marker-${iso(monday)}-meeting')),
            findsOneWidget,
          );
          expect(
            find.byKey(
              ValueKey('calendar-day-marker-${iso(monday)}-evaluation'),
            ),
            findsOneWidget,
          );
          await tester.tap(find.text('${monday.day}').first);
          await tester.pumpAndSettle();
          expect(find.text('Daily'), findsOneWidget);
          expect(find.text('Certamen lunes'), findsOneWidget);
          expect(find.text('EVALUACIÓN ACADÉMICA'), findsOneWidget);
          // Atajo al mismo día en la vista diaria.
          await tester.tap(find.byKey(const ValueKey('month-open-day-view')));
          await tester.pumpAndSettle();
          final activities = find.byKey(const ValueKey('day-activities'));
          expect(
            find.descendant(of: activities, matching: find.text('Daily')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: activities,
              matching: find.text('EVALUACIÓN ACADÉMICA'),
            ),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('cambiar la fecha de un evento lo mueve en mes y semana', (
      tester,
    ) async {
      final personal = [
        {
          'id': 'p1',
          'title': 'Estudiar en grupo',
          'type': 'other',
          'event_date': iso(monday),
        },
      ];
      await setup(tester, personalEvents: personal);
      expect(
        find.byKey(ValueKey('week-day-marker-${iso(monday)}-personal')),
        findsOneWidget,
      );
      // Se reprograma al martes y se recarga desde la vista mensual.
      personal.first['event_date'] = iso(tuesday);
      await tester.tap(find.text('MES'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Actualizar eventos'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SEMANA'));
      await tester.pumpAndSettle();
      if (monday.month == tuesday.month && tuesday.month == today.month) {
        expect(
          find.byKey(ValueKey('week-day-marker-${iso(monday)}-personal')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey('week-day-marker-${iso(tuesday)}-personal')),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('navegar rápido entre meses no muestra datos obsoletos', (
      tester,
    ) async {
      final thisMonth = DateTime(today.year, today.month);
      final nextMonth = DateTime(today.year, today.month + 1);
      final social = _CountingSocialService(
        groups: const [MyGroup(groupId: 'g1', name: 'Grupo', role: 'member')],
        meetings: {
          'g1': [
            MeetingItem(
              id: 'a',
              title: 'Reunión de este mes',
              scheduledAt: DateTime(thisMonth.year, thisMonth.month, 15, 10),
            ),
            MeetingItem(
              id: 'b',
              title: 'Reunión del mes siguiente',
              scheduledAt: DateTime(nextMonth.year, nextMonth.month, 15, 10),
            ),
          ],
        },
        sprintSheets: const {},
      );
      await setup(tester, social: social);
      // Las próximas consultas de este mes quedan retenidas.
      final gate = Completer<void>();
      social.gates[thisMonth] = gate;
      await tester.tap(find.text('MES'));
      await tester.pump(); // carga retenida de este mes
      await tester.tap(find.byTooltip('Mes siguiente'));
      await tester.pumpAndSettle(); // el mes siguiente responde primero
      gate.complete(); // la respuesta vieja llega al final
      await tester.pumpAndSettle();
      await tester.tap(find.text('15').first);
      await tester.pumpAndSettle();
      expect(find.text('Reunión del mes siguiente'), findsOneWidget);
      expect(find.text('Reunión de este mes'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('error al cargar reuniones se informa en la vista diaria', (
      tester,
    ) async {
      final social = _CountingSocialService(
        groups: const [],
        meetings: const {},
        sprintSheets: const {},
      )..groupsError = Exception('sin red');
      await setup(tester, social: social);
      await tester.tap(find.text('POR DÍA'));
      await tester.pumpAndSettle();
      final activities = find.byKey(const ValueKey('day-activities'));
      expect(
        find.descendant(
          of: activities,
          matching: find.textContaining('No se pudieron cargar las reuniones'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('semana y día no desbordan en pantalla angosta', (
      tester,
    ) async {
      await setup(tester, size: const Size(360, 800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  // ---------------------------------------------------------------------
  // Fase 14: advertencia semanal con pendientes próximas y atrasadas. Reloj
  // fijo: miércoles 9 de diciembre de 2026, 10:00 (semana dom 6 – sáb 12).
  // ---------------------------------------------------------------------
  group('advertencia de evaluaciones pendientes y atrasadas (5_4_1)', () {
    final wednesday = DateTime(2026, 12, 9, 10);
    final upcomingKey = find.byKey(const ValueKey('week-upcoming-title'));
    final overdueKey = find.byKey(const ValueKey('week-overdue-title'));

    Future<void> pumpWith(
      WidgetTester tester,
      List<Map<String, dynamic>> grades, {
      DateTime Function()? clock,
    }) async {
      SharedPreferences.setMockInitialValues({});
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final academicApi = _academicApiWith(grades: grades);
      final social = _CalendarSocialService(
        groups: const [],
        meetings: const {},
        sprintSheets: const {},
      );
      addTearDown(academicApi.dispose);
      addTearDown(social.dispose);
      await pumpSchedule(
        tester,
        const Size(1440, 1000),
        socialService: social,
        academicApi: academicApi,
        clock: clock ?? () => wednesday,
      );
      await tester.pumpAndSettle();
    }

    String textOf(WidgetTester tester, Finder f) =>
        tester.widget<Text>(f).data ?? '';

    testWidgets('1) pendiente futura dentro de la semana → pendiente', (
      tester,
    ) async {
      await pumpWith(tester, [
        _gradeNode(
          id: 'a',
          name: 'Certamen viernes',
          date: DateTime(2026, 12, 11),
        ),
      ]);
      expect(
        textOf(tester, upcomingKey),
        'Tienes 1 evaluación pendiente esta semana.',
      );
      expect(overdueKey, findsNothing);
      expect(find.textContaining('Certamen viernes'), findsOneWidget);
    });

    testWidgets(
      '2) pendiente con fecha pasada dentro de la semana → atrasada',
      (tester) async {
        await pumpWith(tester, [
          _gradeNode(id: 'a', name: 'Quiz lunes', date: DateTime(2026, 12, 7)),
        ]);
        expect(upcomingKey, findsNothing);
        expect(
          textOf(tester, overdueKey),
          'Tienes 1 evaluación atrasada sin calificar.',
        );
        expect(
          find.textContaining('Lunes 7 de diciembre · Cálculo II: Quiz lunes'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '3) pendiente de una semana anterior → atrasada (no desaparece)',
      (tester) async {
        await pumpWith(tester, [
          _gradeNode(
            id: 'a',
            name: 'Control viernes 4',
            date: DateTime(2026, 12, 4),
          ),
        ]);
        expect(upcomingKey, findsNothing);
        expect(
          textOf(tester, overdueKey),
          'Tienes 1 evaluación atrasada sin calificar.',
        );
        expect(
          find.textContaining(
            'Viernes 4 de diciembre · Cálculo II: Control viernes 4',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('4) calificada con fecha pasada → no cuenta', (tester) async {
      await pumpWith(tester, [
        _gradeNode(
          id: 'a',
          name: 'Ya calificada',
          date: DateTime(2026, 12, 4),
          score: 55,
        ),
        _gradeNode(
          id: 'b',
          name: 'Calificada esta semana',
          date: DateTime(2026, 12, 8),
          score: 60,
        ),
      ]);
      expect(
        find.byKey(const ValueKey('week-evaluation-warning')),
        findsNothing,
      );
    });

    testWidgets('5) semana sin evaluaciones → sin advertencia', (tester) async {
      await pumpWith(tester, const []);
      expect(
        find.byKey(const ValueKey('week-evaluation-warning')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('6) varias próximas y atrasadas a la vez, sin duplicar', (
      tester,
    ) async {
      await pumpWith(tester, [
        _gradeNode(id: 'a', name: 'Hoy mismo', date: DateTime(2026, 12, 9)),
        _gradeNode(id: 'b', name: 'Certamen B', date: DateTime(2026, 12, 10)),
        _gradeNode(id: 'c', name: 'Informe C', date: DateTime(2026, 12, 12)),
        _gradeNode(id: 'd', name: 'Martes pasado', date: DateTime(2026, 12, 8)),
        _gradeNode(
          id: 'e',
          name: 'Semana anterior',
          date: DateTime(2026, 12, 3),
        ),
        _gradeNode(
          id: 'f',
          name: 'Próxima semana',
          date: DateTime(2026, 12, 14),
        ),
        _gradeNode(
          id: 'g',
          name: 'Calificada',
          date: DateTime(2026, 12, 8),
          score: 50,
        ),
      ]);
      expect(
        textOf(tester, upcomingKey),
        'Tienes 3 evaluaciones pendientes esta semana.',
      );
      expect(
        textOf(tester, overdueKey),
        'Tienes 2 evaluaciones atrasadas sin calificar.',
      );
      final warning = find.byKey(const ValueKey('week-evaluation-warning'));
      for (final name in [
        'Hoy mismo',
        'Certamen B',
        'Informe C',
        'Martes pasado',
        'Semana anterior',
      ]) {
        expect(
          find.descendant(of: warning, matching: find.textContaining(name)),
          findsOneWidget,
          reason: '$name aparece una sola vez',
        );
      }
      expect(
        find.textContaining('Miércoles 9 (hoy) · Cálculo II: Hoy mismo'),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: warning,
          matching: find.textContaining('Próxima semana'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: warning,
          matching: find.textContaining('Calificada'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('7) al cambiar de semana los contadores se actualizan', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 12, 23, 59); // sábado, última hora
      await pumpWith(tester, [
        _gradeNode(id: 'a', name: 'Sábado 12', date: DateTime(2026, 12, 12)),
        _gradeNode(id: 'b', name: 'Lunes 14', date: DateTime(2026, 12, 14)),
      ], clock: () => now);
      expect(
        textOf(tester, upcomingKey),
        'Tienes 1 evaluación pendiente esta semana.',
      );
      expect(overdueKey, findsNothing);
      // Pasa a domingo 13 (semana nueva): el reloj de la pantalla se
      // actualiza cada minuto.
      now = DateTime(2026, 12, 13, 0, 1);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(
        textOf(tester, upcomingKey),
        'Tienes 1 evaluación pendiente esta semana.',
      );
      expect(
        find.textContaining('Lunes 14 · Cálculo II: Lunes 14'),
        findsOneWidget,
      );
      expect(
        textOf(tester, overdueKey),
        'Tienes 1 evaluación atrasada sin calificar.',
      );
      expect(
        find.textContaining('Sábado 12 de diciembre · Cálculo II: Sábado 12'),
        findsOneWidget,
      );
    });
  });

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

  testWidgets('celular acostado: los controles no desbordan en ninguna vista', (
    tester,
  ) async {
    // 640 px menos el menú lateral y la cámara.
    await pumpSchedule(tester, const Size(640, 360), left: 117);
    for (final view in ['SEMANA', 'POR DÍA', 'MES']) {
      await tester.ensureVisible(find.text(view));
      await tester.pumpAndSettle();
      await tester.tap(find.text(view));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: view);
    }
  });

  testWidgets('en el celular el mes muestra los siete días sin deslizar', (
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
      const Size(360, 640),
      socialService: socialService,
    );
    await tester.tap(find.text('MES'));
    await tester.pumpAndSettle();

    for (final day in ['LUN', 'MAR', 'MIÉ', 'JUE', 'VIE', 'SÁB', 'DOM']) {
      final rect = tester.getRect(find.text(day));
      expect(rect.left, greaterThanOrEqualTo(0), reason: day);
      expect(rect.right, lessThanOrEqualTo(360), reason: day);
    }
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
  final Map<String, DateTime?> requestedTo = {};

  @override
  Future<List<MyGroup>> listMyGroups() async => groups;

  // Igual que el backend: con from y to devuelve [from, to).
  @override
  Future<List<MeetingItem>> listMeetings(
    String groupId, {
    DateTime? from,
    DateTime? to,
  }) async {
    requestedFrom[groupId] = from;
    requestedTo[groupId] = to;
    return (meetings[groupId] ?? const [])
        .where(
          (m) =>
              (from == null || !m.scheduledAt.isBefore(from)) &&
              (to == null || m.scheduledAt.isBefore(to)),
        )
        .toList();
  }

  @override
  Future<List<SprintSheetInfo>> listSprintSheets(String groupId) async =>
      sprintSheets[groupId] ?? const [];
}

/// Nota (top) con fecha para el backend simulado de Academic.
Map<String, dynamic> _gradeNode({
  required String id,
  required String name,
  required DateTime date,
  int? score,
  List<Map<String, dynamic>> children = const [],
}) => {
  'grade': {
    'id': id,
    'subject_id': 's1',
    'name': name,
    'weight': 0.3,
    'status': score == null ? 'pending' : 'graded',
    'score': ?score,
    'scheduled_date': '${_dateString(date)}T00:00:00Z',
  },
  'children': children,
};

/// AcademicApi contra un backend simulado: una malla, la materia "Cálculo II"
/// con las notas dadas y los eventos personales dados.
AcademicApi _academicApiWith({
  required List<Map<String, dynamic>> grades,
  List<Map<String, dynamic>> personalEvents = const [],
}) {
  return AcademicApi(
    client: MockClient((request) async {
      final path = request.url.path;
      Map<String, dynamic>? body;
      if (path == '/curricula') {
        body = {
          'items': [
            {'id': 'm1', 'user_id': 'u', 'name': 'Malla 2026'},
          ],
        };
      } else if (path == '/curricula/m1/subjects') {
        body = {
          'items': [
            {'id': 's1', 'curriculum_id': 'm1', 'name': 'Cálculo II'},
          ],
        };
      } else if (path == '/subjects/s1/grades') {
        body = {'items': grades};
      } else if (path == '/calendar-events') {
        body = {'items': personalEvents};
      }
      return http.Response(
        jsonEncode(body ?? {'items': []}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
    baseUrl: 'http://academic',
  );
}

/// Doble de SocialService que cuenta las consultas de reuniones, puede
/// retener las de un mes (para simular respuestas tardías) o fallar al
/// listar grupos.
class _CountingSocialService extends _CalendarSocialService {
  _CountingSocialService({
    required super.groups,
    required super.meetings,
    required super.sprintSheets,
  });

  int meetingCalls = 0;
  Object? groupsError;
  final Map<DateTime, Completer<void>> gates = {};

  @override
  Future<List<MyGroup>> listMyGroups() async {
    if (groupsError != null) throw groupsError!;
    return super.listMyGroups();
  }

  @override
  Future<List<MeetingItem>> listMeetings(
    String groupId, {
    DateTime? from,
    DateTime? to,
  }) async {
    meetingCalls++;
    final gate = from == null ? null : gates[DateTime(from.year, from.month)];
    if (gate != null) await gate.future;
    return super.listMeetings(groupId, from: from, to: to);
  }
}
