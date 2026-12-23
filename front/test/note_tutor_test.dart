import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/ai_assistant/note_tutor_api.dart';
import 'package:taller_integracion_front/features/ai_assistant/note_tutor_screen.dart';

const _noteA = '11111111-1111-4111-8111-111111111111';
const _noteB = '22222222-2222-4222-8222-222222222222';

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _err(String code, int status, [String message = 'x']) => _json({
  'error': {'code': code, 'message': message},
}, status);

/// Backend de Notes simulado con historial persistente (por apunte).
/// Ninguna prueba llama a Gemini ni a la red.
class FakeTutorBackend {
  final Map<String, Map<String, dynamic>> convs = {};
  final Map<String, List<Map<String, dynamic>>> msgs = {};
  final List<Map<String, dynamic>> askBodies = [];
  final List<String?> askKeys = [];
  final List<String> requests = [];
  int _seq = 0;
  DateTime _clock = DateTime.utc(2026, 12, 1, 10);

  /// Respuestas forzadas para los próximos /ask.
  final List<http.Response Function()> askFailures = [];
  http.Response Function()? listFailure;
  http.Response Function()? getFailure;
  Completer<void>? askGate;
  bool truncated = false;
  String provider = 'gemini';

  /// Cuota simulada del usuario (por hora, no por conversación).
  int quotaLimit = 20;
  int quotaRemaining = 20;
  int quotaRetryAfter = 0;
  int quotaRequests = 0;
  http.Response Function()? quotaFailure;

  /// Tutor multimodal simulado: vista previa (la decide la prueba),
  /// consentimiento guardado «en el backend» y estados de los adjuntos.
  Map<String, dynamic>? nextPreview;
  final List<String> previewQuestions = [];
  final List<String?> previewConversations = [];
  bool consentGranted = false;
  final List<String> consentCalls = [];
  List<Map<String, dynamic>>? nextAttachmentStatuses;
  int attachmentsNotUsed = 0;

  /// Adjuntos del apunte que informa GET …/ai/attachments/status.
  int statusAvailable = 0;
  int statusCalls = 0;

  String _id() {
    _seq++;
    return '00000000-0000-4000-8000-${_seq.toString().padLeft(12, '0')}';
  }

  String _now() {
    _clock = _clock.add(const Duration(minutes: 1));
    return _clock.toIso8601String();
  }

  Map<String, dynamic> _convView(String id) => {
    ...convs[id]!,
    'message_count': msgs[id]!.length,
  };

  /// Siembra una conversación guardada.
  String seed(String noteId, String title, List<String> exchange) {
    final id = _id();
    convs[id] = {
      'id': id,
      'note_id': noteId,
      'title': title,
      'created_at': _now(),
      'updated_at': _now(),
    };
    msgs[id] = [
      for (var i = 0; i < exchange.length; i++)
        {
          'id': _id(),
          'conversation_id': id,
          'role': i.isEven ? 'user' : 'assistant',
          'content': exchange[i],
          'created_at': _now(),
        },
    ];
    return id;
  }

  MockClient client() => MockClient((r) async {
    requests.add('${r.method} ${r.url.path}');
    final seg = r.url.pathSegments; // notes/<id>/ai/...
    if (seg.length == 3 && seg[1] == 'ai' && seg[2] == 'attachment-consent') {
      consentCalls.add(r.method);
      if (r.method == 'PUT') {
        final v = (jsonDecode(r.body) as Map)['version'];
        if (v != _consentVersion) {
          return _err('consent_version_outdated', 409);
        }
        consentGranted = true;
      } else if (r.method == 'DELETE') {
        consentGranted = false;
      }
      return _json({
        'available': true,
        'granted': consentGranted,
        'version': _consentVersion,
      }, 200);
    }
    final noteId = seg[1];
    if (seg.length == 5 && seg[3] == 'attachments' && seg[4] == 'status') {
      statusCalls++;
      return _json({
        'available': statusAvailable,
        'feature_available': true,
        'consent_granted': consentGranted,
        'consent_version': _consentVersion,
      }, 200);
    }
    if (seg.length == 5 && seg[3] == 'attachments' && seg[4] == 'preview') {
      final pb = jsonDecode(r.body) as Map;
      previewQuestions.add(pb['question'] as String);
      previewConversations.add(pb['conversation_id'] as String?);
      final p = nextPreview;
      if (p == null) {
        return _json({
          'available': 0,
          'selected': <Object>[],
          'needs_clarification': false,
          'feature_available': true,
          'consent_granted': consentGranted,
          'consent_version': _consentVersion,
          'quota_cost': 1,
        }, 200);
      }
      return _json({
        ...p,
        'consent_granted': consentGranted,
        'consent_version': _consentVersion,
      }, 200);
    }
    if (seg.length == 4 && seg[3] == 'ask') return _ask(r, noteId);
    if (seg.length == 4 && seg[3] == 'quota') {
      quotaRequests++;
      if (quotaFailure != null) return quotaFailure!();
      return _json({
        'limit': quotaLimit,
        'remaining': quotaRemaining,
        'retry_after_seconds': quotaRetryAfter,
        'next_slot_seconds': 0,
        'window_seconds': 3600,
      }, 200);
    }
    if (seg.length == 4 && seg[3] == 'conversations') {
      if (listFailure != null) return listFailure!();
      final all =
          convs.values
              .where((c) => c['note_id'] == noteId)
              .map((c) => _convView(c['id'] as String))
              .toList()
            ..sort(
              (a, b) => (b['updated_at'] as String).compareTo(
                a['updated_at'] as String,
              ),
            );
      // Paginación como Notes: cursor opaco (aquí, desplazamiento).
      final offset = int.tryParse(r.url.queryParameters['cursor'] ?? '') ?? 0;
      final size = int.tryParse(r.url.queryParameters['limit'] ?? '') ?? 20;
      final list = all.skip(offset).take(size).toList();
      final more = offset + size < all.length;
      return _json({
        'conversations': list,
        if (more) 'next_cursor': '${offset + size}',
      }, 200);
    }
    if (seg.length == 5 && seg[3] == 'conversations') {
      final id = seg[4];
      final c = convs[id];
      if (c == null || c['note_id'] != noteId) {
        return _err('conversation_not_found', 404);
      }
      if (r.method == 'DELETE') {
        convs.remove(id);
        msgs.remove(id);
        return http.Response('', 204);
      }
      if (getFailure != null) return getFailure!();
      // Mensajes: los 100 más recientes antes de `before` (índice).
      final all = msgs[id]!;
      final end =
          int.tryParse(r.url.queryParameters['before'] ?? '') ?? all.length;
      final start = end - 100 < 0 ? 0 : end - 100;
      return _json({
        'conversation': _convView(id),
        'messages': all.sublist(start, end),
        'has_more_before': start > 0,
        if (start > 0) 'before_cursor': '$start',
      }, 200);
    }
    return _err('not_found', 404);
  });

  Future<http.Response> _ask(http.Request r, String noteId) async {
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    askBodies.add(body);
    askKeys.add(r.headers['X-Idempotency-Key']);
    if (askGate != null) await askGate!.future;
    if (askFailures.isNotEmpty) return askFailures.removeAt(0)();
    if (quotaRemaining <= 0) {
      return _json({
        'error': {
          'code': 'rate_limited',
          'message': 'Alcanzaste el límite',
          'retry_after_seconds': 1800,
        },
      }, 429);
    }
    final ids = (body['attachment_ids'] as List?)?.cast<String>() ?? const [];
    final textOnly = body['attachments_mode'] == 'text_only';
    // Regla del backend: sin consentimiento no se envían archivos.
    if (ids.isNotEmpty && !consentGranted) {
      return _json({
        'error': {
          'code': 'attachment_consent_required',
          'message': 'Autoriza el envío de archivos',
          'consent_version': _consentVersion,
          'attachments': [
            for (final i in ids)
              {
                'id': i,
                'label': 'Imagen 1',
                'name': 'circuito.png',
                'mime_type': 'image/png',
              },
          ],
        },
      }, 409);
    }
    final cost = ids.isNotEmpty ? 2 : 1;
    quotaRemaining -= cost;
    var id = body['conversation_id'] as String?;
    if (id == null) {
      id = _id();
      convs[id] = {
        'id': id,
        'note_id': noteId,
        'title': body['question'],
        'created_at': _now(),
        'updated_at': _now(),
      };
      msgs[id] = [];
    } else if (!convs.containsKey(id) || convs[id]!['note_id'] != noteId) {
      return _err('conversation_not_found', 404);
    }
    final answer = 'Respuesta ${askBodies.length}: **${body['question']}**';
    msgs[id]!
      ..add({
        'id': _id(),
        'conversation_id': id,
        'role': 'user',
        'content': body['question'],
        'created_at': _now(),
      })
      ..add({
        'id': _id(),
        'conversation_id': id,
        'role': 'assistant',
        'content': answer,
        'created_at': _now(),
      });
    convs[id]!['updated_at'] = _now();
    return _json({
      'note_id': noteId,
      'answer': answer,
      'provider': provider,
      'context_truncated': truncated,
      'context_chars': truncated ? 40000 : 120,
      'context_total_chars': truncated ? 95000 : 120,
      'history_turns_used': 0,
      'answer_truncated': false,
      'remaining': quotaRemaining,
      'limit': quotaLimit,
      'conversation': _convView(id),
      'replayed': false,
      'quota_cost': cost,
      'attachments_not_used': attachmentsNotUsed,
      'attachments':
          nextAttachmentStatuses ??
          [
            for (final i in ids)
              {
                'id': i,
                'label': 'Imagen 1',
                'name': 'circuito.png',
                'mime_type': 'image/png',
                'status': textOnly ? 'not_sent_declined' : 'read',
              },
          ],
    }, 200);
  }
}

Future<void> _pumpScreen(
  WidgetTester tester,
  FakeTutorBackend backend, {
  String noteId = _noteA,
  Size size = const Size(1200, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: NoteTutorScreen(
        noteId: noteId,
        noteTitle: 'Integrales definidas',
        api: NoteTutorApi(client: backend.client(), baseUrl: 'http://notes'),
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

const _consentVersion = '2026-12-08.2';

Map<String, dynamic> _opt(String id, String label, String name) => {
  'id': id,
  'label': label,
  'name': name,
  'mime_type': name.endsWith('.pdf') ? 'application/pdf' : 'image/png',
};

const _att1 = '11111111-1111-4111-8111-aaaaaaaaaaaa';
const _att2 = '22222222-2222-4222-8222-bbbbbbbbbbbb';

/// Con el diálogo de consentimiento abierto hay una animación de progreso
/// activa: se avanza el tiempo en vez de esperar a que todo se detenga.
Future<void> _pumpDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _item(String id) => find.byKey(Key('note-tutor-history-item-$id'));

/// Abre el historial si está oculto (lo está por defecto).
Future<void> _openHistory(WidgetTester tester) async {
  if (find.byKey(const Key('note-tutor-history')).evaluate().isNotEmpty) {
    return;
  }
  await tester.tap(find.byKey(const Key('note-tutor-history-button')));
  await tester.pumpAndSettle();
}

/// Selecciona una conversación desde el historial (lo abre si hace falta).
Future<void> _tapItem(WidgetTester tester, String id) async {
  await _openHistory(tester);
  await tester.tap(_item(id));
}

String _quotaLabel(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('note-tutor-quota-label'))).data!;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  group('NoteTutorApi', () {
    test(
      'ask envía pregunta, conversación y clave; nunca apunte ni historial',
      () async {
        final b = FakeTutorBackend();
        final api = NoteTutorApi(client: b.client(), baseUrl: 'http://notes');
        final reply = await api.ask(
          noteId: _noteA,
          question: '  ¿Qué es?  ',
          requestId: 'clave-1',
        );
        expect(reply.conversation, isNotNull);
        expect(reply.remaining, 19);
        expect(b.askBodies.single.keys.toSet(), {'question'});
        expect(b.askBodies.single['question'], '¿Qué es?');
        expect(b.askKeys.single, 'clave-1');
        await api.ask(
          noteId: _noteA,
          question: 'seguimiento',
          conversationId: reply.conversation!.id,
          requestId: 'clave-2',
        );
        expect(b.askBodies[1].keys.toSet(), {'question', 'conversation_id'});
      },
    );

    test('historial: listar, recuperar y eliminar', () async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Tema guardado', ['p1', 'r1']);
      b.seed(_noteB, 'De otro apunte', ['x', 'y']);
      final api = NoteTutorApi(client: b.client(), baseUrl: 'http://notes');
      final list = (await api.listConversations(_noteA)).conversations;
      expect(list.map((c) => c.title), ['Tema guardado']);
      expect(list.single.messageCount, 2);
      expect(list.single.updatedAt, isNotNull);
      final detail = await api.getConversation(_noteA, id);
      expect(detail.messages.map((m) => m.role), ['user', 'assistant']);
      await api.deleteConversation(_noteA, id);
      expect((await api.listConversations(_noteA)).conversations, isEmpty);
      expect(
        () => api.getConversation(_noteA, id),
        throwsA(
          isA<NoteTutorException>().having(
            (e) => e.code,
            'code',
            'conversation_not_found',
          ),
        ),
      );
    });

    test('clave de idempotencia: UUID v4 distinto por pregunta', () {
      final a = newNoteTutorRequestId(Random(1));
      final b = newNoteTutorRequestId(Random(2));
      final re = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      expect(re.hasMatch(a), isTrue);
      expect(re.hasMatch(newNoteTutorRequestId()), isTrue);
      expect(a, isNot(b));
    });

    test('errores del backend se traducen a mensajes comprensibles', () async {
      final cases = <(http.Response, String, bool)>[
        (
          _err('rate_limited', 429, 'Alcanzaste el límite'),
          'rate_limited',
          true,
        ),
        (_err('not_found', 404), 'not_found', false),
        (_err('note_deleted', 410), 'note_deleted', false),
        (_err('ai_unavailable', 503, 'interno'), 'ai_unavailable', true),
        (_err('ai_timeout', 504), 'ai_timeout', true),
        (_err('ai_overloaded', 503, 'interno'), 'ai_overloaded', true),
        (_err('note_empty', 422), 'note_empty', false),
        (_err('conversation_not_found', 404), 'conversation_not_found', false),
        (_err('conversation_busy', 409), 'conversation_busy', true),
        (_err('ai_history_unavailable', 503), 'ai_history_unavailable', true),
        (_err('ai_history_save_failed', 500), 'ai_history_save_failed', true),
      ];
      for (final (res, code, retryable) in cases) {
        final api = NoteTutorApi(
          client: MockClient((_) async => res),
          baseUrl: 'http://notes',
        );
        try {
          await api.ask(noteId: _noteA, question: 'q');
          fail('debía fallar con $code');
        } on NoteTutorException catch (e) {
          expect(e.code, code);
          expect(e.retryable, retryable, reason: code);
          expect(e.message, isNot(contains('interno')));
        }
      }
    });

    test('sin conexión y sin sesión', () async {
      final offline = NoteTutorApi(
        client: MockClient((_) async => throw http.ClientException('caído')),
        baseUrl: 'http://notes',
      );
      expect(
        () => offline.listConversations(_noteA),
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
        client: FakeTutorBackend().client(),
        baseUrl: 'http://notes',
      );
      expect(
        () => noSession.ask(noteId: _noteA, question: 'q'),
        throwsA(
          isA<NoteTutorException>().having((e) => e.code, 'code', 'no_session'),
        ),
      );
    });
  });

  group('NoteTutorScreen: historial', () {
    testWidgets('historial vacío y aviso de Gemini', (tester) async {
      await _pumpScreen(tester, FakeTutorBackend());
      // Oculto por defecto: el chat es lo principal.
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);
      await _openHistory(tester);
      expect(find.byKey(const Key('note-tutor-history')), findsOneWidget);
      expect(find.byKey(const Key('note-tutor-history-empty')), findsOneWidget);
      expect(find.byKey(const Key('note-tutor-gemini-notice')), findsOneWidget);
      expect(
        find.textContaining('procesado por Google Gemini'),
        findsOneWidget,
      );
    });

    testWidgets('la primera pregunta crea la conversación y la marca actual', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, '¿Por qué se usa la integral definida?');
      final id = b.convs.keys.single;
      await _openHistory(tester);
      expect(_item(id), findsOneWidget);
      expect(find.textContaining('ACTUAL'), findsOneWidget);
      expect(b.askBodies.single.containsKey('conversation_id'), isFalse);
      // Seguimiento: misma conversación, sin historial del cliente.
      await _ask(tester, '¿Me das un ejemplo?');
      expect(b.askBodies[1]['conversation_id'], id);
      expect(b.askBodies[1].containsKey('history'), isFalse);
      expect(b.convs.length, 1);
      expect(
        find.byKey(const Key('note-tutor-assistant-message')),
        findsNWidgets(2),
      );
    });

    testWidgets(
      'seleccionar una conversación recupera sus mensajes y continúa',
      (tester) async {
        final b = FakeTutorBackend();
        final old = b.seed(_noteA, 'Tema antiguo', [
          'pregunta antigua',
          'respuesta antigua',
        ]);
        await _pumpScreen(tester, b);
        await _tapItem(tester, (old));
        await tester.pumpAndSettle();
        expect(find.text('pregunta antigua'), findsOneWidget);
        expect(
          find.textContaining('respuesta antigua', findRichText: true),
          findsOneWidget,
        );
        expect(find.byKey(const Key('note-tutor-gemini-notice')), findsNothing);
        await _ask(tester, 'continuación');
        expect(b.askBodies.single['conversation_id'], old);
        expect(b.msgs[old]!.length, 4);
      },
    );

    testWidgets('nueva conversación no borra la anterior ni crea vacías', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, 'tema A');
      final a = b.convs.keys.single;
      await tester.tap(find.byKey(const Key('note-tutor-reset')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
      expect(find.byKey(const Key('note-tutor-gemini-notice')), findsOneWidget);
      await _openHistory(tester);
      expect(_item(a), findsOneWidget);
      // Pulsaciones repetidas no crean conversaciones vacías («Nueva» sigue
      // disponible en el historial y lo cierra).
      await tester.tap(find.byKey(const Key('note-tutor-history-new')));
      await tester.pumpAndSettle();
      await _openHistory(tester);
      await tester.tap(find.byKey(const Key('note-tutor-history-new')));
      await tester.pumpAndSettle();
      expect(b.convs.length, 1);
      await _ask(tester, 'tema B');
      expect(b.askBodies.last.containsKey('conversation_id'), isFalse);
      expect(b.convs.length, 2);
      expect(b.msgs[a]!.length, 2, reason: 'A intacta');
    });

    testWidgets('cambiar entre conversaciones no mezcla mensajes', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final a = b.seed(_noteA, 'A', ['pregunta de A', 'respuesta de A']);
      final c = b.seed(_noteA, 'B', ['pregunta de B', 'respuesta de B']);
      await _pumpScreen(tester, b);
      await _tapItem(tester, (a));
      await tester.pumpAndSettle();
      expect(find.text('pregunta de A'), findsOneWidget);
      await _tapItem(tester, (c));
      await tester.pumpAndSettle();
      expect(find.text('pregunta de B'), findsOneWidget);
      expect(find.text('pregunta de A'), findsNothing);
    });

    testWidgets('eliminar con confirmación (cancelar y confirmar)', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final keep = b.seed(_noteA, 'Conservar', ['k', 'k']);
      final gone = b.seed(_noteA, 'Borrar', ['g', 'g']);
      await _pumpScreen(tester, b);
      await _tapItem(tester, (gone));
      await tester.pumpAndSettle();
      await _openHistory(tester);
      final delete = find.byKey(Key('note-tutor-history-delete-$gone'));

      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text('ELIMINAR CONVERSACIÓN'), findsOneWidget);
      await tester.tap(find.text('CANCELAR'));
      await tester.pumpAndSettle();
      expect(b.convs.containsKey(gone), isTrue);
      expect(_item(gone), findsOneWidget);

      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ELIMINAR'));
      await tester.pumpAndSettle();
      expect(b.convs.containsKey(gone), isFalse);
      expect(_item(gone), findsNothing);
      expect(_item(keep), findsOneWidget);
      // Era la actual: vuelve a una conversación nueva.
      expect(find.byKey(const Key('note-tutor-gemini-notice')), findsOneWidget);
      expect(find.text('Conversación eliminada.'), findsOneWidget);
    });

    testWidgets('error al cargar el historial y reintento', (tester) async {
      final b = FakeTutorBackend()
        ..listFailure = (() => _err('ai_history_unavailable', 503));
      b.seed(_noteA, 'Guardada', ['p', 'r']);
      await _pumpScreen(tester, b);
      await _openHistory(tester);
      expect(find.byKey(const Key('note-tutor-history-error')), findsOneWidget);
      b.listFailure = null;
      await tester.tap(find.byKey(const Key('note-tutor-history-retry')));
      await tester.pumpAndSettle();
      expect(find.text('Guardada'), findsOneWidget);
    });

    testWidgets('error al recuperar una conversación y reintento', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Guardada', ['pregunta guardada', 'r']);
      b.getFailure = () => _err('internal_error', 500);
      await _pumpScreen(tester, b);
      await _tapItem(tester, (id));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('note-tutor-conversation-error')),
        findsOneWidget,
      );
      // Mientras no se recupere, no se puede enviar a una conversación vacía.
      await tester.enterText(find.byKey(const Key('note-tutor-input')), 'x');
      await tester.pump();
      expect(
        tester
            .widget<NeobrutalistButton>(
              find.byKey(const Key('note-tutor-send')),
            )
            .onPressed,
        isNull,
      );
      b.getFailure = null;
      await tester.tap(find.byKey(const Key('note-tutor-conversation-retry')));
      await tester.pumpAndSettle();
      expect(find.text('pregunta guardada'), findsOneWidget);
    });

    testWidgets('persistencia al salir y volver a entrar', (tester) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, 'pregunta que debe quedar');
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();
      await _pumpScreen(tester, b);
      final id = b.convs.keys.single;
      await _openHistory(tester);
      expect(_item(id), findsOneWidget);
      await _tapItem(tester, (id));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsOneWidget);
      expect(
        find.byKey(const Key('note-tutor-assistant-message')),
        findsOneWidget,
      );
    });

    testWidgets('aislamiento entre apuntes', (tester) async {
      final b = FakeTutorBackend();
      b.seed(_noteA, 'Del apunte A', ['a', 'a']);
      await _pumpScreen(tester, b, noteId: _noteB);
      await _openHistory(tester);
      expect(find.text('Del apunte A'), findsNothing);
      expect(find.byKey(const Key('note-tutor-history-empty')), findsOneWidget);
    });

    testWidgets('paginación del historial: «Cargar más» sin perder antiguas', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final ids = [
        for (var i = 0; i < 25; i++) b.seed(_noteA, 'c$i', ['q', 'a']),
      ];
      await _pumpScreen(tester, b);
      await _openHistory(tester);
      expect(_item(ids.last), findsOneWidget); // la más reciente
      expect(_item(ids.first), findsNothing); // la más antigua, en la página 2
      final more = find.byKey(const Key('note-tutor-history-more'));
      await tester.scrollUntilVisible(
        more,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('note-tutor-history')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(more, findsNothing, reason: 'ya no quedan páginas');
      for (final id in ids) {
        expect(
          find.byKey(Key('note-tutor-history-item-$id'), skipOffstage: false),
          findsOneWidget,
        );
      }
    });

    testWidgets('mensajes antiguos: se cargan por páginas, ninguno se oculta', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Larga', [
        for (var i = 0; i < 120; i++) i.isEven ? 'q${i ~/ 2}' : 'a${i ~/ 2}',
      ]);
      await _pumpScreen(tester, b);
      await _tapItem(tester, (id));
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(
            of: find.byKey(const Key('note-tutor-conversation')),
            matching: find.byType(Scrollable),
          )
          .first;
      // Primera página: los 100 mensajes más recientes (q10…a59).
      expect(find.text('a59', findRichText: true), findsOneWidget);
      final older = find.byKey(const Key('note-tutor-load-older'));
      await tester.scrollUntilVisible(older, -400, scrollable: scrollable);
      expect(find.text('q10'), findsOneWidget);
      expect(find.text('q9'), findsNothing);
      await tester.tap(older);
      await tester.pumpAndSettle();
      expect(
        b.requests.where((r) => r.contains('/ai/conversations/$id')).length,
        2,
      );
      expect(older, findsNothing, reason: 'ya no quedan mensajes anteriores');
      await tester.scrollUntilVisible(
        find.text('q0'),
        -400,
        scrollable: scrollable,
      );
      expect(find.text('q0'), findsOneWidget);
    });

    testWidgets('pantalla angosta: historial en una hoja', (tester) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Guardada', ['pregunta guardada', 'r']);
      await _pumpScreen(tester, b, size: const Size(360, 740));
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);
      await tester.tap(find.byKey(const Key('note-tutor-history-button')));
      await tester.pumpAndSettle();
      await _tapItem(tester, (id));
      await tester.pumpAndSettle();
      expect(find.text('pregunta guardada'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('NoteTutorScreen: historial desplegable', () {
    testWidgets('escritorio: oculto, se abre, se cierra y el chat recupera el '
        'espacio', (tester) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Guardada', ['pregunta guardada', 'r']);
      await _pumpScreen(tester, b);
      final chatWidth = tester
          .getSize(find.byKey(const Key('note-tutor-conversation')))
          .width;
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);

      await tester.tap(find.byKey(const Key('note-tutor-history-button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('note-tutor-history-drawer')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('note-tutor-history-new')), findsOneWidget);

      await tester.tap(find.byKey(const Key('note-tutor-history-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('note-tutor-conversation'))).width,
        chatWidth,
      );

      // El botón alterna; al elegir una conversación se cierra solo.
      await tester.tap(find.byKey(const Key('note-tutor-history-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note-tutor-history-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);
      await _tapItem(tester, id);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-history')), findsNothing);
      expect(find.text('pregunta guardada'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('eliminar desde el panel lateral no lo cierra', (tester) async {
      final b = FakeTutorBackend();
      final gone = b.seed(_noteA, 'Borrar', ['g', 'g']);
      await _pumpScreen(tester, b);
      await _openHistory(tester);
      await tester.tap(find.byKey(Key('note-tutor-history-delete-$gone')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ELIMINAR'));
      await tester.pumpAndSettle();
      expect(b.convs, isEmpty);
      expect(find.byKey(const Key('note-tutor-history')), findsOneWidget);
    });

    testWidgets('móvil: hoja inferior; elegir conversación la cierra', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Guardada', ['pregunta guardada', 'r']);
      await _pumpScreen(tester, b, size: const Size(390, 844));
      await tester.tap(find.byKey(const Key('note-tutor-history-button')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byKey(const Key('note-tutor-history-drawer')), findsNothing);
      await tester.tap(_item(id));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('pregunta guardada'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('NoteTutorScreen: cuota', () {
    testWidgets('al entrar muestra la cuota real del backend', (tester) async {
      final b = FakeTutorBackend()..quotaRemaining = 19;
      await _pumpScreen(tester, b);
      expect(b.quotaRequests, 1);
      expect(_quotaLabel(tester), '19 / 20 preguntas disponibles');
      expect(find.byKey(const Key('note-tutor-quota-bar')), findsOneWidget);
      expect(b.askBodies, isEmpty, reason: 'consultar no pregunta a la IA');
    });

    testWidgets('al volver a entrar se recupera (no se pierde)', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, 'una');
      expect(_quotaLabel(tester), '19 / 20 preguntas disponibles');
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), '19 / 20 preguntas disponibles');
    });

    testWidgets('se actualiza tras cada pregunta (respuesta simulada)', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), '20 / 20 preguntas disponibles');
      await _ask(tester, 'primera');
      expect(_quotaLabel(tester), '19 / 20 preguntas disponibles');
      await _ask(tester, 'segunda');
      expect(_quotaLabel(tester), '18 / 20 preguntas disponibles');
    });

    testWidgets('cambiar de conversación no altera el contador', (
      tester,
    ) async {
      final b = FakeTutorBackend()..quotaRemaining = 15;
      final a = b.seed(_noteA, 'A', ['pa', 'ra', 'pa2', 'ra2', 'pa3', 'ra3']);
      final c = b.seed(_noteA, 'B', ['pb', 'rb']);
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), '15 / 20 preguntas disponibles');
      await _tapItem(tester, a);
      await tester.pumpAndSettle();
      expect(_quotaLabel(tester), '15 / 20 preguntas disponibles');
      await _tapItem(tester, c);
      await tester.pumpAndSettle();
      expect(_quotaLabel(tester), '15 / 20 preguntas disponibles');
      await tester.tap(find.byKey(const Key('note-tutor-reset')));
      await tester.pumpAndSettle();
      expect(_quotaLabel(tester), '15 / 20 preguntas disponibles');
    });

    testWidgets('agotada: se indica, explica cuándo y bloquea el envío', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..quotaRemaining = 0
        ..quotaRetryAfter = 1500;
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), '0 / 20 preguntas disponibles');
      expect(find.text('Podrás volver a preguntar en 25 min'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('note-tutor-input')), 'x');
      await tester.pump();
      expect(
        tester
            .widget<NeobrutalistButton>(
              find.byKey(const Key('note-tutor-send')),
            )
            .onPressed,
        isNull,
      );
      expect(b.askBodies, isEmpty);
    });

    testWidgets('la última pregunta deja 0 y bloquea el envío', (tester) async {
      final b = FakeTutorBackend()..quotaRemaining = 1;
      await _pumpScreen(tester, b);
      await _ask(tester, 'última');
      expect(_quotaLabel(tester), '0 / 20 preguntas disponibles');
      await tester.enterText(find.byKey(const Key('note-tutor-input')), 'otra');
      await tester.pump();
      expect(
        tester
            .widget<NeobrutalistButton>(
              find.byKey(const Key('note-tutor-send')),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('cuota gastada en otro dispositivo: el 429 refresca la real', (
      tester,
    ) async {
      final b = FakeTutorBackend()..quotaRemaining = 3;
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), '3 / 20 preguntas disponibles');
      b
        ..quotaRemaining = 0
        ..quotaRetryAfter = 600;
      await _ask(tester, 'pregunta');
      expect(_quotaLabel(tester), '0 / 20 preguntas disponibles');
      expect(find.text('Podrás volver a preguntar en 10 min'), findsOneWidget);
      expect(b.msgs.values.expand((m) => m), isEmpty, reason: 'nada guardado');
    });

    testWidgets('sin cuota disponible no inventa un número', (tester) async {
      final b = FakeTutorBackend()
        ..quotaFailure = (() => _err('ai_unavailable', 503));
      await _pumpScreen(tester, b);
      expect(_quotaLabel(tester), 'Cuota no disponible');
      expect(find.textContaining('/ 20'), findsNothing);
      b.quotaFailure = null;
      await tester.tap(find.byKey(const Key('note-tutor-quota-retry')));
      await tester.pumpAndSettle();
      expect(_quotaLabel(tester), '20 / 20 preguntas disponibles');
    });

    for (final (size, keyboard) in [
      (const Size(800, 360), 236.0),
      // Con la barra de estado y las sugerencias del teclado quedan 77 dp.
      (const Size(800, 360), 283.0),
      // Android avisa por un instante un teclado casi completo al girar.
      (const Size(412, 915), 793.0),
    ]) {
      final room = size.height - keyboard;
      testWidgets('con $room dp libres se ve la pregunta al escribirla', (
        tester,
      ) async {
        await _pumpScreen(tester, FakeTutorBackend(), size: size);
        addTearDown(tester.view.resetViewInsets);
        final input = find.byKey(const Key('note-tutor-input'));
        await tester.tap(input);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        await tester.enterText(input, 'uno\ndos\ntres\ncuatro\ncinco\nseis');
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final area = tester.getRect(input);
        expect(area.top, greaterThanOrEqualTo(0));
        expect(area.bottom, lessThanOrEqualTo(room));
        expect(
          find.byKey(const Key('note-tutor-send')).hitTestable(),
          findsOneWidget,
        );
      });
    }

    testWidgets('móvil: cuota compacta sin desbordes', (tester) async {
      final b = FakeTutorBackend()..quotaRemaining = 7;
      await _pumpScreen(tester, b, size: const Size(360, 740));
      expect(_quotaLabel(tester), '7/20 preguntas');
      expect(find.byKey(const Key('note-tutor-quota-bar')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('NoteTutorScreen: indicación de teclado', () {
    testWidgets('móvil (Android): no se muestra', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _pumpScreen(tester, FakeTutorBackend(), size: const Size(390, 844));
      expect(find.byKey(const Key('note-tutor-hint')), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
      'tablet iOS sin teclado: no se muestra; con teclado físico sí',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await _pumpScreen(
          tester,
          FakeTutorBackend(),
          size: const Size(1024, 1366),
        );
        expect(find.byKey(const Key('note-tutor-hint')), findsNothing);
        // Una pulsación física de una letra revela un teclado conectado.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(find.byKey(const Key('note-tutor-hint')), findsOneWidget);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('escritorio (Windows): se muestra y Enter envía', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      expect(
        find.text('Enter para enviar · Shift + Enter para nueva línea'),
        findsOneWidget,
      );
      await tester.enterText(find.byKey(const Key('note-tutor-input')), 'hola');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(b.askBodies.single['question'], 'hola');
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('NoteTutorScreen: PDF e imágenes del apunte', () {
    testWidgets('pregunta sin archivos: sin aviso ni archivos, 1 unidad', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, '¿Qué es una integral?');
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
      expect(b.askBodies.single.containsKey('attachment_ids'), isFalse);
      expect(b.quotaRemaining, 19);
      expect(
        find.byKey(const Key('note-tutor-attachment-statuses')),
        findsNothing,
      );
    });

    testWidgets(
      'consentimiento: aceptar envía los archivos y muestra el estado',
      (tester) async {
        final b = FakeTutorBackend()
          ..nextPreview = {
            'available': 2,
            'selected': [_opt(_att1, 'Imagen 1', 'circuito.png')],
            'needs_clarification': false,
            'feature_available': true,
            'quota_cost': 2,
          }
          ..attachmentsNotUsed = 1
          ..askGate = Completer<void>();
        await _pumpScreen(tester, b);
        await tester.enterText(
          find.byKey(const Key('note-tutor-input')),
          'Explícame la imagen del circuito',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('note-tutor-send')));
        await _pumpDialog(tester);
        // Aviso obligatorio antes de enviar archivos a Google.
        expect(
          find.byKey(const Key('note-tutor-consent-dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('proveedor externo'), findsOneWidget);
        expect(find.textContaining('Imagen 1 «circuito.png»'), findsOneWidget);
        expect(b.askBodies, isEmpty, reason: 'nada se envía antes de aceptar');
        await tester.tap(find.text('ACEPTAR'));
        await tester.pump();
        await tester.pump();
        expect(b.consentCalls.where((m) => m != 'GET'), ['PUT']);
        // «Leyendo adjuntos…» con los archivos que se están procesando.
        expect(find.text('Leyendo adjuntos…'), findsWidgets);
        expect(find.byKey(const Key('note-tutor-reading')), findsOneWidget);
        b.askGate!.complete();
        await tester.pumpAndSettle();
        expect(b.askBodies.single['attachment_ids'], [_att1]);
        expect(
          find.textContaining('Leído: Imagen 1 «circuito.png»'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('note-tutor-attachments-not-used')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('note-tutor-quota-cost')), findsOneWidget);
        expect(_quotaLabel(tester), '18 / 20 preguntas disponibles');
        // La segunda pregunta con archivos ya no vuelve a pedir el aviso.
        await _ask(tester, 'Y la imagen del circuito otra vez');
        expect(
          find.byKey(const Key('note-tutor-consent-dialog')),
          findsNothing,
        );
        expect(b.consentCalls.where((m) => m != 'GET'), ['PUT']);
      },
    );

    testWidgets('consentimiento: rechazar responde solo con el texto', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..nextPreview = {
          'available': 1,
          'selected': [_opt(_att1, 'Imagen 1', 'circuito.png')],
          'needs_clarification': false,
          'feature_available': true,
          'quota_cost': 2,
        }
        ..nextAttachmentStatuses = [
          {
            ..._opt(_att1, 'Imagen 1', 'circuito.png'),
            'status': 'not_sent_declined',
            'reason': 'Elegiste responder solo con el texto del apunte',
          },
        ];
      await _pumpScreen(tester, b);
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        'Explícame la imagen',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await _pumpDialog(tester);
      await tester.tap(find.text('SOLO TEXTO'));
      await tester.pumpAndSettle();
      expect(b.consentCalls.where((m) => m != 'GET'), isEmpty);
      expect(b.askBodies.single['attachments_mode'], 'text_only');
      expect(b.askBodies.single.containsKey('attachment_ids'), isFalse);
      expect(
        find.textContaining('No enviado (elegiste solo texto)'),
        findsOneWidget,
      );
      expect(_quotaLabel(tester), '19 / 20 preguntas disponibles');
    });

    testWidgets('aclaración: elegir el archivo antes de preguntar', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..consentGranted = true
        ..nextPreview = {
          'available': 2,
          'selected': <Object>[],
          'needs_clarification': true,
          'options': [
            _opt(_att1, 'Imagen 1', 'a.png'),
            _opt(_att2, 'Imagen 2', 'b.png'),
          ],
          'feature_available': true,
          'quota_cost': 1,
        };
      await _pumpScreen(tester, b);
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        'Explícame la imagen',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-clarification')), findsOneWidget);
      expect(b.askBodies, isEmpty, reason: 'no pregunta hasta aclarar');
      expect(
        tester
            .widget<NeobrutalistButton>(
              find.byKey(const Key('note-tutor-clarify-confirm')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(
        find.byKey(const Key('note-tutor-clarify-option-$_att2')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-clarify-confirm')));
      await tester.pumpAndSettle();
      expect(b.askBodies.single['attachment_ids'], [_att2]);
      expect(find.byKey(const Key('note-tutor-clarification')), findsNothing);
    });

    testWidgets('aclaración cancelada: la pregunta vuelve al campo', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..nextPreview = {
          'available': 2,
          'selected': <Object>[],
          'needs_clarification': true,
          'options': [
            _opt(_att1, 'Imagen 1', 'a.png'),
            _opt(_att2, 'Imagen 2', 'b.png'),
          ],
          'feature_available': true,
          'quota_cost': 1,
        };
      await _pumpScreen(tester, b);
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        'Explícame la imagen',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note-tutor-clarify-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-tutor-input')))
            .controller!
            .text,
        'Explícame la imagen',
      );
      expect(b.askBodies, isEmpty);
    });

    testWidgets('archivos que no se pudieron leer o superan límites', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..consentGranted = true
        ..nextPreview = {
          'available': 2,
          'selected': [
            _opt(_att1, 'PDF 1', 'danado.pdf'),
            _opt(_att2, 'PDF 2', 'enorme.pdf'),
          ],
          'needs_clarification': false,
          'feature_available': true,
          'quota_cost': 2,
        }
        ..nextAttachmentStatuses = [
          {
            ..._opt(_att1, 'PDF 1', 'danado.pdf'),
            'status': 'unreadable',
            'reason': 'El archivo está dañado, cifrado o no se puede leer',
          },
          {
            ..._opt(_att2, 'PDF 2', 'enorme.pdf'),
            'status': 'too_large',
            'reason': 'Supera 10 MB por archivo',
          },
        ];
      await _pumpScreen(tester, b);
      await _ask(tester, 'Resume todos los PDF');
      expect(
        find.textContaining('No se pudo leer: PDF 1 «danado.pdf»'),
        findsOneWidget,
      );
      expect(
        find.textContaining('No enviado (límite): PDF 2 «enorme.pdf»'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Leído:'),
        findsNothing,
        reason: 'nunca se muestra como leído',
      );
    });

    testWidgets('el backend exige consentimiento aunque la vista previa no', (
      tester,
    ) async {
      // Revocado en otro dispositivo: la vista previa (sin archivos) no pide
      // nada, pero al preguntar con archivos el backend responde 409.
      final b = FakeTutorBackend()..consentGranted = false;
      await _pumpScreen(tester, b);
      // Elección explícita previa simulada: reintento con ids.
      b.nextPreview = {
        'available': 1,
        'selected': [_opt(_att1, 'Imagen 1', 'circuito.png')],
        'needs_clarification': false,
        'feature_available': true,
        'quota_cost': 2,
      };
      b.consentGranted = true; // la vista previa lo cree concedido…
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        'Explícame la imagen',
      );
      await tester.pump();
      b.consentGranted = false; // …pero se revocó antes de preguntar
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await _pumpDialog(tester);
      // La vista previa ya leyó consentGranted=false → pide el aviso.
      expect(
        find.byKey(const Key('note-tutor-consent-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.text('ACEPTAR'));
      await tester.pumpAndSettle();
      expect(b.askBodies.last['attachment_ids'], [_att1]);
      expect(find.textContaining('Leído: Imagen 1'), findsOneWidget);
    });

    testWidgets('revocar la autorización desde el aviso del tutor', (
      tester,
    ) async {
      final b = FakeTutorBackend()..consentGranted = true;
      await _pumpScreen(tester, b);
      expect(
        find.text('Lectura de PDF e imágenes: autorizada.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('note-tutor-consent-revoke')));
      await tester.pumpAndSettle();
      expect(b.consentCalls, ['GET', 'DELETE']);
      expect(b.consentGranted, isFalse);
      expect(find.byKey(const Key('note-tutor-consent-revoke')), findsNothing);
    });

    testWidgets('reabrir una conversación conserva los estados de archivos', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      final id = b.seed(_noteA, 'Con archivos', [
        'Explícame',
        'En la Imagen 1…',
      ]);
      // Estados guardados en la respuesta (solo metadatos).
      b.msgs[id]!.last['attachments'] = [
        {..._opt(_att1, 'Imagen 1', 'circuito.png'), 'status': 'read'},
        {
          ..._opt(_att2, 'PDF 1', 'danado.pdf'),
          'status': 'unreadable',
          'reason': 'El archivo está dañado',
        },
        {
          ..._opt(
            '33333333-3333-4333-8333-cccccccccccc',
            'Imagen 2',
            'otra.png',
          ),
          'status': 'not_needed',
        },
      ];
      await _pumpScreen(tester, b);
      await _tapItem(tester, id);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Leído: Imagen 1 «circuito.png»'),
        findsOneWidget,
      );
      expect(
        find.textContaining('No se pudo leer: PDF 1 «danado.pdf»'),
        findsOneWidget,
      );
      expect(find.textContaining('otra.png'), findsNothing);
      expect(
        find.byKey(const Key('note-tutor-attachments-not-used')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('note-tutor-quota-cost')), findsOneWidget);
    });

    testWidgets('al abrir un apunte con archivos se pide el consentimiento', (
      tester,
    ) async {
      final b = FakeTutorBackend()..statusAvailable = 2;
      await _pumpScreen(tester, b);
      expect(
        find.byKey(const Key('note-tutor-consent-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('proveedor externo'), findsOneWidget);
      expect(find.textContaining('gratuit'), findsNothing);
      await tester.tap(find.text('ACEPTAR'));
      await tester.pumpAndSettle();
      expect(b.consentCalls.where((m) => m != 'GET'), ['PUT']);
      expect(b.consentGranted, isTrue);
      // Cerrar y volver a abrir: ya aceptado, no se vuelve a pedir.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();
      await _pumpScreen(tester, b);
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
      expect(
        find.text('Lectura de PDF e imágenes: autorizada.'),
        findsOneWidget,
      );
    });

    testWidgets('apunte sin archivos: no se pide nada al abrir', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      expect(b.statusCalls, 1);
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
    });

    testWidgets(
      'rechazar al abrir: preguntas con archivos van solo con texto',
      (tester) async {
        final b = FakeTutorBackend()
          ..statusAvailable = 1
          ..nextPreview = {
            'available': 1,
            'selected': [_opt(_att1, 'Imagen 1', 'circuito.png')],
            'needs_clarification': false,
            'feature_available': true,
            'quota_cost': 2,
          };
        await _pumpScreen(tester, b);
        await tester.tap(find.text('SOLO TEXTO'));
        await tester.pumpAndSettle();
        expect(b.consentGranted, isFalse);
        expect(
          find.textContaining(
            'no autorizada. El tutor responderá solo con el texto',
          ),
          findsOneWidget,
        );
        // La pregunta que necesita la imagen no vuelve a abrir el aviso y no
        // envía archivos.
        await _ask(tester, 'Explícame la imagen del circuito');
        expect(
          find.byKey(const Key('note-tutor-consent-dialog')),
          findsNothing,
        );
        expect(b.askBodies.single['attachments_mode'], 'text_only');
        expect(b.askBodies.single.containsKey('attachment_ids'), isFalse);
        // Puede cambiar de opinión desde el aviso.
        await tester.tap(find.byKey(const Key('note-tutor-reset')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('note-tutor-consent-grant')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('ACEPTAR'));
        await tester.pumpAndSettle();
        expect(b.consentGranted, isTrue);
        await _ask(tester, 'Explícame la imagen del circuito');
        expect(b.askBodies.last['attachment_ids'], [_att1]);
      },
    );

    testWidgets('revocar bloquea el envío de archivos sin volver a preguntar', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..consentGranted = true
        ..statusAvailable = 1
        ..nextPreview = {
          'available': 1,
          'selected': [_opt(_att1, 'Imagen 1', 'circuito.png')],
          'needs_clarification': false,
          'feature_available': true,
          'quota_cost': 2,
        };
      await _pumpScreen(tester, b);
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
      await tester.tap(find.byKey(const Key('note-tutor-consent-revoke')));
      await tester.pumpAndSettle();
      expect(b.consentGranted, isFalse);
      // El aviso temporal de la revocación tapa el compositor unos segundos.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await _ask(tester, 'Explícame la imagen del circuito');
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
      expect(b.askBodies.single['attachments_mode'], 'text_only');
    });

    testWidgets('indicación junto al campo solo en apuntes con archivos', (
      tester,
    ) async {
      final sin = FakeTutorBackend();
      await _pumpScreen(tester, sin);
      expect(
        find.byKey(const Key('note-tutor-attachments-hint')),
        findsNothing,
      );
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final con = FakeTutorBackend()
        ..statusAvailable = 2
        ..consentGranted = true;
      await _pumpScreen(tester, con);
      expect(
        find.byKey(const Key('note-tutor-attachments-hint')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Menciona el PDF o la imagen'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('note-tutor-consent-dialog')), findsNothing);
      // También en pantalla angosta, sin desbordes.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await _pumpScreen(tester, con, size: const Size(360, 740));
      expect(
        find.byKey(const Key('note-tutor-attachments-hint')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('seguimiento: la vista previa recibe la conversación actual', (
      tester,
    ) async {
      final b = FakeTutorBackend()..consentGranted = true;
      await _pumpScreen(tester, b);
      await _ask(tester, '¿Qué dice el apunte?');
      await _ask(tester, '¿Y qué fecha aparece?');
      expect(b.previewConversations.first, isNull);
      expect(b.previewConversations.last, b.convs.keys.single);
    });

    testWidgets('dato que no está en el texto: ofrece revisar un archivo', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..consentGranted = true
        ..nextPreview = {
          'available': 2,
          'selected': <Object>[],
          'needs_clarification': true,
          'reason': 'maybe_in_files',
          'options': [
            _opt(_att1, 'Imagen 1', 'a.png'),
            _opt(_att2, 'PDF 1', 'guia.pdf'),
          ],
          'feature_available': true,
          'quota_cost': 1,
        };
      await _pumpScreen(tester, b);
      await tester.enterText(
        find.byKey(const Key('note-tutor-input')),
        '¿Cuál es el código del laboratorio?',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await tester.pumpAndSettle();
      expect(find.textContaining('REVISO ALGÚN ARCHIVO'), findsOneWidget);
      expect(
        find.textContaining('Ese dato no aparece en el texto del apunte'),
        findsOneWidget,
      );
      expect(b.askBodies, isEmpty, reason: 'sin IA ni cuota hasta elegir');
      await tester.tap(find.byKey(const Key('note-tutor-clarify-text-only')));
      await tester.pumpAndSettle();
      expect(b.askBodies.single['attachments_mode'], 'text_only');
    });

    testWidgets('el aviso de privacidad menciona PDF e imágenes', (
      tester,
    ) async {
      await _pumpScreen(tester, FakeTutorBackend());
      expect(find.textContaining('los PDF e imágenes'), findsOneWidget);
      expect(
        find.textContaining('procesado por Google Gemini'),
        findsOneWidget,
      );
    });
  });

  group('NoteTutorScreen: preguntas y errores', () {
    testWidgets('error recuperable: reintento con la MISMA clave', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..askFailures.add(() => _err('ai_timeout', 504));
      await _pumpScreen(tester, b);
      await _ask(tester, 'mi pregunta');
      expect(find.textContaining('tardó demasiado'), findsOneWidget);
      expect(find.text('NO ENVIADA'), findsOneWidget);
      expect(b.convs, isEmpty, reason: 'un fallo no crea conversación');
      await tester.tap(find.byKey(const Key('note-tutor-retry')));
      await tester.pumpAndSettle();
      expect(b.askKeys, hasLength(2));
      expect(b.askKeys[0], isNotNull);
      expect(b.askKeys[1], b.askKeys[0]);
      expect(find.text('NO ENVIADA'), findsNothing);
      expect(b.convs.length, 1);
    });

    testWidgets('editar la pregunta fallida usa una clave nueva', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..askFailures.add(() => _err('ai_overloaded', 503));
      await _pumpScreen(tester, b);
      await _ask(tester, 'primera versión');
      expect(find.textContaining('Gemini está recibiendo'), findsOneWidget);
      await tester.tap(find.byKey(const Key('note-tutor-edit-question')));
      await tester.pumpAndSettle();
      await _ask(tester, 'segunda versión');
      expect(b.askKeys[1], isNot(b.askKeys[0]));
    });

    testWidgets('pregunta anterior en curso: mensaje propio', (tester) async {
      final b = FakeTutorBackend()
        ..askFailures.add(() => _err('conversation_busy', 409));
      await _pumpScreen(tester, b);
      await _ask(tester, 'hola');
      expect(find.textContaining('todavía está respondiendo'), findsOneWidget);
    });

    testWidgets('sin permiso: bloquea el campo y no ofrece reintento', (
      tester,
    ) async {
      final b = FakeTutorBackend()
        ..askFailures.add(() => _err('not_found', 404, 'Nota no encontrada'));
      await _pumpScreen(tester, b);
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
      final b = FakeTutorBackend()
        ..truncated = true
        ..provider = 'mock';
      await _pumpScreen(tester, b);
      await _ask(tester, 'Resume');
      expect(
        find.byKey(const Key('note-tutor-partial-context')),
        findsOneWidget,
      );
      expect(find.textContaining('primeros 40000 de 95000'), findsOneWidget);
      expect(find.text('SIMULADO'), findsOneWidget);
    });

    testWidgets('enviando: estado de carga visible', (tester) async {
      final b = FakeTutorBackend()..askGate = Completer<void>();
      await _pumpScreen(tester, b);
      await tester.enterText(find.byKey(const Key('note-tutor-input')), 'x');
      await tester.pump();
      await tester.tap(find.byKey(const Key('note-tutor-send')));
      await tester.pump();
      expect(find.byKey(const Key('note-tutor-thinking')), findsOneWidget);
      expect(find.text('ENVIANDO…'), findsOneWidget);
      b.askGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-thinking')), findsNothing);
    });

    testWidgets('límite de 2000 caracteres en la pregunta', (tester) async {
      await _pumpScreen(tester, FakeTutorBackend());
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
      await _pumpScreen(tester, FakeTutorBackend(), size: const Size(360, 740));
      await _ask(tester, 'pregunta');
      expect(tester.takeException(), isNull);
    });

    testWidgets('cambiar de sesión limpia la vista y recarga el historial', (
      tester,
    ) async {
      final b = FakeTutorBackend();
      await _pumpScreen(tester, b);
      await _ask(tester, 'hola');
      expect(find.byKey(const Key('note-tutor-user-message')), findsOneWidget);
      final loadsBefore = b.requests
          .where((r) => r.endsWith('/ai/conversations'))
          .length;
      await SessionManager.saveSession('jwt-otro', {'id': 'otro'});
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-tutor-user-message')), findsNothing);
      expect(
        b.requests.where((r) => r.endsWith('/ai/conversations')).length,
        greaterThan(loadsBefore),
      );
    });
  });
}
