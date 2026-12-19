import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
const _linkNoteId = '22222222-2222-4222-8222-222222222222';
const _restrictedNoteId = '33333333-3333-4333-8333-333333333333';
const _linkShareId = '44444444-4444-4444-8444-444444444444';
const _restrictedShareId = '55555555-5555-4555-8555-555555555555';
const _linkUrl = 'https://ti3-brojas.dev.censei.cl/notes/$_linkNoteId';
const _linkAuthorPublicId = 'a8kp92mqwx7r';
const _restrictedAuthorPublicId = 'b8kp92mqwx7r';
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

List<String> _captureClipboard(WidgetTester tester) {
  final clipboard = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return clipboard;
}

class _GroupNotesBackend {
  _GroupNotesBackend({
    this.permissionSyncStatusRestricted = 'in_sync',
    this.linkUrl,
    this.restrictedUrl,
    this.linkCanUnshare = false,
    this.linkAuthorPublicId = _linkAuthorPublicId,
    this.linkAuthorName = 'Ana Pérez',
    this.linkAuthorPhoto = _authorPhoto,
    this.linkTitle = 'Apunte Link',
    this.restrictedTitle = 'Apunte Restricted',
  });

  final String permissionSyncStatusRestricted;
  final String? linkUrl;
  final String? restrictedUrl;
  final bool linkCanUnshare;
  final String? linkAuthorPublicId;
  final String? linkAuthorName;
  final String? linkAuthorPhoto;
  final String linkTitle;
  final String restrictedTitle;
  final Set<String> deletedShares = {};
  final List<String> deletedPaths = [];

  Map<String, Object> _note({
    required String id,
    required String title,
    required String mode,
    required String sharedId,
    required String syncStatus,
    required bool canUnshare,
    String? serverUrl,
    String? authorPublicId,
    String? authorName,
    String? authorPhoto,
  }) => {
    'id': id,
    'title': title,
    'visibility': 'private',
    'likes_count': 0,
    'is_liked': false,
    'version': 1,
    'access_mode': mode,
    'shared_note_id': sharedId,
    'permission_sync_status': syncStatus,
    'can_unshare': canUnshare,
    'link_url': ?serverUrl,
    'author_public_id': ?authorPublicId,
    'author_display_name': ?authorName,
    'author_photo_url': ?authorPhoto,
  };

  Future<http.Response> handle(http.Request req) async {
    final p = req.url.servicePath;
    if (req.method == 'GET' && p.endsWith('/groups/$_gid/notes')) {
      final all = [
        _note(
          id: _linkNoteId,
          title: linkTitle,
          mode: 'link',
          sharedId: _linkShareId,
          syncStatus: 'in_sync',
          canUnshare: linkCanUnshare,
          serverUrl: linkUrl,
          authorPublicId: linkAuthorPublicId,
          authorName: linkAuthorName,
          authorPhoto: linkAuthorPhoto,
        ),
        _note(
          id: _restrictedNoteId,
          title: restrictedTitle,
          mode: 'restricted',
          sharedId: _restrictedShareId,
          syncStatus: permissionSyncStatusRestricted,
          canUnshare: false,
          serverUrl: restrictedUrl,
          authorPublicId: _restrictedAuthorPublicId,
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
          {'id': _linkNoteId, 'title': 'Apunte Link', 'visibility': 'private'},
        ],
        'next_cursor': '',
      }, 200);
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
      home: Scaffold(
        body: GroupNotesTab(groupId: _gid, service: service),
      ),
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
    'Link muestra copiar compacto sin URL visible; Restricted no tiene copia',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final clipboard = _captureClipboard(tester);
      final backend = _GroupNotesBackend();
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      // Ambos modos son visibles y distinguibles; el autor público se muestra.
      expect(
        find.byKey(const Key('group-note-mode-$_linkNoteId')),
        findsOneWidget,
      );
      expect(find.text('LINK'), findsOneWidget);
      expect(
        find.byKey(const Key('group-note-mode-$_restrictedNoteId')),
        findsOneWidget,
      );
      expect(find.text('RESTRICTED'), findsOneWidget);
      expect(
        find.byKey(const Key('group-note-author-$_linkNoteId')),
        findsOneWidget,
      );
      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.text('Beto'), findsOneWidget);

      // Link: control compacto con icono, etiqueta corta, tooltip y semántica.
      // Ya no se expone el bloque grande con la URL.
      final copyButton = find.byKey(
        const Key('group-note-copy-link-$_linkNoteId'),
      );
      expect(copyButton, findsOneWidget);
      expect(find.byTooltip('Copiar enlace'), findsOneWidget);
      expect(find.text('COPIAR'), findsOneWidget);
      expect(
        find.descendant(
          of: copyButton,
          matching: find.byIcon(Icons.copy_rounded),
        ),
        findsOneWidget,
      );
      final button = tester.widget<NeobrutalistButton>(copyButton);
      expect(button.label, 'Copiar');
      expect(button.semanticLabel, 'Copiar enlace');
      expect(
        find.byKey(const Key('group-note-link-$_linkNoteId')),
        findsNothing,
      );
      expect(find.text(_linkUrl), findsNothing);
      expect(find.textContaining(_linkUrl), findsNothing);

      // Restricted: nunca expone enlace, botón copiar ni URL.
      expect(
        find.byKey(const Key('group-note-copy-link-$_restrictedNoteId')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('group-note-link-$_restrictedNoteId')),
        findsNothing,
      );
      expect(
        find.text('https://ti3-brojas.dev.censei.cl/notes/$_restrictedNoteId'),
        findsNothing,
      );

      await tester.tap(copyButton);
      await tester.pump();
      expect(clipboard, [_linkUrl]);
      expect(find.text('Enlace copiado.'), findsOneWidget);
      expect(find.textContaining(_linkUrl), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tarjeta en tres zonas: información, autor y un único pie de acciones',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final backend = _GroupNotesBackend(linkCanUnshare: true);
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      final linkCard = find.ancestor(
        of: find.text('Apunte Link'),
        matching: find.byType(NeobrutalistCard),
      );
      expect(linkCard, findsOneWidget);
      final linkActions = find.byKey(
        const Key('group-note-actions-$_linkNoteId'),
      );
      expect(
        find.descendant(of: linkCard, matching: linkActions),
        findsOneWidget,
      );

      // Zona 1 (información) → zona 2 (autoría) → zona 3 (acciones).
      final titleTop = tester.getTopLeft(find.text('Apunte Link')).dy;
      final badgeTop = tester
          .getTopLeft(find.byKey(const Key('group-note-mode-$_linkNoteId')))
          .dy;
      final authorTop = tester
          .getTopLeft(find.byKey(const Key('group-note-author-$_linkNoteId')))
          .dy;
      final actionsTop = tester.getTopLeft(linkActions).dy;
      expect(titleTop, lessThan(badgeTop));
      expect(badgeTop, lessThan(authorTop));
      expect(authorTop, lessThan(actionsTop));

      // Un solo pie coherente: like, Abrir principal, Copiar compacto (Link)
      // y Dejar de compartir destructivo integrado.
      expect(
        find.descendant(
          of: linkActions,
          matching: find.byKey(const Key('like-$_linkNoteId')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: linkActions, matching: find.text('ABRIR')),
        findsOneWidget,
      );
      final copyKey = find.byKey(
        const Key('group-note-copy-link-$_linkNoteId'),
      );
      expect(
        find.descendant(of: linkActions, matching: copyKey),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: linkActions,
          matching: find.text('DEJAR DE COMPARTIR'),
        ),
        findsOneWidget,
      );

      final copyButton = tester.widget<NeobrutalistButton>(copyKey);
      final openButton = tester.widget<NeobrutalistButton>(
        find.descendant(
          of: linkActions,
          matching: find.widgetWithText(NeobrutalistButton, 'ABRIR'),
        ),
      );
      final unshareButton = tester.widget<NeobrutalistButton>(
        find.descendant(
          of: linkActions,
          matching: find.widgetWithText(
            NeobrutalistButton,
            'DEJAR DE COMPARTIR',
          ),
        ),
      );
      expect(openButton.variant, NeobrutalistButtonVariant.primary);
      expect(copyButton.variant, NeobrutalistButtonVariant.secondary);
      expect(unshareButton.variant, NeobrutalistButtonVariant.danger);
      final copyPadding = copyButton.padding.resolve(TextDirection.ltr);
      final openPadding = openButton.padding.resolve(TextDirection.ltr);
      expect(copyPadding.horizontal, lessThan(openPadding.horizontal));
      expect(copyPadding.vertical, lessThan(openPadding.vertical));

      // Restricted usa la misma zona única, sin Copiar ni retiro.
      final restrictedCard = find.ancestor(
        of: find.text('Apunte Restricted'),
        matching: find.byType(NeobrutalistCard),
      );
      final restrictedActions = find.byKey(
        const Key('group-note-actions-$_restrictedNoteId'),
      );
      expect(
        find.descendant(of: restrictedCard, matching: restrictedActions),
        findsOneWidget,
      );
      expect(
        find.descendant(of: restrictedActions, matching: find.text('ABRIR')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: restrictedActions,
          matching: find.byKey(
            const Key('group-note-copy-link-$_restrictedNoteId'),
          ),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: restrictedActions,
          matching: find.text('DEJAR DE COMPARTIR'),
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
        'Link y Restricted con autor, permisos y nombres largos '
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
            linkCanUnshare: true,
            permissionSyncStatusRestricted: 'failed',
            linkAuthorName:
                'Ana Pérez con un nombre público largo para probar el recorte',
            linkTitle:
                'Apunte Link con un título largo que necesita varias líneas '
                'en pantallas angostas',
            restrictedTitle:
                'Apunte Restricted con un título largo que también debe '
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
            find.textContaining('Apunte Link con un título largo'),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-mode-$_linkNoteId')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-author-$_linkNoteId')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-copy-link-$_linkNoteId')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('group-note-actions-$_linkNoteId')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // También la segunda tarjeta (Restricted con fallo Drive) debe
          // caber sin overflow al 200 %.
          await tester.scrollUntilVisible(
            find.byKey(const Key('group-note-actions-$_restrictedNoteId')),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('group-note-mode-$_restrictedNoteId')),
            findsOneWidget,
          );
          expect(find.text('ERROR DE PERMISOS DRIVE'), findsOneWidget);
          expect(
            find.byKey(const Key('group-note-copy-link-$_restrictedNoteId')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byKey(
                const Key('group-note-actions-$_restrictedNoteId'),
              ),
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
    'autor Link sin código ni nombre muestra fallback estático y no navega',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final backend = _GroupNotesBackend(
        linkAuthorPublicId: null,
        linkAuthorName: null,
        linkAuthorPhoto: null,
      );
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      final author = find.byKey(const Key('group-note-author-$_linkNoteId'));
      expect(author, findsOneWidget);
      expect(
        find.descendant(of: author, matching: find.text('Autor')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: author,
          matching: find.byKey(
            const ValueKey('group-note-author-link-$_linkAuthorPublicId'),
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
      expect(find.byType(Tooltip), findsWidgets); // solo el autor Restricted
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'prefiere link_url del backend para Link y Restricted ignora link_url',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
      final clipboard = _captureClipboard(tester);
      final serverLink = 'https://sigma.test/notes/$_linkNoteId';
      final restrictedServerLink =
          'https://sigma.test/notes/$_restrictedNoteId';
      final backend = _GroupNotesBackend(
        linkUrl: serverLink,
        restrictedUrl: restrictedServerLink,
      );
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);

      expect(find.textContaining(serverLink), findsNothing);
      expect(find.textContaining(restrictedServerLink), findsNothing);
      expect(
        find.byKey(const Key('group-note-copy-link-$_restrictedNoteId')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const Key('group-note-copy-link-$_linkNoteId')),
      );
      await tester.pump();
      expect(clipboard, [serverLink]);
      expect(find.textContaining(serverLink), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('link_url ajeno o inválido cae al enlace local de Pillán', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final clipboard = _captureClipboard(tester);
    final backend = _GroupNotesBackend(
      linkUrl: 'https://sigma.test/notes/99999999-9999-4999-8999-999999999999',
    );
    final service = NotesSharingService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpTab(tester, service);

    expect(
      find.textContaining(
        'https://sigma.test/notes/99999999-9999-4999-8999-999999999999',
      ),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const Key('group-note-copy-link-$_linkNoteId')),
    );
    await tester.pump();
    expect(clipboard, [_linkUrl]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fallo de permisos Drive de Restricted se muestra visible', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final backend = _GroupNotesBackend(
      permissionSyncStatusRestricted: 'failed',
    );
    final service = NotesSharingService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpTab(tester, service);

    expect(find.text('ERROR DE PERMISOS DRIVE'), findsOneWidget);
    expect(
      find.byKey(const Key('group-note-copy-link-$_restrictedNoteId')),
      findsNothing,
    );
    // El fallo no bloquea el acceso interno a la nota.
    expect(find.text('ABRIR'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'can_unshare del backend permite retirar sin depender de user_id',
    (tester) async {
      await SessionManager.saveSession(_jwtFor(_outsiderId), {
        'id': _outsiderId,
      });
      final backend = _GroupNotesBackend(linkCanUnshare: true);
      final service = NotesSharingService(client: MockClient(backend.handle));
      addTearDown(service.dispose);

      await _pumpTab(tester, service);
      expect(find.text('DEJAR DE COMPARTIR'), findsOneWidget);

      await tester.tap(find.text('DEJAR DE COMPARTIR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('RETIRAR'));
      await tester.pumpAndSettle();

      expect(backend.deletedPaths, ['/notes/shared/$_linkShareId']);
      expect(find.text('Apunte Link'), findsNothing);
      // La nota restricted (sin can_unshare) sigue en el grupo y no se retira.
      expect(find.text('Apunte Restricted'), findsOneWidget);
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
                  'id': _linkNoteId,
                  'title': 'Apunte ajeno',
                  'visibility': 'private',
                  'user_id': _ownerId,
                  'access_mode': 'link',
                  'shared_note_id': _linkShareId,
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
        'id': _linkNoteId,
        'title': 'Apunte Link',
        'visibility': 'private',
        'likes_count': 2,
        'is_liked': true,
        'version': 3,
        'user_id': _ownerId,
        'access_mode': 'link',
        'shared_note_id': _linkShareId,
        'permission_sync_status': 'in_sync',
        'link_url': ' https://sigma.test/notes/$_linkNoteId ',
        'author_public_id': ' A8KP92MQWX7R ',
        'author_display_name': '  Ana Pérez  ',
        'author_photo_url': ' $_authorPhoto ',
        'can_unshare': true,
      });
      expect(note.linkUrl, 'https://sigma.test/notes/$_linkNoteId');
      expect(note.authorPublicId, _linkAuthorPublicId);
      expect(note.authorDisplayName, 'Ana Pérez');
      expect(note.authorPhotoUrl, _authorPhoto);
      expect(note.canUnshare, isTrue);
      final liked = note.copyWith(likesCount: 3);
      expect(liked.linkUrl, note.linkUrl);
      expect(liked.authorPublicId, note.authorPublicId);
      expect(liked.authorDisplayName, note.authorDisplayName);
      expect(liked.authorPhotoUrl, note.authorPhotoUrl);
      expect(liked.canUnshare, isTrue);

      final dangerous = SharedGroupNote.fromJson({
        'id': _linkNoteId,
        'title': 'Peligrosa',
        'author_public_id': _ownerId,
        'author_photo_url': 'https://remote.example/photo.png',
      });
      expect(dangerous.authorPublicId, isNull);
      expect(dangerous.authorPhotoUrl, isNull);
      expect(dangerous.canUnshare, isFalse);

      final legacy = SharedGroupNote.fromJson({
        'id': _linkNoteId,
        'title': 'Legacy',
        'visibility': 'private',
      });
      expect(legacy.linkUrl, isNull);
      expect(legacy.authorPublicId, isNull);
      expect(legacy.authorDisplayName, isNull);
      expect(legacy.authorPhotoUrl, isNull);
      expect(legacy.canUnshare, isFalse);
    },
  );

  testWidgets('respuesta legacy sin access_mode no muestra enlace ni retiro', (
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
                'id': _linkNoteId,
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
    expect(find.byKey(const Key('group-note-link-$_linkNoteId')), findsNothing);
    expect(
      find.byKey(const Key('group-note-copy-link-$_linkNoteId')),
      findsNothing,
    );
    expect(find.text('COPIAR'), findsNothing);
    expect(find.text('DEJAR DE COMPARTIR'), findsNothing);
  });

  testWidgets('modal de compartir usa la misma política Link/Restricted', (
    tester,
  ) async {
    await SessionManager.saveSession(_jwtFor(_ownerId), {'id': _ownerId});
    final backend = _GroupNotesBackend();
    final service = NotesSharingService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpTab(tester, service);
    await tester.tap(find.text('COMPARTIR UN APUNTE'));
    await tester.pumpAndSettle();
    expect(find.text(NotesSharingService.linkModeDescription), findsOneWidget);

    final dialog = find.byType(NeobrutalistDialog);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('RESTRICTED')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(NotesSharingService.restrictedModeDescription),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
