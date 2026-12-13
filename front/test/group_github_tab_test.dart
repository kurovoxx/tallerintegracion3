import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/github_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/groups/group_github_tab.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';

/// Backend simulado del contrato /groups/:id/github (github_handler.go).
class _FakeGitHubBackend {
  _FakeGitHubBackend({
    this.configured = true,
    this.connected = false,
    this.isAdmin = true,
    this.repoSelected = false,
  });

  bool configured;
  bool connected;
  bool isAdmin;
  bool repoSelected;
  bool failCommits = false;
  final List<http.Request> requests = [];
  final List<Map<String, dynamic>> issues = [
    {
      'number': 1,
      'title': 'Error al guardar',
      'state': 'open',
      'author': 'ana',
      'comments': 2,
      'labels': ['bug'],
      'html_url': 'https://github.com/equipo/proyecto/issues/1',
    },
  ];

  static const _repo = {
    'id': 10,
    'full_name': 'equipo/proyecto',
    'html_url': 'https://github.com/equipo/proyecto',
    'default_branch': 'main',
  };

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  http.Response _fail(int status, String code) =>
      _json({'error': code, 'code': code}, status);

  MockClient get client => MockClient((req) async {
    requests.add(req);
    expect(req.headers['Authorization'], 'Bearer jwt-github-test');
    final path = req.url.servicePath;
    final base = '/groups/$_gid/github';
    if (path == base && req.method == 'GET') {
      return _json({
        'configured': configured,
        'connected': connected,
        'is_admin': isAdmin,
        'repository': repoSelected ? _repo : null,
      });
    }
    if (!configured) return _fail(503, 'github_not_configured');
    if (path == '$base/install' && req.method == 'POST') {
      if (!isAdmin) return _fail(403, 'forbidden');
      return _json({
        'install_url':
            'https://github.com/apps/apuntes/installations/new?state=abc',
      });
    }
    if (path == '$base/repositories') {
      return _json({
        'repositories': [
          _repo,
          {'id': 11, 'full_name': 'equipo/docs', 'private': true},
        ],
      });
    }
    if (path == '$base/repository' && req.method == 'PUT') {
      final body = jsonDecode(req.body) as Map;
      expect(body['full_name'], 'equipo/proyecto');
      repoSelected = true;
      return _json({'repository': _repo});
    }
    if (path == base && req.method == 'DELETE') {
      connected = false;
      repoSelected = false;
      return http.Response('', 204);
    }
    if (!repoSelected) return _fail(409, 'github_repo_not_selected');
    if (path == '$base/commits') {
      if (failCommits) return _fail(502, 'github_upstream');
      return _json({
        'commits': [
          {
            'sha': 'abcdef1234567',
            'message': 'feat: login con Google\n\ncuerpo largo',
            'author': 'ana',
            'date': '2026-12-01T10:00:00Z',
            'html_url': 'https://github.com/equipo/proyecto/commit/abcdef1',
          },
        ],
      });
    }
    if (path == '$base/issues' && req.method == 'GET') {
      return _json({'issues': issues});
    }
    if (path == '$base/issues' && req.method == 'POST') {
      final body = jsonDecode(req.body) as Map;
      final issue = {
        'number': 2,
        'title': body['title'],
        'state': 'open',
        'author': 'apuntes[bot]',
        'html_url': 'https://github.com/equipo/proyecto/issues/2',
      };
      issues.insert(0, issue);
      return _json({'issue': issue}, 201);
    }
    if (path == '$base/pulls') {
      return _json({
        'pull_requests': [
          {
            'number': 3,
            'title': 'Pantalla de grupos',
            'state': 'open',
            'author': 'bob',
            'draft': true,
            'html_url': 'https://github.com/equipo/proyecto/pull/3',
          },
        ],
      });
    }
    if (path == '$base/events') {
      return _json({
        'events': [
          {
            'event_type': 'push',
            'title': '2 commits en main: feat: login',
            'actor': 'ana',
            'url': 'https://github.com/equipo/proyecto/compare/a...b',
            'created_at': '2026-12-02T12:00:00Z',
          },
        ],
      });
    }
    return _fail(404, 'not_found');
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SessionManager.saveSession('jwt-github-test', {'id': 'u-test'});
  });
  tearDown(SessionManager.clear);

  Future<List<Uri>> pumpTab(
    WidgetTester tester,
    _FakeGitHubBackend backend,
  ) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final opened = <Uri>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GroupGitHubTab(
            groupId: _gid,
            service: GitHubService(client: backend.client),
            openUrl: (uri) async {
              opened.add(uri);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return opened;
  }

  group('GitHubService', () {
    test('parsea estado, commits y traduce errores del backend', () async {
      final backend = _FakeGitHubBackend(connected: true, repoSelected: true);
      final service = GitHubService(client: backend.client);

      final status = await service.getStatus(_gid);
      expect(status.configured, isTrue);
      expect(status.repository!.fullName, 'equipo/proyecto');
      expect(status.repository!.defaultBranch, 'main');

      final commits = await service.listCommits(_gid, limit: 5);
      expect(commits.single.title, 'feat: login con Google');
      expect(commits.single.shortSha, 'abcdef1');
      expect(backend.requests.last.url.queryParameters['limit'], '5');

      backend.failCommits = true;
      await expectLater(
        service.listCommits(_gid),
        throwsA(
          isA<SocialApiException>()
              .having((e) => e.statusCode, 'status', 502)
              .having((e) => e.code, 'code', 'github_upstream')
              .having((e) => e.message, 'message', contains('GitHub')),
        ),
      );
    });

    test('createIssue envía título recortado y espera 201', () async {
      final backend = _FakeGitHubBackend(connected: true, repoSelected: true);
      final issue = await GitHubService(
        client: backend.client,
      ).createIssue(_gid, title: '  Nuevo bug  ', body: 'pasos');
      expect(issue.number, 2);
      final sent = jsonDecode(backend.requests.last.body) as Map;
      expect(sent, {'title': 'Nuevo bug', 'body': 'pasos'});
    });

    test('sin sesión no llama al backend', () async {
      SessionManager.clear();
      final backend = _FakeGitHubBackend();
      await expectLater(
        GitHubService(client: backend.client).getStatus(_gid),
        throwsA(
          isA<SocialApiException>().having((e) => e.code, 'code', 'no_session'),
        ),
      );
      expect(backend.requests, isEmpty);
    });
  });

  testWidgets(
    'sin configurar en el servidor muestra aviso y no ofrece conectar',
    (tester) async {
      await pumpTab(tester, _FakeGitHubBackend(configured: false));
      expect(
        find.byKey(const ValueKey('github-not-configured')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('github-connect')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('admin conecta: abre la instalación de la GitHub App', (
    tester,
  ) async {
    final backend = _FakeGitHubBackend();
    final opened = await pumpTab(tester, backend);

    expect(find.text('CONECTAR REPOSITORIO DE GITHUB'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('github-connect')));
    await tester.pumpAndSettle();

    expect(opened.single.host, 'github.com');
    expect(opened.single.path, '/apps/apuntes/installations/new');
    expect(
      backend.requests.any(
        (r) => r.method == 'POST' && r.url.path.endsWith('/github/install'),
      ),
      isTrue,
    );
    // Tras volver de GitHub se puede refrescar el estado.
    expect(find.byKey(const ValueKey('github-refresh')), findsOneWidget);
  });

  testWidgets('miembro sin conexión no ve el botón de conectar', (
    tester,
  ) async {
    await pumpTab(tester, _FakeGitHubBackend(isAdmin: false));
    expect(find.byKey(const ValueKey('github-connect-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('github-connect')), findsNothing);
    expect(find.textContaining('Un administrador del grupo'), findsOneWidget);
  });

  testWidgets('admin elige el repositorio y ve los commits', (tester) async {
    final backend = _FakeGitHubBackend(connected: true);
    await pumpTab(tester, backend);

    expect(find.byKey(const ValueKey('github-pick-repo')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('github-repo-equipo/proyecto')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('github-repo-header')), findsOneWidget);
    expect(find.text('equipo/proyecto'), findsOneWidget);
    expect(find.text('feat: login con Google'), findsOneWidget);
    expect(find.textContaining('abcdef1 · ana'), findsOneWidget);
  });

  testWidgets('navega issues, PRs y actividad; tocar abre GitHub', (
    tester,
  ) async {
    final backend = _FakeGitHubBackend(
      connected: true,
      repoSelected: true,
      isAdmin: false,
    );
    final opened = await pumpTab(tester, backend);
    // Un miembro no ve acciones de admin.
    expect(find.byKey(const ValueKey('github-disconnect')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('github-section-issues')));
    await tester.pumpAndSettle();
    expect(find.text('#1 Error al guardar'), findsOneWidget);
    expect(find.textContaining('2 comentarios'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('github-section-pulls')));
    await tester.pumpAndSettle();
    expect(find.text('#3 Pantalla de grupos'), findsOneWidget);
    expect(find.textContaining('borrador'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('github-section-activity')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 commits en main: feat: login'));
    await tester.pumpAndSettle();
    expect(opened.last.path, '/equipo/proyecto/compare/a...b');
  });

  testWidgets('crear issue valida el título y recarga la lista', (
    tester,
  ) async {
    final backend = _FakeGitHubBackend(connected: true, repoSelected: true);
    await pumpTab(tester, backend);
    await tester.tap(find.byKey(const ValueKey('github-section-issues')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('github-new-issue')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('github-issue-submit')));
    await tester.pumpAndSettle();
    expect(find.text('El título es obligatorio.'), findsOneWidget);
    expect(backend.requests.where((r) => r.method == 'POST'), isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('github-issue-title')),
      'Falta validar fechas',
    );
    await tester.tap(find.byKey(const ValueKey('github-issue-submit')));
    await tester.pumpAndSettle();

    expect(find.text('Issue #2 creado en GitHub.'), findsOneWidget);
    expect(find.text('#2 Falta validar fechas'), findsOneWidget);
    expect(find.text('#1 Error al guardar'), findsOneWidget);
  });

  testWidgets('error de GitHub se muestra sin romper la pestaña', (
    tester,
  ) async {
    final backend = _FakeGitHubBackend(connected: true, repoSelected: true)
      ..failCommits = true;
    await pumpTab(tester, backend);
    expect(find.textContaining('GitHub rechazó la solicitud'), findsOneWidget);
    expect(find.byKey(const ValueKey('github-repo-header')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin desconecta tras confirmar', (tester) async {
    final backend = _FakeGitHubBackend(connected: true, repoSelected: true);
    await pumpTab(tester, backend);

    await tester.tap(find.byKey(const ValueKey('github-disconnect')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DESCONECTAR').last);
    await tester.pumpAndSettle();

    expect(backend.requests.any((r) => r.method == 'DELETE'), isTrue);
    expect(find.byKey(const ValueKey('github-connect')), findsOneWidget);
  });
}
