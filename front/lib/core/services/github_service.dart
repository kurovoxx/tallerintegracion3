import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/social_models.dart';
import 'api_config.dart';
import 'authed_client.dart';
import 'session_manager.dart';

// Cliente de la integración GitHub App del microservicio social.
// Contrato: back/social/internal/handler/http/github_handler.go y
// documentation/github_app_integration.md.

DateTime? _date(Object? raw) =>
    raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

String _str(Object? raw) => raw is String ? raw : '';

int _int(Object? raw) => raw is num ? raw.toInt() : 0;

/// Repositorio de GitHub (elegido o disponible en la instalación).
class GitHubRepo {
  const GitHubRepo({
    required this.id,
    required this.fullName,
    this.htmlUrl = '',
    this.description = '',
    this.isPrivate = false,
    this.defaultBranch = '',
  });

  factory GitHubRepo.fromJson(Map<String, dynamic> json) => GitHubRepo(
    id: _int(json['id']),
    fullName: _str(json['full_name']),
    htmlUrl: _str(json['html_url']),
    description: _str(json['description']),
    isPrivate: json['private'] == true,
    defaultBranch: _str(json['default_branch']),
  );

  final int id;
  final String fullName;
  final String htmlUrl;
  final String description;
  final bool isPrivate;
  final String defaultBranch;
}

/// Estado de la integración en un grupo (GET /groups/:id/github).
class GitHubStatus {
  const GitHubStatus({
    required this.configured,
    required this.connected,
    required this.isAdmin,
    this.repository,
  });

  factory GitHubStatus.fromJson(Map<String, dynamic> json) {
    final repo = json['repository'];
    return GitHubStatus(
      configured: json['configured'] == true,
      connected: json['connected'] == true,
      isAdmin: json['is_admin'] == true,
      repository: repo is Map
          ? GitHubRepo.fromJson(Map<String, dynamic>.from(repo))
          : null,
    );
  }

  final bool configured;
  final bool connected;
  final bool isAdmin;
  final GitHubRepo? repository;
}

class GitHubCommit {
  const GitHubCommit({
    required this.sha,
    required this.message,
    required this.author,
    this.date,
    this.htmlUrl = '',
  });

  factory GitHubCommit.fromJson(Map<String, dynamic> json) => GitHubCommit(
    sha: _str(json['sha']),
    message: _str(json['message']),
    author: _str(json['author']),
    date: _date(json['date']),
    htmlUrl: _str(json['html_url']),
  );

  final String sha;
  final String message;
  final String author;
  final DateTime? date;
  final String htmlUrl;

  String get shortSha => sha.length > 7 ? sha.substring(0, 7) : sha;

  /// Primera línea del mensaje (el resto es el cuerpo del commit).
  String get title => message.split('\n').first.trim();
}

class GitHubIssue {
  const GitHubIssue({
    required this.number,
    required this.title,
    required this.state,
    this.author = '',
    this.comments = 0,
    this.labels = const [],
    this.htmlUrl = '',
    this.createdAt,
  });

  factory GitHubIssue.fromJson(Map<String, dynamic> json) => GitHubIssue(
    number: _int(json['number']),
    title: _str(json['title']),
    state: _str(json['state']),
    author: _str(json['author']),
    comments: _int(json['comments']),
    labels: (json['labels'] is List)
        ? (json['labels'] as List).whereType<String>().toList()
        : const [],
    htmlUrl: _str(json['html_url']),
    createdAt: _date(json['created_at']),
  );

  final int number;
  final String title;
  final String state;
  final String author;
  final int comments;
  final List<String> labels;
  final String htmlUrl;
  final DateTime? createdAt;
}

class GitHubPullRequest {
  const GitHubPullRequest({
    required this.number,
    required this.title,
    required this.state,
    this.author = '',
    this.draft = false,
    this.merged = false,
    this.htmlUrl = '',
    this.createdAt,
  });

  factory GitHubPullRequest.fromJson(Map<String, dynamic> json) =>
      GitHubPullRequest(
        number: _int(json['number']),
        title: _str(json['title']),
        state: _str(json['state']),
        author: _str(json['author']),
        draft: json['draft'] == true,
        merged: json['merged'] == true,
        htmlUrl: _str(json['html_url']),
        createdAt: _date(json['created_at']),
      );

  final int number;
  final String title;
  final String state;
  final String author;
  final bool draft;
  final bool merged;
  final String htmlUrl;
  final DateTime? createdAt;
}

/// Evento recibido por webhook (push, issue, pull request) ya resumido.
class GitHubActivity {
  const GitHubActivity({
    required this.eventType,
    required this.title,
    this.actor = '',
    this.url = '',
    this.createdAt,
  });

  factory GitHubActivity.fromJson(Map<String, dynamic> json) => GitHubActivity(
    eventType: _str(json['event_type']),
    title: _str(json['title']),
    actor: _str(json['actor']),
    url: _str(json['url']),
    createdAt: _date(json['created_at']),
  );

  final String eventType;
  final String title;
  final String actor;
  final String url;
  final DateTime? createdAt;
}

class GitHubService {
  GitHubService({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? socialApiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  void dispose() => _client.close();

  Map<String, String> _headers({bool json = false}) {
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      throw SocialApiException(
        'No hay sesión. Inicia sesión para ver GitHub.',
        code: 'no_session',
      );
    }
    return <String, String>{
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  /// Mensajes en español para los códigos del backend.
  static String messageFor(String? code, int status) {
    switch (code) {
      case 'github_not_configured':
        return 'La integración con GitHub no está configurada en el servidor.';
      case 'github_not_connected':
        return 'Este grupo todavía no tiene un repositorio de GitHub conectado.';
      case 'github_repo_not_selected':
        return 'Falta elegir el repositorio del grupo.';
      case 'github_repo_not_allowed':
        return 'La GitHub App no tiene acceso a ese repositorio.';
      case 'github_upstream':
        return 'GitHub rechazó la solicitud o no respondió. Revisa los '
            'permisos de la App e inténtalo de nuevo.';
      case 'invalid_issue':
        return 'El título es obligatorio (máx. 256 caracteres).';
      case 'forbidden':
        return 'No tienes permisos para esta acción en el grupo.';
    }
    if (status == 401) return 'Tu sesión expiró. Vuelve a iniciar sesión.';
    return 'Error de GitHub (HTTP $status).';
  }

  SocialApiException _error(http.Response res) {
    String? code;
    try {
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      if (body is Map && body['code'] is String) code = body['code'] as String;
    } catch (_) {}
    return SocialApiException(
      messageFor(code, res.statusCode),
      statusCode: res.statusCode,
      code: code,
    );
  }

  Uri _uri(String groupId, [String suffix = '', Map<String, String>? query]) {
    final id = groupId.trim();
    if (id.isEmpty) {
      throw SocialApiException('groupId vacío.', code: 'invalid_group_id');
    }
    return Uri.parse(
      '$_baseUrl/groups/${Uri.encodeComponent(id)}/github$suffix',
    ).replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _send(
    Future<http.Response> Function() request, {
    Set<int> ok = const {200},
  }) async {
    final res = await AuthedHttp.run(
      () => request().timeout(const Duration(seconds: 20)),
    );
    if (!ok.contains(res.statusCode)) throw _error(res);
    if (res.bodyBytes.isEmpty) return const {};
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    return body is Map ? Map<String, dynamic>.from(body) : const {};
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> body, String key) {
    final raw = body[key];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  Future<GitHubStatus> getStatus(String groupId) async {
    final body = await _send(
      () => _client.get(_uri(groupId), headers: _headers()),
    );
    return GitHubStatus.fromJson(body);
  }

  /// Solo admin: devuelve la URL de instalación de la GitHub App.
  Future<String> startInstall(String groupId) async {
    final body = await _send(
      () => _client.post(_uri(groupId, '/install'), headers: _headers()),
    );
    final url = _str(body['install_url']);
    if (url.isEmpty) {
      throw SocialApiException(
        'El servidor no devolvió la URL de instalación.',
        code: 'invalid_response',
      );
    }
    return url;
  }

  Future<List<GitHubRepo>> listRepositories(String groupId) async {
    final body = await _send(
      () => _client.get(_uri(groupId, '/repositories'), headers: _headers()),
    );
    return _list(body, 'repositories').map(GitHubRepo.fromJson).toList();
  }

  Future<GitHubRepo> selectRepository(String groupId, String fullName) async {
    final body = await _send(
      () => _client.put(
        _uri(groupId, '/repository'),
        headers: _headers(json: true),
        body: jsonEncode({'full_name': fullName}),
      ),
    );
    final repo = body['repository'];
    return GitHubRepo.fromJson(
      repo is Map ? Map<String, dynamic>.from(repo) : const {},
    );
  }

  Future<void> disconnect(String groupId) async {
    await _send(
      () => _client.delete(_uri(groupId), headers: _headers()),
      ok: const {204},
    );
  }

  Future<List<GitHubCommit>> listCommits(
    String groupId, {
    int limit = 20,
  }) async {
    final body = await _send(
      () => _client.get(
        _uri(groupId, '/commits', {'limit': '$limit'}),
        headers: _headers(),
      ),
    );
    return _list(body, 'commits').map(GitHubCommit.fromJson).toList();
  }

  Future<List<GitHubIssue>> listIssues(
    String groupId, {
    String state = 'open',
  }) async {
    final body = await _send(
      () => _client.get(
        _uri(groupId, '/issues', {'state': state}),
        headers: _headers(),
      ),
    );
    return _list(body, 'issues').map(GitHubIssue.fromJson).toList();
  }

  Future<List<GitHubPullRequest>> listPullRequests(
    String groupId, {
    String state = 'open',
  }) async {
    final body = await _send(
      () => _client.get(
        _uri(groupId, '/pulls', {'state': state}),
        headers: _headers(),
      ),
    );
    return _list(
      body,
      'pull_requests',
    ).map(GitHubPullRequest.fromJson).toList();
  }

  Future<GitHubIssue> createIssue(
    String groupId, {
    required String title,
    String body = '',
  }) async {
    final res = await _send(
      () => _client.post(
        _uri(groupId, '/issues'),
        headers: _headers(json: true),
        body: jsonEncode({'title': title.trim(), 'body': body.trim()}),
      ),
      ok: const {201},
    );
    final issue = res['issue'];
    return GitHubIssue.fromJson(
      issue is Map ? Map<String, dynamic>.from(issue) : const {},
    );
  }

  Future<List<GitHubActivity>> listActivity(String groupId) async {
    final body = await _send(
      () => _client.get(_uri(groupId, '/events'), headers: _headers()),
    );
    return _list(body, 'events').map(GitHubActivity.fromJson).toList();
  }
}
