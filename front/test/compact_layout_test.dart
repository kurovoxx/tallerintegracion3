import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/widgets/career_combobox.dart';
import 'package:taller_integracion_front/core/widgets/main_shell.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/core/widgets/section_header.dart';
import 'package:taller_integracion_front/core/widgets/university_combobox.dart';
import 'package:taller_integracion_front/features/chat/group_chat_screen.dart';
import 'package:taller_integracion_front/features/groups/group_detail_screen.dart';
import 'package:taller_integracion_front/features/groups/groups_screen.dart';
import 'package:taller_integracion_front/features/workspace/kanban_screen.dart';

import 'support/roboto.dart';
import 'support/service_uri.dart';

/// Vistas de celular: las pestañas se leen completas y nada queda tapado ni
/// fuera de la pantalla. 360×640 es el mínimo de la guía de UI.

const _gid = '11111111-1111-1111-1111-111111111111';
const _phone = Size(360, 640);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = _phone,
  double textScale = 1,
  double systemBar = 0,
  double cutout = 0,
}) async {
  final insets = FakeViewPadding(left: cutout, bottom: systemBar);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(MaterialApp(home: child));
  await tester.pumpAndSettle();
}

/// Baja arrastrando, como con el dedo, hasta que [finder] se pueda tocar.
Future<void> _dragTo(WidgetTester tester, Finder finder) async {
  final size = tester.view.physicalSize;
  for (var i = 0; i < 12 && finder.hitTestable().evaluate().isEmpty; i++) {
    await tester.dragFrom(
      Offset(size.width * .4, size.height * .85),
      Offset(0, -size.height * .3),
    );
    await tester.pumpAndSettle();
  }
  expect(finder.hitTestable(), findsOneWidget);
}

/// Ni cortado con «…» ni achicado para que quepa.
void _expectFullText(WidgetTester tester, String text) {
  final finder = find.text(text);
  expect(finder, findsOneWidget);
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText)),
  );
  expect(paragraph.didExceedMaxLines, isFalse, reason: '«$text» se corta');
  expect(
    tester.getRect(finder).width,
    moreOrLessEquals(paragraph.size.width, epsilon: 0.5),
    reason: '«$text» se achica',
  );
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

SocialService _service({int cards = 0}) {
  const group = {
    'id': _gid,
    'name': 'Taller de Integración III - Equipo 4',
    'role': 'admin',
    'member_count': 5,
  };
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.servicePath;
      if (path == '/groups/$_gid') return _json(group);
      if (path == '/me/overview') {
        return _json({
          'user_id': 'u',
          'sidebar': {'groups': <Object>[]},
          'groups': [
            {
              'group_id': _gid,
              'name': group['name'],
              'description': 'INF-360',
              'role': 'admin',
              'member_count': 5,
              'joined_at': '2026-08-11T12:00:00Z',
            },
          ],
          'stats': {'groups_count': 1, 'admin_groups_count': 1},
        });
      }
      if (path.endsWith('/members')) return _json(<Object>[]);
      if (path.endsWith('/workspace')) {
        return _json({
          'group': group,
          'kanban': {
            'todo': [
              for (var i = 1; i <= cards; i++)
                {
                  'id': 'aaaaaaaa-0000-4000-8000-00000000000$i',
                  'group_id': _gid,
                  'board_id': 'bbbbbbbb-0000-4000-8000-000000000001',
                  'board_name': 'General',
                  'title': 'Tarea $i',
                  'status': 'todo',
                  'created_at': '2026-09-01T12:00:00Z',
                  'updated_at': '2026-09-01T12:00:00Z',
                },
            ],
            'in_progress': <Object>[],
            'done': <Object>[],
          },
          'sprint_sheet': {'sheets': <Object>[], 'tasks': <Object>[]},
          'meetings': {'upcoming': <Object>[]},
          'chat': {'provider': 'stream', 'token_endpoint': ''},
        });
      }
      return _json(<String, Object>{}, 404);
    }),
  );
}

void main() {
  setUpAll(loadRoboto);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  group('NeobrutalistButtonGroup', () {
    const sets = <String, List<(String, IconData)>>{
      'estudio': [
        ('Temporizador', Icons.timer_rounded),
        ('Flashcards', Icons.style_rounded),
      ],
      'administración': [
        ('Resumen', Icons.insights_rounded),
        ('Usuarios', Icons.group_rounded),
        ('Recursos', Icons.folder_copy_rounded),
      ],
      'evaluaciones': [
        ('Evaluaciones', Icons.checklist_rounded),
        ('Promedio', Icons.timeline_rounded),
        ('Calculadora', Icons.calculate_rounded),
      ],
    };
    for (final MapEntry(key: name, value: tabs) in sets.entries) {
      for (final width in [320.0, 360.0, 411.0]) {
        for (final scale in [1.0, 2.0]) {
          testWidgets('$name a $width dp con texto x$scale', (tester) async {
            await _pump(
              tester,
              Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(16),
                  child: NeobrutalistButtonGroup.tabs(
                    children: [
                      for (final (label, icon) in tabs)
                        NeobrutalistButton(
                          label: label,
                          icon: icon,
                          selected: label == tabs.first.$1,
                          onPressed: () {},
                        ),
                    ],
                  ),
                ),
              ),
              size: Size(width, 640),
              textScale: scale,
            );
            final rows = <double, List<Rect>>{};
            for (final (label, _) in tabs) {
              _expectFullText(tester, label.toUpperCase());
              final button = tester.getRect(
                find.widgetWithText(NeobrutalistButton, label.toUpperCase()),
              );
              expect(button.height, greaterThanOrEqualTo(48));
              rows.putIfAbsent(button.top, () => []).add(button);
            }
            // Cada fila llega de margen a margen: sin huecos a la derecha.
            for (final row in rows.values) {
              expect(row.first.left, moreOrLessEquals(16, epsilon: 0.5));
              expect(row.last.right, moreOrLessEquals(width - 16, epsilon: 1));
            }
            expect(tester.takeException(), isNull);
          });
        }
      }
    }

    testWidgets('en pantalla ancha cada botón conserva su tamaño', (
      tester,
    ) async {
      await _pump(
        tester,
        Scaffold(
          body: NeobrutalistButtonGroup.tabs(
            children: [
              NeobrutalistButton(label: 'Resumen', onPressed: () {}),
              NeobrutalistButton(label: 'Usuarios', onPressed: () {}),
            ],
          ),
        ),
        size: const Size(1440, 900),
      );
      expect(
        tester.getSize(find.byType(NeobrutalistButton).first).width,
        lessThan(140),
      );
    });
  });

  testWidgets('un botón angosto achica su rótulo en vez de cortarlo', (
    tester,
  ) async {
    await _pump(
      tester,
      Scaffold(
        body: SizedBox(
          width: 150,
          child: NeobrutalistButton(
            label: 'Compartir un apunte',
            icon: Icons.share_rounded,
            expand: true,
            onPressed: () {},
          ),
        ),
      ),
    );
    final text = tester.getRect(find.text('COMPARTIR UN APUNTE'));
    expect(text.right, lessThanOrEqualTo(150));
    expect(
      tester
          .renderObject<RenderParagraph>(
            find.descendant(
              of: find.text('COMPARTIR UN APUNTE'),
              matching: find.byType(RichText),
            ),
          )
          .didExceedMaxLines,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('un nombre largo baja de línea en vez de achicarse', (
    tester,
  ) async {
    const name = 'Cálculo Diferencial e Integral para Ingeniería';
    await _pump(
      tester,
      Scaffold(
        body: Center(
          child: SizedBox(
            width: 260,
            child: NeobrutalistButton(
              label: name,
              labelLines: 3,
              expand: true,
              onPressed: () {},
            ),
          ),
        ),
      ),
    );
    _expectFullText(tester, name.toUpperCase());
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('botones de un AlertDialog en el celular, texto x$scale', (
      tester,
    ) async {
      await _pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Eliminar curso'),
                  content: const Text('No se puede deshacer.'),
                  actions: neobrutalistDialogActions(ctx, [
                    NeobrutalistButton(
                      label: 'Cancelar',
                      variant: NeobrutalistButtonVariant.secondary,
                      onPressed: () {},
                    ),
                    NeobrutalistButton(
                      label: 'Eliminar',
                      icon: Icons.delete_rounded,
                      onPressed: () {},
                    ),
                  ]),
                ),
              ),
              child: const Text('abrir'),
            ),
          ),
        ),
        textScale: scale,
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();

      final dialog = tester.getRect(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(Material),
            )
            .first,
      );
      final buttons = [
        for (final label in ['CANCELAR', 'ELIMINAR'])
          tester.getRect(find.widgetWithText(NeobrutalistButton, label)),
      ];
      for (final label in ['CANCELAR', 'ELIMINAR']) {
        _expectFullText(tester, label);
      }
      for (final rect in buttons) {
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(rect.left, greaterThan(dialog.left));
        expect(rect.right, lessThan(dialog.right));
      }
      if (scale == 1) {
        expect(buttons.first.top, buttons.last.top);
      } else {
        expect(buttons.last.top, greaterThan(buttons.first.bottom));
        expect(buttons.first.width, buttons.last.width);
      }
      expect(tester.takeException(), isNull);
    });
  }

  group('pestañas del grupo', () {
    Widget detail() => GroupDetailScreen(
      group: const {'id': _gid, 'name': 'Grupo', 'role': 'admin'},
      service: _service(),
    );

    testWidgets('la activa queda entera a la vista, con su ícono', (
      tester,
    ) async {
      await _pump(tester, detail());
      await tester.ensureVisible(find.text('MIEMBROS'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MIEMBROS'));
      await tester.pumpAndSettle();
      const previous = [
        ('GITHUB', Icons.hub_rounded),
        ('DISCORD', Icons.forum_rounded),
        ('APUNTES', Icons.description_rounded),
        ('AGENDAR', Icons.event_rounded),
      ];
      for (final (label, icon) in previous) {
        // Deslizando el contenido la barra también tiene que acompañar.
        await tester.fling(find.byType(TabBarView), const Offset(250, 0), 1200);
        await tester.pumpAndSettle();
        final tab = find
            .ancestor(
              of: find.text(label),
              matching: find.byType(GestureDetector),
            )
            .first;
        final rect = tester.getRect(tab);
        expect(rect.left, greaterThanOrEqualTo(0), reason: label);
        expect(rect.right, lessThanOrEqualTo(_phone.width), reason: label);
        expect(rect.height, greaterThanOrEqualTo(48), reason: label);
        expect(
          find.descendant(of: tab, matching: find.byIcon(icon)),
          findsOneWidget,
          reason: label,
        );
        expect(
          tester.getSemantics(find.text(label)),
          isSemantics(isSelected: true, isButton: true),
          reason: label,
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('el contenido termina sobre la barra del sistema', (
      tester,
    ) async {
      await _pump(tester, detail(), systemBar: 48);
      expect(
        tester.getRect(find.byType(TabBarView)).bottom,
        lessThanOrEqualTo(_phone.height - 48),
      );
    });
  });

  group('kanban', () {
    // Alto que le queda bajo la cabecera del grupo en un celular de 360×640.
    const area = Size(360, 400);

    for (final scale in [1.0, 2.0]) {
      testWidgets('deslizar las fichas llega a la última, texto x$scale', (
        tester,
      ) async {
        await _pump(
          tester,
          KanbanScreen(groupId: _gid, service: _service(cards: 6)),
          size: area,
          textScale: scale,
        );
        final title = find.text('TABLERO KANBAN').hitTestable();
        expect(title, findsOneWidget);
        // Con texto x2 la primera ficha parte bajo el borde de la pantalla.
        final start = scale == 1
            ? tester.getCenter(find.text('Tarea 1'))
            : const Offset(180, 380);
        for (var i = 0; i < 8; i++) {
          await tester.dragFrom(start, const Offset(0, -220));
          await tester.pumpAndSettle();
        }
        expect(title, findsNothing);
        expect(find.text('Tarea 6').hitTestable(), findsOneWidget);
        expect(
          tester.getRect(find.text('Tarea 6')).bottom,
          lessThan(area.height),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('sin el título caben dos fichas completas', (tester) async {
      await _pump(
        tester,
        KanbanScreen(groupId: _gid, service: _service(cards: 6)),
        size: area,
      );
      await tester.drag(find.text('Tarea 1'), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.text('POR HACER (6)').hitTestable(), findsOneWidget);
      expect(find.text('Tarea 1').hitTestable(), findsOneWidget);
      expect(find.text('Tarea 2').hitTestable(), findsOneWidget);
      final arrows = find.byTooltip('Mover a columna siguiente').hitTestable();
      expect(arrows, findsNWidgets(2));
    });

    testWidgets('los botones de la ficha se pueden tocar con el dedo', (
      tester,
    ) async {
      await _pump(
        tester,
        KanbanScreen(groupId: _gid, service: _service(cards: 1)),
        size: area,
      );
      for (final tooltip in ['Agregar ficha', 'Mover a columna siguiente']) {
        final size = tester.getSize(find.byTooltip(tooltip).first);
        expect(size.shortestSide, greaterThanOrEqualTo(40), reason: tooltip);
      }
      final description = find.byTooltip('Ver descripción');
      expect(tester.getSize(description).height, greaterThanOrEqualTo(40));
      await tester.tap(description);
      await tester.pumpAndSettle();
      expect(find.text('Sin descripción'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  for (final (name, size, scale, keyboard) in [
    ('acostado', const Size(800, 360), 1.0, 236.0),
    ('parado con texto x2', const Size(360, 640), 2.0, 280.0),
  ]) {
    testWidgets('formulario corto, celular $name: se ve el campo y se llega a '
        'los botones', (tester) async {
      await _pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => NeobrutalistFormDialog(
                title: const Text('RENOMBRAR NOTA'),
                content: const SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Nombre de la evaluación'),
                      TextField(),
                      SizedBox(height: 150),
                    ],
                  ),
                ),
                actions: [
                  NeobrutalistButton(label: 'Cancelar', onPressed: () {}),
                  NeobrutalistButton(label: 'Guardar', onPressed: () {}),
                ],
              ),
            ),
            child: const Text('abrir'),
          ),
        ),
        size: size,
        textScale: scale,
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.tap(field);
      for (final part in [.3, .7, 1.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard * part);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      final save = find.widgetWithText(NeobrutalistButton, 'GUARDAR');
      for (var i = 0; i < 20 && save.hitTestable().evaluate().isEmpty; i++) {
        await tester.dragFrom(
          Offset(size.width / 2, (size.height - keyboard) * .7),
          const Offset(0, -45),
        );
        await tester.pumpAndSettle();
      }
      expect(save.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('girar con un formulario corto abierto conserva lo escrito', (
    tester,
  ) async {
    const portrait = Size(412, 915);
    final name = TextEditingController();
    await _pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => NeobrutalistFormDialog(
              title: const Text('RENOMBRAR NOTA'),
              content: DialogControllers(
                controllers: [name],
                child: TextField(controller: name),
              ),
              actions: const [NeobrutalistButton(label: 'Guardar')],
            ),
          ),
          child: const Text('abrir'),
        ),
      ),
      size: portrait,
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Certamen');

    for (final size in [portrait.flipped, portrait]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Certamen'), findsOneWidget);
    }
  });

  for (final (size, keyboard) in [
    (_phone, 280.0),
    (const Size(412, 915), 335.0),
  ]) {
    testWidgets('campo pegado al teclado en ${size.width}×${size.height}: se '
        'ven el campo y sus sugerencias', (tester) async {
      final top = size.height - keyboard;
      await _pump(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                SizedBox(height: top),
                UniversityCombobox(controller: TextEditingController()),
                const SizedBox(height: AppDimens.spaceSm),
                CareerCombobox(controller: TextEditingController()),
                SizedBox(height: size.height),
              ],
            ),
          ),
        ),
        size: size,
      );

      Future<Rect> type(Finder field, String text) async {
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        await tester.tap(field);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        expect(tester.getRect(field).bottom, greaterThan(top - 60));
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
        return tester.getRect(field);
      }

      final university = await type(find.byType(TextFormField).first, 'univ');
      final list = tester.getRect(find.byType(ListView));
      expect(list.overlaps(university), isFalse);
      expect(list.bottom, lessThanOrEqualTo(top));
      expect(list.height, greaterThan(150));

      final career = await type(find.byType(TextFormField).last, 'inge');
      expect(career.top, greaterThanOrEqualTo(0));
      final options = find.descendant(
        of: find.byType(CareerCombobox),
        matching: find.byType(NeobrutalistButton),
      );
      expect(tester.getRect(options.at(1)).bottom, lessThanOrEqualTo(top));
    });
  }

  testWidgets('cerrar un formulario mientras se escribe no falla', (
    tester,
  ) async {
    // Los controles se liberaban al cerrar y la animación de salida los usaba.
    late final TextEditingController title;
    await _pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () {
            title = TextEditingController(text: 'Informe');
            showNeobrutalistDialog<void>(
              context: context,
              controllers: [title],
              dialog: NeobrutalistDialog(
                title: 'Editar',
                content: TextField(controller: title),
              ),
            );
          },
          child: const Text('abrir'),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
    // Y se liberan igual, ya sin diálogo.
    expect(() => title.addListener(() {}), throwsFlutterError);
  });

  testWidgets('kanban: cancelar una tarea nueva mientras se escribe', (
    tester,
  ) async {
    await _pump(tester, KanbanScreen(groupId: _gid, service: _service()));
    await tester.tap(find.byIcon(Icons.add_rounded).first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('kanban-create-title')),
      'Informe',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('NUEVA TAREA'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Ancho de tablet pero muy poco alto: con la cabecera fija no quedaba lugar
  // para el contenido.
  group('celular acostado', () {
    const landscape = Size(800, 360);

    testWidgets('se llega a los grupos bajando', (tester) async {
      await _pump(tester, GroupsScreen(service: _service()), size: landscape);
      final open = find.widgetWithText(NeobrutalistButton, 'ABRIR');
      await _dragTo(tester, open);
      expect(tester.takeException(), isNull);

      // Más angosto, las tarjetas pasan a una columna: con dos, los botones
      // quedaban ilegibles.
      await _pump(
        tester,
        Padding(
          padding: const EdgeInsets.only(left: 117),
          child: GroupsScreen(service: _service()),
        ),
        size: const Size(640, 360),
      );
      await _dragTo(tester, open);
      expect(tester.getSize(open).width, greaterThan(200));
      expect(tester.takeException(), isNull);
    });

    testWidgets('se llega a la última ficha del kanban', (tester) async {
      await _pump(
        tester,
        GroupDetailScreen(
          group: const {'id': _gid, 'name': 'Grupo', 'role': 'admin'},
          service: _service(cards: 6),
        ),
        size: landscape,
      );
      await tester.tap(find.text('KANBAN'));
      await tester.pumpAndSettle();
      await _dragTo(tester, find.text('Tarea 6'));
      expect(tester.takeException(), isNull);
    });

    for (final (size, keyboard) in [
      (landscape, 236.0),
      (const Size(360, 640), 280.0),
    ]) {
      testWidgets('grupo a ${size.width.round()}×${size.height.round()}: las '
          'pestañas ceden su lugar mientras se escribe', (tester) async {
        await _pump(
          tester,
          GroupDetailScreen(
            group: const {'id': _gid, 'name': 'Grupo', 'role': 'admin'},
            service: _service(),
          ),
          size: size,
        );
        final chat = find.byType(GroupChatScreen);
        final tab = find.text('HOJA SPRINT');
        final edit = find.byTooltip('Editar grupo');
        expect(tab, findsOneWidget);
        final state = tester.state(chat);

        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        expect(tab, findsNothing);
        // Acostado tampoco cabe la barra superior.
        expect(edit, size == landscape ? findsNothing : findsOneWidget);
        expect(tester.getSize(chat).height, greaterThan(90));
        expect(tester.takeException(), isNull);

        // Al cerrar el teclado vuelve todo, sin reiniciar la pestaña.
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(tab, findsOneWidget);
        expect(edit, findsOneWidget);
        expect(tester.state(chat), same(state));
      });
    }

    testWidgets('la pestaña activa sigue a la vista después de escribir y de '
        'girar', (tester) async {
      const portrait = Size(360, 640);
      await _pump(
        tester,
        GroupDetailScreen(
          group: const {'id': _gid, 'name': 'Grupo', 'role': 'admin'},
          service: _service(),
        ),
        size: portrait,
      );
      final active = find.text('MIEMBROS');
      await tester.ensureVisible(active);
      await tester.pumpAndSettle();
      await tester.tap(active);
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(active.hitTestable(), findsOneWidget);

      for (final size in [portrait.flipped, portrait]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(active.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('kanban: al girar y volver se muestra la columna elegida', (
      tester,
    ) async {
      await _pump(tester, const Scaffold(body: KanbanScreen()));
      PageController pages() =>
          tester.widget<PageView>(find.byType(PageView)).controller!;
      await tester.tap(find.textContaining('EN PROGRESO').first);
      await tester.pumpAndSettle();
      expect(pages().page, 1);

      tester.view.physicalSize = _phone.flipped;
      await tester.pumpAndSettle();
      expect(find.byType(PageView), findsNothing);
      tester.view.physicalSize = _phone;
      await tester.pumpAndSettle();
      expect(pages().page, 1);

      await tester.tap(find.textContaining('FINALIZADO').first);
      await tester.pumpAndSettle();
      expect(pages().page, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('en un diálogo, el campo queda a la vista al abrir el '
        'teclado', (tester) async {
      await _pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showNeobrutalistDialog<void>(
              context: context,
              dialog: NeobrutalistDialog(
                title: 'Nueva tarea',
                confirmLabel: 'Crear',
                cancelLabel: 'Cancelar',
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Text('Título (requerido)'),
                    TextField(),
                    SizedBox(height: 120),
                  ],
                ),
              ),
            ),
            child: const Text('abrir'),
          ),
        ),
        size: landscape,
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pump();
      // El teclado sube de a poco, como en Android.
      for (final height in [60.0, 140.0, 210.0, 236.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final (name, index) in [('cursos', 6), ('calculadora', 9)]) {
      testWidgets('girar el celular conserva lo escrito en $name', (
        tester,
      ) async {
        final service = _service();
        final profiles = ProfileService(
          client: MockClient((_) async => _json({'display_name': 'Ana'})),
        );
        addTearDown(service.dispose);
        addTearDown(profiles.dispose);
        addTearDown(() => ProfileService.current.value = null);
        await _pump(
          tester,
          MainShell(
            initialIndex: index,
            service: service,
            profileService: profiles,
          ),
          size: landscape.flipped,
        );
        final field = find.byType(TextField).first;
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, '4.5');

        for (final size in [landscape, landscape.flipped]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(find.text('4.5'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      });
    }

    testWidgets('la cámara se descuenta una sola vez y el teclado no desborda '
        'el menú', (tester) async {
      const cutout = 45.0;
      final service = _service();
      final profiles = ProfileService(
        client: MockClient((_) async => _json({'display_name': 'Ana'})),
      );
      addTearDown(service.dispose);
      addTearDown(profiles.dispose);
      addTearDown(() => ProfileService.current.value = null);
      await _pump(
        tester,
        MainShell(initialIndex: 7, service: service, profileService: profiles),
        size: landscape,
        cutout: cutout,
      );

      final item = tester.getRect(find.byTooltip('Grupos de trabajo'));
      expect(item.left, greaterThanOrEqualTo(cutout));
      expect(
        tester.getRect(find.byType(SectionHeroHeader)).left,
        cutout + AppDimens.sidebarCollapsed + AppDimens.spaceLg,
      );

      tester.view.viewInsets = const FakeViewPadding(bottom: 236);
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  for (final width in [320.0, 360.0]) {
    testWidgets('tarjeta de grupo a $width dp: la información no tapa el '
        'nombre', (tester) async {
      await _pump(
        tester,
        GroupsScreen(service: _service()),
        size: Size(width, 640),
      );
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -260));
      await tester.pumpAndSettle();
      final name = tester.getRect(
        find.text('Taller de Integración III - Equipo 4'),
      );
      final info = tester.getRect(
        find.byTooltip('Información del grupo').first,
      );
      expect(name.overlaps(info), isFalse);
      expect(info.right, lessThanOrEqualTo(width));
      _expectFullText(tester, 'ABRIR');
      _expectFullText(tester, 'INVITAR');
      expect(tester.takeException(), isNull);
    });
  }
}
