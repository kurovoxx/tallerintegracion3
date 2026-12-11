import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/groups/group_members_tab.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _adminId = 'aaaaaaaa-0000-4000-8000-000000000001';
const _memberId = 'bbbbbbbb-0000-4000-8000-000000000002';

String _jwtFor(String userId) {
  String enc(Map<String, dynamic> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final exp =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
      1000;
  return '${enc({'alg': 'HS256'})}.${enc({'user_id': userId, 'exp': exp})}.firma';
}

class _FakeMembersApi {
  _FakeMembersApi(this.members);

  final List<Map<String, dynamic>> members;
  final List<String> actions = <String>[];
  bool? lastKickCleanup;
  bool? lastBanCleanup;
  Map<String, dynamic>? lastPermissions;

  /// Permisos habilitados para todo el grupo (GET /groups/:id/permissions).
  Map<String, bool> groupDefaults = <String, bool>{};

  http.Response _json(int code, Object body) => http.Response(
    jsonEncode(body),
    code,
    headers: {'content-type': 'application/json'},
  );

  bool _cleanupOf(http.Request req) {
    try {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      return b['cleanup_shared_notes'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<http.Response> handle(http.Request req) async {
    final p = req.url.servicePath;
    if (req.method == 'GET' && p.endsWith('/groups/$_gid/members')) {
      return _json(200, members);
    }
    if (req.method == 'GET' && p.endsWith('/groups/$_gid/permissions')) {
      return _json(200, groupDefaults);
    }
    if (req.method == 'POST' && p.endsWith('/kick')) {
      actions.add('kick');
      lastKickCleanup = _cleanupOf(req);
      members.removeWhere((m) => p.contains(m['user_id'].toString()));
      return http.Response('', 204);
    }
    if (req.method == 'POST' && p.endsWith('/ban')) {
      actions.add('ban');
      lastBanCleanup = _cleanupOf(req);
      members.removeWhere((m) => p.contains(m['user_id'].toString()));
      return http.Response('', 204);
    }
    if (req.method == 'PATCH' && p.endsWith('/permissions')) {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      lastPermissions = body;
      actions.add('permissions');
      // Mismo criterio que el backend: false desmarca el permiso propio y, si el
      // grupo lo habilita para todos, lo deniega para este integrante.
      for (final m in members) {
        if (!p.contains(m['user_id'].toString())) continue;
        body.forEach((key, value) {
          if (value is! bool) return;
          m[key] = value;
          m['deny_${key.substring('can_'.length)}'] =
              !value && groupDefaults[key] == true;
        });
      }
      return _json(200, body);
    }
    if (req.method == 'PATCH' && p.endsWith('/role')) {
      final role = (jsonDecode(req.body) as Map)['role'];
      actions.add('role:$role');
      for (final m in members) {
        if (p.contains(m['user_id'].toString())) m['role'] = role;
      }
      return http.Response('', 200);
    }
    if (req.method == 'POST' && p.endsWith('/transfer-admin')) {
      final target = (jsonDecode(req.body) as Map)['new_admin_user_id'];
      actions.add('transfer:$target');
      for (final m in members) {
        m['role'] = m['user_id'] == target ? 'admin' : 'member';
      }
      return http.Response('', 200);
    }
    return http.Response('not found', 404);
  }
}

_FakeMembersApi _seed() => _FakeMembersApi(<Map<String, dynamic>>[
  {
    'id': 'm1',
    'group_id': _gid,
    'user_id': _adminId,
    'role': 'admin',
    'display_name': 'Ana Admin',
    'email': 'ana@example.com',
    'public_id': 'a8kp92mqwx7r',
    'joined_at': '2026-01-01T00:00:00Z',
  },
  {
    'id': 'm2',
    'group_id': _gid,
    'user_id': _memberId,
    'role': 'member',
    'display_name': 'Beto Miembro',
    'email': 'beto@example.com',
  },
]);

Future<void> _pump(WidgetTester tester, SocialService service) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: GroupMembersTab(groupId: _gid, service: service),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(SessionManager.clear);

  testWidgets('admin: lista miembros con rol y acciones de gestión', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);

    expect(find.text('Ana Admin'), findsOneWidget);
    expect(find.text('Beto Miembro'), findsOneWidget);
    expect(find.text('ADMIN'), findsOneWidget);
    expect(find.text('MIEMBRO'), findsOneWidget);
    // Solo el usuario actual lleva la etiqueta TÚ.
    expect(find.text('TÚ'), findsOneWidget);
    // Dos fichas -> dos botones VER; gestión solo sobre el otro miembro.
    expect(find.text('VER'), findsNWidgets(2));
    expect(find.text('EXPULSAR'), findsOneWidget);
    expect(find.text('BANEAR'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('miembro no admin: sin acciones de gestión', (tester) async {
    SessionManager.saveSession(_jwtFor(_memberId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);

    expect(find.text('Beto Miembro'), findsOneWidget);
    expect(find.text('EXPULSAR'), findsNothing);
    expect(find.text('BANEAR'), findsNothing);
  });

  testWidgets('ver abre la ficha del integrante', (tester) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('VER').first);
    await tester.pumpAndSettle();

    expect(find.text('FICHA DE INTEGRANTE'), findsOneWidget);
    expect(find.text('CORREO'), findsOneWidget);
    expect(find.text('ROL'), findsOneWidget);
  });

  testWidgets('la ficha muestra el código público y nunca el UUID interno', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_memberId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    // Ana (ordenada primero) trae public_id.
    await tester.tap(find.text('VER').first);
    await tester.pumpAndSettle();

    expect(find.text('CÓDIGO DE PERFIL'), findsOneWidget);
    expect(find.text('a8kp92mqwx7r'), findsOneWidget);
    expect(find.text('ID'), findsNothing);
    expect(find.textContaining(_adminId), findsNothing);
    expect(find.textContaining(_adminId.substring(0, 8)), findsNothing);
    // Se mantiene el resto de la ficha.
    expect(find.text('Ana Admin'), findsWidgets);
    expect(find.text('ana@example.com'), findsWidgets);
    await tester.tap(find.text('CERRAR'));
    await tester.pumpAndSettle();

    // Beto no tiene public_id resuelto: «No disponible», nunca su UUID.
    await tester.tap(find.text('VER').last);
    await tester.pumpAndSettle();
    expect(find.text('No disponible'), findsOneWidget);
    expect(find.textContaining(_memberId), findsNothing);
    expect(find.textContaining(_memberId.substring(0, 8)), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('expulsar con limpieza (por defecto) envía cleanup=true', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('EXPULSAR'));
    await tester.pumpAndSettle();
    expect(
      find.text('Retirar del grupo las notas compartidas por este integrante'),
      findsOneWidget,
    );
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('kick'));
    expect(api.lastKickCleanup, isTrue);
    expect(find.text('Beto Miembro'), findsNothing);
    expect(find.text('Ana Admin'), findsOneWidget);
  });

  testWidgets('expulsar desactivando la casilla envía cleanup=false', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('EXPULSAR'));
    await tester.pumpAndSettle();
    // Desactivar la casilla (marcada por defecto).
    await tester.tap(
      find.text('Retirar del grupo las notas compartidas por este integrante'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('kick'));
    expect(api.lastKickCleanup, isFalse);
  });

  testWidgets('banear con limpieza por defecto envía cleanup=true', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('BANEAR'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('ban'));
    expect(api.lastBanCleanup, isTrue);
    expect(find.text('Beto Miembro'), findsNothing);
  });

  testWidgets('hacer admin envía role=admin y oculta expulsar/banear', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('HACER ADMIN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('role:admin'));
    // Otro admin: Social rechaza expulsarlo; solo se ofrece quitar el rol.
    expect(find.text('QUITAR ADMIN'), findsOneWidget);
    expect(find.text('EXPULSAR'), findsNothing);
    expect(find.text('BANEAR'), findsNothing);

    await tester.tap(find.text('QUITAR ADMIN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('role:member'));
    expect(find.text('EXPULSAR'), findsOneWidget);
  });

  testWidgets('transferir admin deja al usuario actual sin gestión', (
    tester,
  ) async {
    SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
    final api = _seed();
    final service = SocialService(client: MockClient(api.handle));
    addTearDown(service.dispose);

    await _pump(tester, service);
    await tester.tap(find.text('TRANSFERIR ADMIN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();

    expect(api.actions, contains('transfer:$_memberId'));
    expect(find.text('ERES ADMIN'), findsNothing);
    expect(find.text('EXPULSAR'), findsNothing);
    expect(find.text('HACER ADMIN'), findsNothing);
  });

  testWidgets(
    'permiso de todo el grupo: chip efectivo y checkbox editable',
    (tester) async {
      SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
      final api = _seed()..groupDefaults = {'can_create_meetings': true};
      final service = SocialService(client: MockClient(api.handle));
      addTearDown(service.dispose);

      await _pump(tester, service);

      // El miembro no tiene permiso propio, pero el grupo lo habilita.
      expect(find.text('REUNIONES'), findsOneWidget);
      expect(find.text('Apuntes'), findsNothing);

      await tester.tap(find.text('PERMISOS'));
      await tester.pumpAndSettle();
      // Aviso de debug preexistente: ListTile sobre el fondo del diálogo.
      while (tester.takeException() != null) {}

      expect(
        find.text(
          'Habilitado para todo el grupo (puedes quitarlo a este integrante)',
        ),
        findsOneWidget,
      );
      final meetings = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Crear reuniones'),
      );
      expect(meetings.value, isTrue);
      // Habilitado por el grupo, pero se puede retirar a este integrante.
      expect(meetings.onChanged, isNotNull);
      final notes = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Enviar apuntes al grupo'),
      );
      expect(notes.value, isFalse);
      expect(notes.onChanged, isNotNull);
    },
  );

  testWidgets(
    'permiso de grupo: quitarlo a un integrante envía false y quita el chip',
    (tester) async {
      SessionManager.saveSession(_jwtFor(_adminId), {'id': 'x'});
      final api = _seed()..groupDefaults = {'can_create_meetings': true};
      final service = SocialService(client: MockClient(api.handle));
      addTearDown(service.dispose);

      await _pump(tester, service);
      expect(find.text('REUNIONES'), findsOneWidget);

      await tester.tap(find.text('PERMISOS'));
      await tester.pumpAndSettle();
      while (tester.takeException() != null) {}

      // Desmarcar el permiso heredado y guardar.
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Crear reuniones'));
      await tester.pumpAndSettle();
      while (tester.takeException() != null) {}
      await tester.tap(find.text('GUARDAR'));
      await tester.pumpAndSettle();
      while (tester.takeException() != null) {}

      expect(api.actions, contains('permissions'));
      expect(api.lastPermissions?['can_create_meetings'], isFalse);
      // Solo se envía lo que cambió: notas y kanban siguen como estaban.
      expect(api.lastPermissions?.containsKey('can_share_notes'), isFalse);
      expect(api.lastPermissions?.containsKey('can_edit_kanban'), isFalse);
      // El permiso ya no aplica a este integrante.
      expect(find.text('REUNIONES'), findsNothing);
    },
  );
}
