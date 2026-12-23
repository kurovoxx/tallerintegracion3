import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/core/widgets/user_avatar.dart';
import 'package:taller_integracion_front/features/workspace/kanban_screen.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _todoId = 'aaaaaaaa-0000-4000-8000-000000000011';
const _doingId = 'aaaaaaaa-0000-4000-8000-000000000012';
const _doneId = 'aaaaaaaa-0000-4000-8000-000000000013';
const _photo =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
    '+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const _longAssignee = 'María de los Ángeles Fernández-Villalobos';
final String _longTitle =
    ('Revisar apuntes de cálculo y documentar cada paso del ejercicio. ' * 6)
        .substring(0, 300);

class _DesignBoard {
  final List<Map<String, dynamic>> tasks = [
    {
      'id': _todoId,
      'group_id': _gid,
      'board_id': 'b1',
      'board_name': 'General',
      'title': _longTitle,
      'status': 'todo',
      'assigned_to': 'u1',
      'due_date': null,
      'description': null,
      'created_at': '2026-09-01T12:00:00Z',
      'updated_at': '2026-09-01T12:00:00Z',
    },
    {
      'id': _doingId,
      'group_id': _gid,
      'board_id': 'b1',
      'board_name': 'General',
      'title': 'Tarea en proceso',
      'status': 'in_progress',
      'assigned_to': 'u2',
      'due_date': null,
      'description': null,
      'created_at': '2026-09-01T12:00:00Z',
      'updated_at': '2026-09-01T12:00:00Z',
    },
    {
      'id': _doneId,
      'group_id': _gid,
      'board_id': 'b1',
      'board_name': 'General',
      'title': 'Tarea finalizada',
      'status': 'done',
      'assigned_to': null,
      'due_date': null,
      'description': null,
      'created_at': '2026-09-01T12:00:00Z',
      'updated_at': '2026-09-01T12:00:00Z',
    },
  ];

  final List<Map<String, dynamic>> members = [
    {
      'id': 'm1',
      'group_id': _gid,
      'user_id': 'u1',
      'role': 'admin',
      'display_name': 'Ana Soto',
      'photo_thumb_url': _photo,
    },
    {
      'id': 'm2',
      'group_id': _gid,
      'user_id': 'u2',
      'role': 'member',
      'display_name': _longAssignee,
    },
  ];

  final List<Map<String, dynamic>> patches = [];

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.servicePath;
    if (r.method == 'GET' && path.endsWith('/workspace')) {
      List<Map<String, dynamic>> byStatus(String status) => tasks
          .where((t) => t['status'] == status)
          .map((t) => Map<String, dynamic>.from(t))
          .toList();
      return _json({
        'group': {'id': _gid, 'name': 'Grupo', 'role': 'admin'},
        'kanban': {
          'todo': byStatus('todo'),
          'in_progress': byStatus('in_progress'),
          'done': byStatus('done'),
        },
        'sprint_sheet': {'sheets': [], 'tasks': []},
        'meetings': {'upcoming': []},
        'chat': {'provider': 'stream', 'token_endpoint': ''},
      });
    }
    if (r.method == 'GET' && path.endsWith('/members')) {
      return _json(members);
    }
    if (r.method == 'PATCH' && path.contains('/todo/')) {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      patches.add(body);
      final taskId = path.split('/').last;
      final task = tasks.firstWhere((t) => t['id'] == taskId);
      if (body.containsKey('title')) task['title'] = body['title'];
      if (body.containsKey('status')) task['status'] = body['status'];
      if (body.containsKey('description')) {
        final desc = (body['description'] as String?)?.trim() ?? '';
        task['description'] = desc.isEmpty ? null : desc;
      }
      return _json({'data': task});
    }
    return _json({}, 404);
  }

  http.Response _json(Object body, [int code = 200]) => http.Response(
    jsonEncode(body),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Future<_DesignBoard> _pumpBoard(
  WidgetTester tester, {
  Size size = const Size(1440, 900),
}) async {
  SessionManager.saveSession('jwt-test', {'id': 'u'});
  addTearDown(SessionManager.clear);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final board = _DesignBoard();
  final service = SocialService(client: MockClient(board.handle));
  addTearDown(service.dispose);
  await tester.pumpWidget(
    MaterialApp(home: KanbanScreen(groupId: _gid, service: service)),
  );
  await tester.pumpAndSettle();
  return board;
}

Finder _cardOf(Finder target) =>
    find.ancestor(of: target, matching: find.byType(AnimatedContainer)).first;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('tarjeta muestra responsable con foto, fallback y etiqueta', (
    tester,
  ) async {
    await _pumpBoard(tester);

    expect(find.text('RESPONSABLE'), findsNWidgets(3));

    // Tarea Por Hacer: foto real desde photo_thumb_url, sin deformar.
    final todoCard = _cardOf(find.text(_longTitle));
    final todoAvatar = tester.widget<UserAvatar>(
      find.descendant(of: todoCard, matching: find.byType(UserAvatar)),
    );
    expect(todoAvatar.name, 'Ana Soto');
    expect(todoAvatar.photoUrl, _photo);
    expect(todoAvatar.size, 24);
    final todoImage = tester.widget<Image>(
      find.descendant(of: todoCard, matching: find.byType(Image)),
    );
    expect(todoImage.image, isA<MemoryImage>());
    expect(todoImage.fit, BoxFit.cover);
    expect(
      find.descendant(of: todoCard, matching: find.text('Ana Soto')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: todoCard, matching: find.text('RESPONSABLE')),
      findsOneWidget,
    );

    // Tarea En Progreso: sin foto => iniciales, nombre largo con ellipsis.
    final doingCard = _cardOf(find.text('Tarea en proceso'));
    final doingAvatar = tester.widget<UserAvatar>(
      find.descendant(of: doingCard, matching: find.byType(UserAvatar)),
    );
    expect(doingAvatar.photoUrl, isNull);
    expect(
      find.descendant(of: doingCard, matching: find.byType(Image)),
      findsNothing,
    );
    expect(
      find.descendant(of: doingCard, matching: find.text('MD')),
      findsOneWidget,
    );
    final longNameText = tester.widget<Text>(
      find.descendant(of: doingCard, matching: find.text(_longAssignee)),
    );
    expect(longNameText.maxLines, 1);
    expect(longNameText.overflow, TextOverflow.ellipsis);

    // Tarea Finalizada: sin asignar usa fallback de iniciales.
    final doneCard = _cardOf(find.text('Tarea finalizada'));
    expect(
      find.descendant(of: doneCard, matching: find.text('Sin asignar')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: doneCard, matching: find.text('SA')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('título de 300 caracteres es multilínea y no desplaza acciones', (
    tester,
  ) async {
    await _pumpBoard(tester);

    final titleFinder = find.text(_longTitle);
    expect(titleFinder, findsOneWidget);
    final titleText = tester.widget<Text>(titleFinder);
    expect(titleText.maxLines, 2);
    expect(titleText.overflow, TextOverflow.ellipsis);

    final todoCard = _cardOf(titleFinder);
    final doingCard = _cardOf(find.text('Tarea en proceso'));
    final todoMenu = find.descendant(
      of: todoCard,
      matching: find.byIcon(Icons.more_vert_rounded),
    );
    final doingMenu = find.descendant(
      of: doingCard,
      matching: find.byIcon(Icons.more_vert_rounded),
    );
    expect(todoMenu, findsOneWidget);
    expect(doingMenu, findsOneWidget);

    final todoCardRect = tester.getRect(todoCard);
    final todoMenuRect = tester.getRect(todoMenu);
    final doingCardRect = tester.getRect(doingCard);
    final doingMenuRect = tester.getRect(doingMenu);
    // El menú queda dentro de la ficha, arriba a la derecha y en la misma
    // posición relativa aunque el título sea largo.
    expect(todoMenuRect.left, greaterThanOrEqualTo(todoCardRect.left));
    expect(todoMenuRect.right, lessThanOrEqualTo(todoCardRect.right));
    expect(todoMenuRect.bottom, lessThanOrEqualTo(tester.getRect(titleFinder).top));
    expect(
      (todoMenuRect.top - todoCardRect.top) -
          (doingMenuRect.top - doingCardRect.top),
      closeTo(0, 0.5),
    );
    expect(
      (todoCardRect.right - todoMenuRect.right) -
          (doingCardRect.right - doingMenuRect.right),
      closeTo(0, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'título largo se trunca a 2 líneas y muestra completo al pasar el mouse; corto no expande',
    (tester) async {
      await _pumpBoard(tester);

      final longFinder = find.text(_longTitle);
      expect(longFinder, findsOneWidget);
      final longTitle = tester.widget<Text>(longFinder);
      expect(longTitle.maxLines, 2);
      expect(longTitle.overflow, TextOverflow.ellipsis);
      expect(
        tester.renderObject<RenderParagraph>(longFinder).didExceedMaxLines,
        isTrue,
      );

      final todoCard = _cardOf(longFinder);
      final cardRect = tester.getRect(todoCard);
      final menuFinder = find.descendant(
        of: todoCard,
        matching: find.byIcon(Icons.more_vert_rounded),
      );
      final menuRect = tester.getRect(menuFinder);
      final controlsFinder = find.byKey(
        const ValueKey('kanban-move-$_todoId'),
      );
      final controlsRect = tester.getRect(controlsFinder);

      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);

      // Hover sobre el título truncado: overlay con el texto completo.
      await gesture.moveTo(tester.getCenter(longFinder));
      await tester.pumpAndSettle();
      final expandedTexts = tester
          .widgetList<Text>(find.text(_longTitle))
          .toList();
      expect(expandedTexts, hasLength(2));
      expect(
        expandedTexts.where(
          (text) =>
              text.maxLines == 2 && text.overflow == TextOverflow.ellipsis,
        ),
        hasLength(1),
      );
      expect(expandedTexts.where((text) => text.maxLines == null), hasLength(1));

      // El overlay no deforma la tarjeta ni desplaza menú, flechas o datos.
      expect(tester.getRect(todoCard), cardRect);
      expect(tester.getRect(menuFinder), menuRect);
      expect(tester.getRect(controlsFinder), controlsRect);

      // Salir oculta el overlay.
      await gesture.moveTo(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text(_longTitle), findsOneWidget);

      // Título corto: cabe en 2 líneas y el hover no abre overlay.
      final doingCard = _cardOf(find.text('Tarea en proceso'));
      final shortFinder = find.descendant(
        of: doingCard,
        matching: find.text('Tarea en proceso'),
      );
      expect(
        tester.renderObject<RenderParagraph>(shortFinder).didExceedMaxLines,
        isFalse,
      );
      await gesture.moveTo(tester.getCenter(shortFinder));
      await tester.pumpAndSettle();
      expect(find.text('Tarea en proceso'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('flechas agrupadas según columna, mismo tamaño y alineación', (
    tester,
  ) async {
    final board = await _pumpBoard(tester);

    final todoControls = find.byKey(const ValueKey('kanban-move-$_todoId'));
    final doingControls = find.byKey(const ValueKey('kanban-move-$_doingId'));
    final doneControls = find.byKey(const ValueKey('kanban-move-$_doneId'));
    expect(todoControls, findsOneWidget);
    expect(doingControls, findsOneWidget);
    expect(doneControls, findsOneWidget);

    // Por hacer: solo avanzar.
    expect(
      find.descendant(
        of: todoControls,
        matching: find.byIcon(Icons.arrow_forward_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: todoControls,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsNothing,
    );

    // En progreso: volver y avanzar agrupadas.
    final back = find.descendant(
      of: doingControls,
      matching: find.byIcon(Icons.arrow_back_rounded),
    );
    final forward = find.descendant(
      of: doingControls,
      matching: find.byIcon(Icons.arrow_forward_rounded),
    );
    expect(back, findsOneWidget);
    expect(forward, findsOneWidget);
    final backRect = tester.getRect(back);
    final forwardRect = tester.getRect(forward);
    expect(backRect.right, lessThan(forwardRect.left));
    expect(backRect.center.dy, closeTo(forwardRect.center.dy, 0.01));
    final buttons = find.descendant(
      of: doingControls,
      matching: find.byWidgetPredicate((w) => w is NeobrutalistIconButton),
    );
    expect(buttons, findsNWidgets(2));
    final sizeBack = tester.getSize(buttons.at(0));
    final sizeForward = tester.getSize(buttons.at(1));
    expect(sizeBack, const Size(26, 26));
    expect(sizeForward, const Size(26, 26));

    // Finalizado: solo volver.
    expect(
      find.descendant(
        of: doneControls,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: doneControls,
        matching: find.byIcon(Icons.arrow_forward_rounded),
      ),
      findsNothing,
    );

    // Posición estable: mismo margen derecho/inferior en todas las fichas.
    final todoCard = _cardOf(find.text(_longTitle));
    final doingCard = _cardOf(find.text('Tarea en proceso'));
    final doneCard = _cardOf(find.text('Tarea finalizada'));
    final offsets = <double>[
      tester.getRect(todoCard).right - tester.getRect(todoControls).right,
      tester.getRect(doingCard).right - tester.getRect(doingControls).right,
      tester.getRect(doneCard).right - tester.getRect(doneControls).right,
      tester.getRect(todoCard).bottom - tester.getRect(todoControls).bottom,
      tester.getRect(doingCard).bottom - tester.getRect(doingControls).bottom,
      tester.getRect(doneCard).bottom - tester.getRect(doneControls).bottom,
    ];
    for (final offset in offsets.skip(1)) {
      expect(offset, closeTo(offsets.first, 0.5));
    }

    // Avanzar desde Por hacer persiste el cambio por PATCH.
    await tester.tap(
      find.descendant(
        of: todoControls,
        matching: find.byTooltip('Mover a columna siguiente'),
      ),
    );
    await tester.pumpAndSettle();
    expect(board.patches.last['status'], 'in_progress');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('column-En Progreso')),
        matching: find.text(_longTitle),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('en 320 y 360 px no hay desbordes con título ni nombre largos', (
    tester,
  ) async {
    await _pumpBoard(tester, size: const Size(320, 800));
    expect(find.text(_longTitle), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('EN PROGRESO (1)'));
    await tester.pumpAndSettle();
    expect(find.text(_longAssignee), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('FINALIZADO (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Tarea finalizada'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // También a 360 px (compacto).
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    await tester.tap(find.text('POR HACER (1)'));
    await tester.pumpAndSettle();
    expect(find.text(_longTitle), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
