import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/ai_assistant/note_tutor_api.dart';
import 'package:taller_integracion_front/features/ai_assistant/note_tutor_screen.dart';

const _noteId = '11111111-1111-4111-8111-111111111111';

http.Response _json(Object body, int status, {Map<String, String>? headers}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8', ...?headers},
    );

Map<String, Object?> _reply(
  String answer, {
  bool truncated = false,
  String provider = 'gemini',
  int remaining = 19,
}) => {
  'note_id': _noteId,
  'answer': answer,
  'provider': provider,
  'context_truncated': truncated,
  'context_chars': truncated ? 40000 : 120,
  'context_total_chars': truncated ? 95000 : 120,
  'history_turns_used': 0,
  'answer_truncated': false,
  'remaining': remaining,
};

/// Peticiones capturadas por el cliente falso.
class _Calls {
  final bodies = <Map<String, dynamic>>[];
  final paths = <String>[];
  final auths = <String?>[];
}

MockClient _client(
  _Calls calls,
  FutureOr<http.Response> Function(int n, Map<String, dynamic> body) respond,
) {
  return MockClient((r) async {
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    calls.bodies.add(body);
    calls.paths.add('${r.method} ${r.url.path}');
    calls.auths.add(r.headers['Authorization']);
    return respond(calls.bodies.length, body);
  });
}

Future<void> _pumpScreen(WidgetTester tester, NoteTutorApi api) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: NoteTutorScreen(
        noteId: _noteId,
        noteTitle: 'Integrales definidas',
        api: api,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester, String question) async {
  await tester.enterText(find.byKey(const Key('note-tutor-input')), question);
  await tester.pump();
  await tester.tap(find.byKey(const Key('note-tutor-send')));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  group('NoteTutorApi', () {
    test('envía solo pregunta e historial a Notes, nunca el apunte', () async {
      final calls = _Calls();
      final api = NoteTutorApi(
        client: _client(calls, (_, _) => _json(_reply('Hola'), 200)),
        baseUrl: 'http://notes',
      );
      final reply = await api.ask(
        noteId: _noteId,
        question: '  ¿Qué es?  ',
        history: const [
          NoteTutorTurn(role: 'user', content: 'p1'),
          NoteTutorTurn(role: 'assistant', content: 'r1'),
        ],
      );
      expect(reply.answer, 'Hola');
      expect(reply.remaining, 19);
      expect(calls.paths.single, 'POST /notes/$_noteId/ai/ask');
      expect(calls.auths.single, 'Bearer jwt-test');
      expect(calls.bodies.single.keys.toSet(), {'question', 'history'});
      expect(calls.bodies.single['question'], '¿Qué es?');
      expect(calls.bodies.single['history'], hasLength(2));
    });

    test('historial acotado a los últimos 10 intercambios', () {
      final long = <NoteTutorTurn>[
        for (var i = 0; i < 15; i++) ...[
          NoteTutorTurn(role: 'user', content: 'p$i'),
          NoteTutorTurn(role: 'assistant', content: 'r$i' * 5000),
        ],
      ];
      final trimmed = trimNoteTutorHistory(long);
      expect(trimmed, hasLength(20));
      expect(trimmed.first.content, 'p5');
      expect(
        trimmed[1].content.length,
        lessThanOrEqualTo(kNoteTutorMaxAnswerCharsInHistory + 1),
      );
    });

    test('errores del backend se traducen a mensajes comprensibles', () async {
      final cases = <(http.Response, String, bool)>[
        (
          _json(
            {
              'error': {
                'code': 'rate_limited',
                'message': 'Alcanzaste el límite. Podrás volver a preguntar en 2 min',
                'retry_after_seconds': 120,
              },
            },
            429,
          ),
          'rate_limited',
          true,
        ),
        (
          _json({
            'error': {'code': 'not_found', 'message': 'Nota no encontrada'},
          }, 404),
          'not_found',
          false,
        ),
        (
          _json({
            'error': {'code': 'note_deleted'},
          }, 410),
          'note_deleted',
          false,
        ),
        (
          _json({
            'error': {'code': 'ai_unavailable', 'message': 'interno'},
          }, 503),
          'ai_unavailable',
          true,
        ),
        (
          _json({
            'error': {'code': 'ai_timeout'},
          }, 504),
          'ai_timeout',
          true,
        ),
        (
          _json({
            'error': {'code': 'note_empty'},
          }, 422),
          'note_empty',
          false,
        ),
      ];
      for (final (res, code, retryable) in cases) {
        final api = NoteTutorApi(
          client: MockClient((_) async => res),
          baseUrl: 'http://notes',
        );
        try {
          await api.ask(noteId: _noteId, question: 'q');
          fail('debía fallar con $code');
        } on NoteTutorException catch (e) {
          expect(e.code, code);
          expect(e.retryable, retryable, reason: code);
          expect(e.message, isNot(contains('interno')));
          if (code == 'rate_limited') expect(e.retryAfterSeconds, 120);
        }
      }
    });

    test('sin conexión y sin sesión', () async {
      final offline = NoteTutorApi(
        client: MockClient((_) async => throw http.ClientException('caído')),
        baseUrl: 'http://notes',
      );
      expect(
        () => offline.ask(noteId: _noteId, question: 'q'),
        throwsA(
          isA<NoteTutorException>().having(
            (e) => e.code,
            'code',
            'network_error',
          ),
        ),
      );
      await SessionManager.clear();
      final noSession = NoteTutorApi(
        client: MockClient((_) async => _json(_reply('x'), 200)),
        baseUrl: 'http://notes',
      );
      expect(
        () => noSession.ask(noteId: _noteId, question: 'q'),
        throwsA(
          isA<NoteTutorException>().having((e) => e.code, 'code', 'no_session'),
        ),
      );
    });
  });

  group('NoteTutorScreen', () {
    testWidgets('aviso de Gemini antes de la primera pregunta', (tester) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(calls, (_, _) => _json(_reply('ok'), 200)),
          baseUrl: 'http://notes',
        ),
      );
      expect(
        find.byKey(const Key('note-tutor-gemini-notice')),
        findsOneWidget,
      );
      expect(find.textContaining('procesado por Google Gemini'), findsOneWidget);
      expect(find.text('Integrales definidas'), findsOneWidget);
      // Sin texto no se puede enviar.
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await tester.pump();
      expect(calls.bodies, isEmpty);
      // Las sugerencias rellenan el campo.
      await tester.tap(find.text(kNoteTutorSuggestions.first));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-tutor-input')))
            .controller!
            .text,
        kNoteTutorSuggestions.first,
      );
    });

    testWidgets('conversación multi-turno conserva el contexto', (
      tester,
    ) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(
            calls,
            (n, _) => _json(
              _reply(
                n == 1
                    ? 'La **integral definida** calcula el área.'
                    : 'Ejemplo: $n',
              ),
              200,
            ),
          ),
          baseUrl: 'http://notes',
        ),
      );
      await _ask(tester, '¿Por qué se usa la integral definida?');
      expect(
        find.byKey(const Key('note-tutor-gemini-notice')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('note-tutor-gemini-reminder')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('note-tutor-user-message')), findsOneWidget);
      expect(
        find.byKey(const Key('note-tutor-assistant-message')),
        findsOneWidget,
      );
      expect(find.textContaining('calcula el área', findRichText: true), findsOneWidget);
      expect(find.text('Te quedan 19 preguntas al tutor en esta hora'), findsOneWidget);

      await _ask(tester, '¿Me das un ejemplo?');
      expect(calls.bodies, hasLength(2));
      expect(calls.bodies.first['history'], isEmpty);
      final history = calls.bodies[1]['history'] as List;
      expect(history, hasLength(2));
      expect(history[0], {
        'role': 'user',
        'content': '¿Por qué se usa la integral definida?',
      });
      expect(history[1]['role'], 'assistant');
      expect(find.byKey(const Key('note-tutor-assistant-message')), findsNWidgets(2));

      // Nueva conversación: se borra el historial.
      await tester.tap(find.byKey(const Key('note-tutor-reset')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
      expect(
        find.byKey(const Key('note-tutor-gemini-notice')),
        findsOneWidget,
      );
      await _ask(tester, 'otra');
      expect(calls.bodies.last['history'], isEmpty);
    });

    testWidgets('error recuperable conserva la pregunta y permite reintentar', (
      tester,
    ) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(calls, (n, _) {
            if (n == 2) {
              return _json({
                'error': {'code': 'ai_timeout', 'message': 'x'},
              }, 504);
            }
            return _json(_reply('respuesta $n'), 200);
          }),
          baseUrl: 'http://notes',
        ),
      );
      await _ask(tester, 'primera');
      await _ask(tester, 'segunda');
      expect(find.byKey(const Key('note-tutor-error')), findsOneWidget);
      expect(find.textContaining('tardó demasiado'), findsOneWidget);
      expect(find.text('NO ENVIADA'), findsOneWidget);
      expect(find.text('segunda'), findsOneWidget);

      await tester.tap(find.byKey(const Key('note-tutor-retry')));
      await tester.pumpAndSettle();
      expect(calls.bodies, hasLength(3));
      expect(calls.bodies[2]['question'], 'segunda');
      // El intento fallido no entra al historial; el intercambio previo sí.
      expect(calls.bodies[2]['history'], hasLength(2));
      expect(find.byKey(const Key('note-tutor-error')), findsNothing);
      expect(find.text('NO ENVIADA'), findsNothing);
      expect(find.byKey(const Key('note-tutor-assistant-message')), findsNWidgets(2));
    });

    testWidgets('editar la pregunta fallida la devuelve al campo', (
      tester,
    ) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: MockClient((_) async => throw http.ClientException('sin red')),
          baseUrl: 'http://notes',
        ),
      );
      calls.bodies.clear();
      await _ask(tester, 'mi pregunta');
      expect(find.textContaining('Sin conexión'), findsOneWidget);
      await tester.tap(find.byKey(const Key('note-tutor-edit-question')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-tutor-input')))
            .controller!
            .text,
        'mi pregunta',
      );
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
    });

    testWidgets('sin permiso: bloquea el campo y no ofrece reintento', (
      tester,
    ) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(
            calls,
            (_, _) => _json({
              'error': {'code': 'not_found', 'message': 'Nota no encontrada'},
            }, 404),
          ),
          baseUrl: 'http://notes',
        ),
      );
      await _ask(tester, '¿Qué dice?');
      expect(find.text('TUTOR NO DISPONIBLE'), findsOneWidget);
      expect(find.byKey(const Key('note-tutor-retry')), findsNothing);
      final field = tester.widget<TextField>(
        find.byKey(const Key('note-tutor-input')),
      );
      expect(field.enabled, isFalse);
    });

    testWidgets('contexto parcial y respuesta simulada se informan', (
      tester,
    ) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(
            calls,
            (_, _) => _json(
              _reply('resumen', truncated: true, provider: 'mock'),
              200,
            ),
          ),
          baseUrl: 'http://notes',
        ),
      );
      await _ask(tester, 'Resume');
      expect(
        find.byKey(const Key('note-tutor-partial-context')),
        findsOneWidget,
      );
      expect(find.textContaining('primeros 40000 de 95000'), findsOneWidget);
      expect(find.text('SIMULADO'), findsOneWidget);
    });

    testWidgets('cerrar sesión descarta la conversación', (tester) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(calls, (_, _) => _json(_reply('ok'), 200)),
          baseUrl: 'http://notes',
        ),
      );
      await _ask(tester, 'hola');
      expect(find.byKey(const Key('note-tutor-user-message')), findsOneWidget);
      await SessionManager.clear();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
    });

    testWidgets('límite de 2000 caracteres en la pregunta', (tester) async {
      final calls = _Calls();
      await _pumpScreen(
        tester,
        NoteTutorApi(
          client: _client(calls, (_, _) => _json(_reply('ok'), 200)),
          baseUrl: 'http://notes',
        ),
      );
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        'a' * 2500,
      );
      await tester.pump();
      final text = tester
          .widget<TextField>(find.byKey(const Key('note-tutor-input')))
          .controller!
          .text;
      expect(text.length, kNoteTutorMaxQuestionChars);
      expect(find.text('2000/2000'), findsOneWidget);
    });

    testWidgets('360 px sin desbordes', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = _Calls();
      await tester.pumpWidget(
        MaterialApp(
          home: NoteTutorScreen(
            noteId: _noteId,
            noteTitle: 'Un título de apunte bastante largo para pantallas angostas',
            api: NoteTutorApi(
              client: _client(calls, (_, _) => _json(_reply('**ok** ' * 40), 200)),
              baseUrl: 'http://notes',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _ask(tester, 'pregunta');
      expect(tester.takeException(), isNull);
    });
  });
}
