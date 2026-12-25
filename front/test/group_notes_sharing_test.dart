import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/notes_sharing_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/groups/group_notes_tab.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _ownerId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _outsiderId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _firstNoteId = '22222222-2222-4222-8222-222222222222';
const _secondNoteId = '33333333-3333-4333-8333-333333333333';
const _firstShareId = '44444444-4444-4444-8444-444444444444';
const _secondShareId = '55555555-5555-4555-8555-555555555555';
const _candidateNoteId = '66666666-6666-4666-8666-666666666666';
const _firstAuthorPublicId = 'a8kp92mqwx7r';
const _secondAuthorPublicId = 'b8kp92mqwx7r';
const _authorPhoto =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

String _jwtFor(String userId) {
  String enc(Map<String, dynamic> map) =>
      base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${enc({'user_id': userId, 'exp': now + 3600})}.sig';
}

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _GroupNotesBackend {
  _GroupNotesBackend({
    this.secondSyncStatus = 'in_sync',
    this.firstCanUnshare = false,
    this.firstAuthorPublicId = _firstAuthorPublicId,
    this.firstAuthorName = 'Ana Pérez',
    this.firstAuthorPhoto = _authorPhoto,
    this.firstVisibility = 'private',
    this.firstTitle = 'Apunte primero',
    this.secondTitle = 'Apunte segundo',
  });

  final String secondSyncStatus;
  final bool firstCanUnshare;
  final String? firstAuthorPublicId;
  final String? firstAuthorName;
  final String? firstAuthorPhoto;
  final String firstVisibility;
  final String firstTitle;
  final String secondTitle;
  final Set<String> deletedShares = {};
  final List<String> deletedPaths = [];
  final List<Map<String, dynamic>> shareRequests = [];

  Map<String, Object?> _note({
    required String id,
    required String title,
    required String sharedId,
    required String syncStatus,
    required bool canUnshare,
    required String visibility,
    String? authorPublicId,
    String? authorName,
    String? authorPhoto,
  }) => {
    'id': id,
    'title': title,
    'visibility': visibility,
    'likes_count': 0,
    'is_liked': false,
    'version': 1,
    'access_mode': 'restricted',
    'shared_note_id': sharedId,
    'permission_sync_status': syncStatus,
    'can_unshare': canUnshare,
    'author_public_id': ?authorPublicId,
    'author_display_name': ?authorName,
    'author_photo_url': ?authorPhoto,
  };

  Future<http.Response> handle(http.Request req) async {
    final p = req.url.servicePath;
    if (req.method == 'GET' && p.endsWith('/groups/$_gid/notes')) {
      final all = [
        _note(
          id: _firstNoteId,
          title: firstTitle,
          sharedId: _firstShareId,
          syncStatus: 'in_sync',
          canUnshare: firstCanUnshare,
          visibility: firstVisibility,
          authorPublicId: firstAuthorPublicId,
          authorName: firstAuthorName,
          authorPhoto: firstAuthorPhoto,
        ),
        _note(
          id: _secondNoteId,
          title: secondTitle,
          sharedId: _secondShareId,
          syncStatus: secondSyncStatus,
          canUnshare: false,
          visibility: 'private',
          authorPublicId: _secondAuthorPublicId,
          authorName: 'Beto',
        ),
      ];
      final notes = [
        for (final entry in all)
          if (!deletedShares.contains(entry['shared_note_id'])) entry,
      ];
      return _json({'notes': notes, 'next_cursor': ''}, 200);
    }
    if (req.method == 'GET' && p.endsWith('/notes/me')) {
      return _json({
        'notes': [
          {
            'id': _candidateNoteId,
            'title': firstTitle,
            'visibility': firstVisibility,
          },
        ],
        'next_cursor': '',
      }, 200);
    }
    if (req.method == 'POST' &&
        p.contains('/notes/') &&
        p.endsWith('/share')) {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      shareRequests.add(body);
      return _json({'shared_note_id': _firstShareId}, 201);
    }
    if (req.method == 'DELETE' && p.contains('/notes/shared/')) {
      deletedPaths.add(p);
      deletedShares.add(p.split('/').last);
      return http.Response('', 204);
    }
    return http.Response('not found', 404);
  }
}

Future<void> _pumpTab(WidgetTester tester, NotesSharingService service) async {
  tester.view.physicalSize = const Size(1280, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: GroupNotesTab(groupId: _gid, service: service)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(SessionManager.clear);

  testWidgets(
    'tarjetas sin badges ni acciones de enlace o modo; visibilidad y autor visibles',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final backend = _GroupNotesBackend(firstVisibility: 'public');
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      expect(find.text('Apunte primero'), findsOneWidget);
      expect(find.text('Apunte segundo'), findsOneWidget);
      expect(
        find.byKey(const Key('group-note-visibility-$_firstNoteId')),
        findsOneWidget,
      );
      expect(find.text('PÚBLICA'), findsOneWidget);
      expect(find.text('PRIVADA'), findsOneWidget);
      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.text('Beto'), findsOneWidget);

      // Sin rastros de enlaces ni conceptos de modos en la UI.
      expect(find.text('LINK'), findsNothing);
      expect(find.text('RESTRICTED'), findsNothing);
      expect(find.text('COPIAR'), findsNothing);
      expect(find.text('COPIAR ENLACE'), findsNothing);
      expect(find.byTooltip('Copiar enlace'), findsNothing);
      expect(
        find.byKey(const Key('group-note-mode-$_firstNoteId')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('group-note-copy-link-$_firstNoteId')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('group-note-copy-link-$_secondNoteId')),
        findsNothing,
      );
      expect(find.textContaining('https://'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tarjeta en tres zonas: información, autor y un único pie de acciones',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final backend = _GroupNotesBackend(firstCanUnshare: true);
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      final firstCard = find.ancestor(
        of: find.text('Apunte primero'),
        matching: find.byType(NeobrutalistCard),
      );
      expect(firstCard, findsOneWidget);
      final firstActions = find.byKey(
        const Key('group-note-actions-$_firstNoteId'),
      );
      expect(
        find.descendant(of: firstCard, matching: firstActions),
        findsOneWidget,
      );

      // Zona 1 (información) → zona 2 (autoría) → zona 3 (acciones).
      final titleTop = tester.getTopLeft(find.text('Apunte primero')).dy;
      final badgeTop = tester
          .getTopLeft(
            find.byKey(const Key('group-note-visibility-$_firstNoteId')),
          )
          .dy;
      final authorTop = tester
          .getTopLeft(find.byKey(const Key('group-note-author-$_firstNoteId')))
          .dy;
      final actionsTop = tester.getTopLeft(firstActions).dy;
      expect(titleTop, lessThan(badgeTop));
      expect(badgeTop, lessThan(authorTop));
      expect(authorTop, lessThan(actionsTop));

      // Un solo pie coherente: like, Abrir principal y Dejar de compartir.
      expect(
        find.descendant(
          of: firstActions,
          matching: find.byKey(const Key('like-$_firstNoteId')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: firstActions, matching: find.text('ABRIR')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: firstActions,
          matching: find.text('DEJAR DE COMPARTIR'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: firstActions,
          matching: find.byTooltip('Copiar enlace'),
        ),
        findsNothing,
      );

      final openButton = tester.widget<NeobrutalistButton>(
        find.descendant(
          of: firstActions,
          matching: find.widgetWithText(NeobrutalistButton, 'ABRIR'),
        ),
      );
      final unshareButton = tester.widget<NeobrutalistButton>(
        find.descendant(
          of: firstActions,
          matching: find.widgetWithText(
            NeobrutalistButton,
            'DEJAR DE COMPARTIR',
          ),
        ),
      );
      expect(openButton.variant, NeobrutalistButtonVariant.primary);
      expect(unshareButton.variant, NeobrutalistButtonVariant.danger);

      // La segunda tarjeta no tiene retiro ni copia.
      final secondActions = find.byKey(
        const Key('group-note-actions-$_secondNoteId'),
      );
      expect(
        find.descendant(of: secondActions, matching: find.text('ABRIR')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: secondActions,
          matching: find.text('DEJAR DE COMPARTIR'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: secondActions,
          matching: find.byKey(
            const Key('group-note-copy-link-$_secondNoteId'),
          ),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(360, 640),
    const Size(768, 1024),
    const Size(1440, 900),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'tarjetas con autor, permisos y nombres largos '
        '${size.width.toInt()} px escala $scale sin desbordes',
        (tester) async {
          await SessionManager.saveSession(_jwtFor(_ownerId), {
            'id': _ownerId,
          });
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final backend = _GroupNotesBackend(
            firstCanUnshare: true,
            secondSyncStatus: 'failed',
            firstAuthorName:
                'Ana Pérez con un nombre público largo para probar el recorte',
            firstTitle:
                'Apunte primero con un título largo que necesita varias líneas '
                'en pantallas angostas',
            secondTitle:
                'Apunte segundo con un título largo que también debe '
                'envolver sin desbordar',
          );
          final service = NotesSharingService(
            client: MockClient(backend.handle),
          );
          addTearDown(service.dispose);

          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: GroupNotesTab(groupId: _gid, service: service),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('APUNTES COMPARTIDOS'), findsOneWidget);
          expect(
            find.textContaining('Apunte primero con un título largo'),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-author-$_firstNoteId')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-actions-$_firstNoteId')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-copy-link-$_firstNoteId')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);

          // También la segunda tarjeta (fallo Drive) debe caber sin overflow
          // al 200 %.
          await tester.scrollUntilVisible(
            find.byKey(const Key('group-note-actions-$_secondNoteId')),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(find.text('ERROR DE PERMISOS DRIVE'), findsOneWidget);
          expect(
            find.byKey(const Key('group-note-copy-link-$_secondNoteId')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('group-note-actions-$_secondNoteId')),
              matching: find.text('DEJAR DE COMPARTIR'),
            ),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'autor sin código ni nombre muestra fallback estático y no navega',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final backend = _GroupNotesBackend(
        firstAuthorPublicId: null,
        firstAuthorName: null,
        firstAuthorPhoto: null,
      );
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      final author = find.byKey(const Key('group-note-author-$_firstNoteId'));
      expect(author, findsOneWidget);
      expect(
        find.descendant(of: author, matching: find.text('Autor')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: author,
          matching: find.byKey(
            const ValueKey('group-note-author-link-$_firstAuthorPublicId'),
          ),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: author, matching: find.byType(Tooltip)),
        findsNothing,
      );
      await tester.tap(author);
      await tester.pump();
      expect(find.byType(Tooltip), findsWidgets); // solo el autor con perfil
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('fallo de permisos Drive se muestra visible sin bloquear Abrir', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final backend = _GroupNotesBackend(secondSyncStatus: 'failed');
    final service = NotesSharingService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpTab(tester, service);

    expect(find.text('ERROR DE PERMISOS DRIVE'), findsOneWidget);
    expect(find.text('ABRIR'), findsNWidgets(2));
    expect(find.text('RESTRICTED'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'can_unshare del backend permite retirar sin depender de user_id',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_outsiderId), {
        'id': _outsiderId,
      });
      final backend = _GroupNotesBackend(firstCanUnshare: true);
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);
      expect(find.text('DEJAR DE COMPARTIR'), findsOneWidget);

      await tester.tap(find.text('DEJAR DE COMPARTIR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('RETIRAR'));
      await tester.pumpAndSettle();

      expect(backend.deletedPaths, ['/notes/shared/$_firstShareId']);
      expect(find.text('Apunte primero'), findsNothing);
      // La segunda nota (sin can_unshare) sigue en el grupo y no se retira.
      expect(find.text('Apunte segundo'), findsOneWidget);
      expect(find.text('DEJAR DE COMPARTIR'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'un no autor no ve Dejar de compartir aunque un user_id legacy coincida',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final service = NotesSharingService(
        client: MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.servicePath.endsWith('/groups/$_gid/notes')) {
            return _json({
              'notes': [
                {
                  'id': _firstNoteId,
                  'title': 'Apunte ajeno',
                  'visibility': 'private',
                  'user_id': _ownerId,
                  'access_mode': 'restricted',
                  'shared_note_id': _firstShareId,
                  'can_unshare': false,
                },
              ],
              'next_cursor': '',
            }, 200);
          }
          return http.Response('not found', 404);
        }),
      );
      addTearDown(service.dispose);

      await _pumpTab(tester, service);
      expect(find.text('DEJAR DE COMPARTIR'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'SharedGroupNote.fromJson parsea autor público y can_unshare sin UUID',
    () {
      final note = SharedGroupNote.fromJson({
        'id': _firstNoteId,
        'title': 'Apunte primero',
        'visibility': 'private',
        'likes_count': 2,
        'is_liked': true,
        'version': 3,
        'user_id': _ownerId,
        'access_mode': 'restricted',
        'shared_note_id': _firstShareId,
        'permission_sync_status': 'in_sync',
        'author_public_id': ' A8KP92MQWX7R ',
        'author_display_name': '  Ana Pérez  ',
        'author_photo_url': ' $_authorPhoto ',
        'can_unshare': true,
      });
      expect(note.authorPublicId, _firstAuthorPublicId);
      expect(note.authorDisplayName, 'Ana Pérez');
      expect(note.authorPhotoUrl, _authorPhoto);
      expect(note.canUnshare, isTrue);
      final liked = note.copyWith(likesCount: 3);
      expect(liked.authorPublicId, note.authorPublicId);
      expect(liked.authorDisplayName, note.authorDisplayName);
      expect(liked.authorPhotoUrl, note.authorPhotoUrl);
      expect(liked.canUnshare, isTrue);

      final dangerous = SharedGroupNote.fromJson({
        'id': _firstNoteId,
        'title': 'Peligrosa',
        'author_public_id': _ownerId,
        'author_photo_url': 'https://remote.example/photo.png',
      });
      expect(dangerous.authorPublicId, isNull);
      expect(dangerous.authorPhotoUrl, isNull);
      expect(dangerous.canUnshare, isFalse);

      final legacy = SharedGroupNote.fromJson({
        'id': _firstNoteId,
        'title': 'Legacy',
        'visibility': 'private',
      });
      expect(legacy.authorPublicId, isNull);
      expect(legacy.authorDisplayName, isNull);
      expect(legacy.authorPhotoUrl, isNull);
      expect(legacy.canUnshare, isFalse);
    },
  );

  testWidgets('respuesta legacy sin access_mode muestra nota sin acciones extra', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final service = NotesSharingService(
      client: MockClient((req) async {
        if (req.method == 'GET' &&
            req.url.servicePath.endsWith('/groups/$_gid/notes')) {
          return _json({
            'notes': [
              {
                'id': _firstNoteId,
                'title': 'Nota legacy',
                'visibility': 'private',
                'user_id': _ownerId,
              },
            ],
            'next_cursor': '',
          }, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    await _pumpTab(tester, service);
    expect(find.text('Nota legacy'), findsOneWidget);
    expect(find.text('Autor'), findsOneWidget);
    expect(find.text('COPIAR'), findsNothing);
    expect(find.text('DEJAR DE COMPARTIR'), findsNothing);
    expect(find.text('RESTRICTED'), findsNothing);
    expect(find.text('LINK'), findsNothing);
  });

  testWidgets('modal de compartir elige nota y envía restricted sin modos', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final backend = _GroupNotesBackend();
    final service = NotesSharingService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpTab(tester, service);
    await tester.tap(find.text('COMPARTIR UN APUNTE'));
    await tester.pumpAndSettle();

    expect(find.text('COMPARTIR UNA NOTA'), findsOneWidget);
    expect(find.text('MODO'), findsNothing);
    expect(find.text('LINK'), findsNothing);
    expect(find.text('RESTRICTED'), findsNothing);
    expect(find.textContaining('Cualquier persona'), findsNothing);
    expect(find.textContaining('Solo miembros'), findsNothing);

    await tester.tap(find.text('COMPARTIR'));
    await tester.pumpAndSettle();

    expect(backend.shareRequests, [
      {'group_id': _gid, 'access_mode': 'restricted'},
    ]);
    expect(find.text('Nota compartida con el grupo.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
