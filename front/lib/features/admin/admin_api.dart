import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/services/api_config.dart';
import '../../core/services/authed_client.dart';
import '../../core/services/friendly_error.dart';
import '../../core/services/session_manager.dart';

// Cliente del panel de administración de plataforma (auth: /admin/*).
// Contrato: endpointDoc/Auth/Admin/ADMIN-panel.md.

class AdminApiException implements Exception, ApiFailure {
  AdminApiException(this.message, {this.code, this.statusCode});

  final String message;
  @override
  final String? code;

  @override
  final int? statusCode;

  /// Para logs: conserva código y status fuera de la vista del usuario.
  String get debugLabel => '[${code ?? 'error'}:${statusCode ?? '?'}] $message';

  @override
  String toString() => message;
}

int? _intOrNull(Object? v) => v is num ? v.toInt() : null;

DateTime? _dateOrNull(Object? v) =>
    v is String ? DateTime.tryParse(v)?.toLocal() : null;

class AdminOverview {
  const AdminOverview({
    required this.totalUsers,
    required this.activeUsers,
    required this.suspendedUsers,
    required this.admins,
    required this.verifiedUsers,
    required this.newLast7d,
    required this.newLast30d,
    this.curricula,
    this.subjects,
    this.notes,
    this.publicNotes,
    this.groups,
  });

  final int totalUsers;
  final int activeUsers;
  final int suspendedUsers;
  final int admins;
  final int verifiedUsers;
  final int newLast7d;
  final int newLast30d;

  // null = el backend no pudo leer ese esquema (se muestra "—").
  final int? curricula;
  final int? subjects;
  final int? notes;
  final int? publicNotes;
  final int? groups;

  factory AdminOverview.fromJson(Map<String, dynamic> json) {
    final u = (json['users'] as Map?)?.cast<String, dynamic>() ?? const {};
    final p = (json['platform'] as Map?)?.cast<String, dynamic>() ?? const {};
    return AdminOverview(
      totalUsers: _intOrNull(u['total']) ?? 0,
      activeUsers: _intOrNull(u['active']) ?? 0,
      suspendedUsers: _intOrNull(u['suspended']) ?? 0,
      admins: _intOrNull(u['admins']) ?? 0,
      verifiedUsers: _intOrNull(u['verified']) ?? 0,
      newLast7d: _intOrNull(u['new_last_7d']) ?? 0,
      newLast30d: _intOrNull(u['new_last_30d']) ?? 0,
      curricula: _intOrNull(p['curricula']),
      subjects: _intOrNull(p['subjects']),
      notes: _intOrNull(p['notes']),
      publicNotes: _intOrNull(p['public_notes']),
      groups: _intOrNull(p['groups']),
    );
  }
}

class AdminUser {
  const AdminUser({
    required this.id,
    required this.email,
    required this.platformRole,
    required this.status,
    this.publicId = '',
    this.displayName,
    this.institution,
    this.emailVerified = false,
    this.createdAt,
  });

  final String id;
  final String email;
  final String publicId;
  final String? displayName;
  final String? institution;
  final String platformRole;
  final String status;
  final bool emailVerified;
  final DateTime? createdAt;

  bool get isAdmin => platformRole == 'admin';
  bool get isSuspended => status == 'suspended';
  String get label =>
      (displayName?.trim().isNotEmpty ?? false) ? displayName!.trim() : email;

  factory AdminUser.fromJson(Map<String, dynamic> json) => AdminUser(
    id: json['id']?.toString() ?? '',
    email: json['email']?.toString() ?? '',
    publicId: json['public_id']?.toString() ?? '',
    displayName: json['display_name']?.toString(),
    institution: json['institution']?.toString(),
    platformRole: json['platform_role']?.toString() ?? 'user',
    status: json['status']?.toString() ?? 'active',
    emailVerified: json['email_verified'] == true,
    createdAt: _dateOrNull(json['created_at']),
  );
}

class AdminUsersPage {
  const AdminUsersPage({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
  });

  final List<AdminUser> items;
  final int total;
  final int limit;
  final int offset;

  bool get hasMore => offset + items.length < total;
}

/// Apunte público o grupo, en forma común para la vista de recursos.
class AdminResource {
  const AdminResource({
    required this.id,
    required this.title,
    required this.ownerId,
    this.ownerEmail,
    this.ownerName,
    this.ownerStatus,
    this.metric = 0,
    this.createdAt,
  });

  final String id;
  final String title;
  final String ownerId;
  final String? ownerEmail;
  final String? ownerName;
  final String? ownerStatus;

  /// Likes (apuntes) o miembros (grupos).
  final int metric;
  final DateTime? createdAt;

  String get ownerLabel => ownerName ?? ownerEmail ?? ownerId;

  factory AdminResource.note(Map<String, dynamic> j) => AdminResource(
    id: j['id']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    ownerId: j['author_id']?.toString() ?? '',
    ownerEmail: j['author_email']?.toString(),
    ownerName: j['author_name']?.toString(),
    ownerStatus: j['author_status']?.toString(),
    metric: _intOrNull(j['likes_count']) ?? 0,
    createdAt: _dateOrNull(j['created_at']),
  );

  factory AdminResource.group(Map<String, dynamic> j) => AdminResource(
    id: j['id']?.toString() ?? '',
    title: j['name']?.toString() ?? '',
    ownerId: j['owner_id']?.toString() ?? '',
    ownerEmail: j['owner_email']?.toString(),
    ownerName: j['owner_name']?.toString(),
    metric: _intOrNull(j['members_count']) ?? 0,
    createdAt: _dateOrNull(j['created_at']),
  );
}

class AdminApi {
  AdminApi({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? authApiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  static const _timeout = Duration(seconds: 15);

  Map<String, String> _headers({bool json = false}) {
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      throw AdminApiException('No hay sesión.', code: 'no_session');
    }
    return {
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl$path',
    ).replace(queryParameters: (query?.isEmpty ?? true) ? null : query);
    final res = await AuthedHttp.run(() {
      final headers = _headers(json: body != null);
      final req = switch (method) {
        'PATCH' => _client.patch(uri, headers: headers, body: jsonEncode(body)),
        _ => _client.get(uri, headers: headers),
      };
      return req.timeout(_timeout);
    });
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final code = codigoDeError(res.bodyBytes) ?? codigoPorStatus(res.statusCode);
      throw AdminApiException(
        mensajeHumanoDe(res.statusCode, code),
        code: code,
        statusCode: res.statusCode,
      );
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  /// true si la cuenta actual es admin de plataforma (GET /auth/me, leído
  /// desde la BD). Cualquier fallo = false: el menú simplemente no muestra
  /// el panel.
  Future<bool> isPlatformAdmin() async {
    try {
      final body = await _send('GET', '/auth/me');
      return body is Map && body['platform_admin'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<AdminOverview> overview() async {
    final body = await _send('GET', '/admin/overview');
    return AdminOverview.fromJson((body as Map).cast<String, dynamic>());
  }

  Future<AdminUsersPage> listUsers({
    String query = '',
    String? role,
    String? status,
    int limit = 25,
    int offset = 0,
  }) async {
    final body = await _send(
      'GET',
      '/admin/users',
      query: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'role': ?role,
        'status': ?status,
        'limit': '$limit',
        'offset': '$offset',
      },
    );
    final map = (body as Map).cast<String, dynamic>();
    return AdminUsersPage(
      items: [
        for (final u in (map['items'] as List? ?? const []))
          AdminUser.fromJson((u as Map).cast<String, dynamic>()),
      ],
      total: _intOrNull(map['total']) ?? 0,
      limit: _intOrNull(map['limit']) ?? limit,
      offset: _intOrNull(map['offset']) ?? offset,
    );
  }

  /// Cambia rol (`user`|`admin`) y/o estado (`active`|`suspended`).
  Future<AdminUser> updateUser(
    String id, {
    String? platformRole,
    String? status,
  }) async {
    final body = await _send(
      'PATCH',
      '/admin/users/$id',
      body: {'platform_role': ?platformRole, 'status': ?status},
    );
    return AdminUser.fromJson((body as Map).cast<String, dynamic>());
  }

  Future<List<AdminResource>> listPublicNotes({String query = ''}) =>
      _listResources('/admin/resources/notes', query, AdminResource.note);

  Future<List<AdminResource>> listGroups({String query = ''}) =>
      _listResources('/admin/resources/groups', query, AdminResource.group);

  Future<List<AdminResource>> _listResources(
    String path,
    String query,
    AdminResource Function(Map<String, dynamic>) parse,
  ) async {
    final body = await _send(
      'GET',
      path,
      query: {if (query.trim().isNotEmpty) 'q': query.trim()},
    );
    return [
      for (final item in ((body as Map)['items'] as List? ?? const []))
        parse((item as Map).cast<String, dynamic>()),
    ];
  }

  void dispose() => _client.close();
}
