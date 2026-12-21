import 'dart:convert';
import 'package:http/http.dart' as http;

import 'api_config.dart';

class AuthService {
  AuthService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  // Backend Gin - auth-service
  // Docker: auth en 8085:8080 (host 8081 reservado para callback OAuth local de Drive) -> http://localhost:8085
  // Host directo (go run): PORT=8082 -> http://localhost:8082
  // Rutas reales: POST /auth/register y POST /auth/login (sin /api)
  // Ver back/auth/cmd/server/main.go:73 y agentApiContract.md:22 y docker-compose.yml:28
  static String get baseUrl => authApiBaseUrl;
  static const String loginPath = '/auth/login';
  static const String registerPath = '/auth/register';
  static const String refreshPath = '/auth/refresh';
  static const String logoutPath = '/auth/logout';

  /// Código de error que devuelve POST /auth/login (403) cuando la cuenta
  /// todavía no confirmó su correo (EMAIL_VERIFICATION_REQUIRED=true).
  static const String emailNotVerifiedCode = 'email_not_verified';

  Future<LoginResult> forgotPassword(String email) => _passwordRecovery(
    '/auth/forgot-password',
    {'email': email.trim().toLowerCase()},
  );

  /// POST /auth/send-verification-email {email}: solicita o reenvía el correo
  /// de confirmación. El 200 es genérico (no confirma que la cuenta exista ni
  /// que el correo se haya entregado); 503 `mail_unavailable` si Auth no
  /// tiene SMTP configurado.
  Future<LoginResult> sendVerificationEmail(String email) => _passwordRecovery(
    '/auth/send-verification-email',
    {'email': email.trim().toLowerCase()},
  );

  /// POST /auth/verify-email {token}: canjea el código del correo.
  Future<VerifyEmailResult> verifyEmail(String token) async {
    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl/auth/verify-email'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'token': token.trim()}),
          )
          .timeout(const Duration(seconds: 20));
      final decoded = jsonDecode(response.body);
      final body = decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{};
      if (response.statusCode == 200) {
        return body['status'] == 'already_verified'
            ? const VerifyEmailResult(VerifyEmailOutcome.alreadyVerified)
            : const VerifyEmailResult(VerifyEmailOutcome.verified);
      }
      if (response.statusCode == 400) {
        // invalid_verification_token agrupa inválido, expirado y reemplazado
        // por un reenvío; bad_request = código vacío.
        return const VerifyEmailResult(VerifyEmailOutcome.invalid);
      }
      return VerifyEmailResult(
        VerifyEmailOutcome.failed,
        message: _extractErrorMessage(body, response.statusCode),
      );
    } catch (_) {
      return const VerifyEmailResult(
        VerifyEmailOutcome.failed,
        message:
            'No se pudo completar la solicitud. Revisa tu conexión e inténtalo de nuevo.',
      );
    }
  }

  Future<LoginResult> resetPassword({
    required String email,
    required String code,
    required String password,
  }) => _passwordRecovery('/auth/reset-password', {
    'email': email.trim().toLowerCase(),
    'code': code.trim(),
    'password': password,
  });

  Future<LoginResult> _passwordRecovery(
    String path,
    Map<String, String> payload,
  ) async {
    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl$path'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return LoginResult.success(body);
      return LoginResult.failure(
        _extractErrorMessage(body, response.statusCode),
      );
    } catch (_) {
      return LoginResult.failure(
        'No se pudo completar la solicitud. Revisa tu conexión e inténtalo de nuevo.',
      );
    }
  }

  /// POST /auth/refresh {refresh_token} -> 200 {access_token, refresh_token?, expires_in?}.
  /// El backend rota el refresh: si devuelve uno nuevo debe guardarse.
  /// Nunca lanza: toda falla se reporta como RefreshResult.failure.
  Future<RefreshResult> refresh(String refreshToken) async {
    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl$refreshPath'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'refresh_token': refreshToken}),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 401) {
        // /auth/refresh devuelve 401 solo si el refresh fue rechazado,
        // revocado o vencido según el contrato vigente de Auth.
        return RefreshResult.failure(
          'Sesión inválida.',
          kind: RefreshFailureKind.rejected,
        );
      }
      if (response.statusCode == 200 && response.body.isNotEmpty) {
        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) {
          return RefreshResult.failure('Respuesta de refresh inválida.');
        }
        final body = decoded;
        final access = body['access_token'] as String?;
        final rotatedRefresh = body['refresh_token'] as String?;
        if (access != null &&
            access.isNotEmpty &&
            rotatedRefresh != null &&
            rotatedRefresh.isNotEmpty) {
          return RefreshResult.success(
            accessToken: access,
            refreshToken: rotatedRefresh,
          );
        }
      }
      return RefreshResult.failure('Sesión inválida.');
    } catch (_) {
      return RefreshResult.failure('Sesión inválida.');
    }
  }

  /// POST /auth/logout {refresh_token} — best-effort, nunca lanza.
  Future<void> logout(String? refreshToken) async {
    if (refreshToken == null || refreshToken.isEmpty) return;
    try {
      await _client
          .post(
            Uri.parse('$baseUrl$logoutPath'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'refresh_token': refreshToken}),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  Future<LoginResult> login({
    required String email,
    required String password,
  }) async {
    final payload = <String, String>{
      'email': email.trim(),
      'password': password,
    };

    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl$loginPath'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));

      final Map<String, dynamic> responseBody;
      if (response.body.isEmpty) {
        responseBody = <String, dynamic>{};
      } else {
        responseBody = jsonDecode(response.body) as Map<String, dynamic>;
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return LoginResult.success(responseBody);
      }

      return LoginResult.failure(
        _extractErrorMessage(responseBody, response.statusCode),
        errorCode: _extractErrorCode(responseBody),
      );
    } on FormatException {
      return LoginResult.failure('La API respondió con un JSON inválido.');
    } on Exception {
      return LoginResult.failure(
        'No se pudo conectar con el servidor. Revisa la URL ($baseUrl), el puerto y que Gin esté ejecutándose.',
      );
    } catch (_) {
      return LoginResult.failure(
        'No se pudo conectar con el servidor. Revisa la URL configurada, el puerto y que el servicio esté disponible.',
      );
    }
  }

  Future<RegisterResult> register({
    required String email,
    required String password,
    required String displayName,
    String role = 'student',
    String? institution,
    String? career,
    String? photoUrl,
    String? phone,
    String? description,
    String? visibility,
  }) async {
    final payload = <String, dynamic>{
      'email': email.trim().toLowerCase(),
      'password': password,
      'role': role,
      'display_name': displayName.trim(),
      if (institution != null && institution.trim().isNotEmpty)
        'institution': institution.trim(),
      if (career != null && career.trim().isNotEmpty) 'career': career.trim(),
      if (photoUrl != null && photoUrl.trim().isNotEmpty)
        'photo_url': photoUrl.trim(),
      if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
      if (description != null && description.trim().isNotEmpty)
        'description': description.trim(),
      if (visibility != null) 'visibility': visibility,
    };

    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl$registerPath'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));

      final Map<String, dynamic> responseBody;
      if (response.body.isEmpty) {
        responseBody = <String, dynamic>{};
      } else {
        responseBody = jsonDecode(response.body) as Map<String, dynamic>;
      }

      if (response.statusCode == 201) {
        return RegisterResult.success(responseBody);
      }

      return RegisterResult.failure(
        _extractErrorMessage(responseBody, response.statusCode),
      );
    } on FormatException {
      return RegisterResult.failure('La API respondió con un JSON inválido.');
    } on Exception {
      return RegisterResult.failure(
        'No se pudo conectar con el servidor. Revisa la URL ($baseUrl), el puerto y que Gin esté ejecutándose.',
      );
    } catch (_) {
      return RegisterResult.failure(
        'No se pudo conectar con el servidor. Revisa la URL configurada, el puerto y que el servicio esté disponible.',
      );
    }
  }

  String _extractErrorMessage(Map<String, dynamic> body, int statusCode) {
    // Contrato: { "error": { "code": "string", "message": "string" } }
    if (body.containsKey('error')) {
      final err = body['error'];
      if (err is Map) {
        final msg = err['message'];
        final code = err['code'];
        if (msg is String && msg.isNotEmpty) {
          // Mapear códigos a mensajes más amigables si hace falta
          switch (code) {
            case 'email_taken':
              return 'Ese correo ya está registrado.';
            case 'invalid_email':
              return 'Formato de correo inválido.';
            case 'weak_password':
              return 'Contraseña débil: mínimo 8 caracteres, al menos una letra y un dígito, sin espacios.';
            case 'invalid_role':
              return 'Rol inválido (debe ser student o teacher).';
            case 'invalid_display_name':
              return 'Nombre inválido (1-255 caracteres).';
            case 'invalid_visibility':
              return 'Visibilidad inválida.';
            case 'invalid_credentials':
              return 'Credenciales inválidas.';
            case emailNotVerifiedCode:
              return 'Debes confirmar tu correo antes de iniciar sesión.';
            default:
              return msg;
          }
        }
        if (code is String && code.isNotEmpty) return code;
      }
      if (err is String && err.isNotEmpty) return err;
    }
    // Fallback genérico por status
    if (statusCode == 409) return 'Conflicto: recurso ya existe.';
    if (statusCode == 401) return 'No autorizado.';
    if (statusCode == 400) return 'Datos inválidos.';
    return 'No fue posible completar la solicitud. Código HTTP: $statusCode';
  }

  /// `error.code` del contrato `{ "error": { "code", "message" } }`, o null.
  String? _extractErrorCode(Map<String, dynamic> body) {
    final err = body['error'];
    if (err is Map) {
      final code = err['code'];
      if (code is String && code.isNotEmpty) return code;
    }
    return null;
  }

  void dispose() {
    _client.close();
  }
}

/// Resultado login
class LoginResult {
  const LoginResult._({
    required this.success,
    this.data,
    this.message,
    this.errorCode,
  });

  final bool success;
  final Map<String, dynamic>? data;
  final String? message;

  /// `error.code` del backend cuando lo hay (p. ej. `email_not_verified`).
  final String? errorCode;

  factory LoginResult.success(Map<String, dynamic> data) {
    return LoginResult._(success: true, data: data);
  }

  factory LoginResult.failure(String message, {String? errorCode}) {
    return LoginResult._(
      success: false,
      message: message,
      errorCode: errorCode,
    );
  }
}

/// Resultado de POST /auth/verify-email.
enum VerifyEmailOutcome {
  /// 200 `verified`: la cuenta quedó confirmada ahora.
  verified,

  /// 200 `already_verified`: ya estaba confirmada.
  alreadyVerified,

  /// 400: código inválido, expirado o reemplazado por uno más reciente.
  invalid,

  /// Error de red o del servidor; [VerifyEmailResult.message] lo describe.
  failed,
}

class VerifyEmailResult {
  const VerifyEmailResult(this.outcome, {this.message});

  final VerifyEmailOutcome outcome;
  final String? message;

  bool get confirmed =>
      outcome == VerifyEmailOutcome.verified ||
      outcome == VerifyEmailOutcome.alreadyVerified;
}

/// Resultado refresh
class RefreshResult {
  const RefreshResult._({
    required this.success,
    required this.failureKind,
    this.accessToken,
    this.refreshToken,
  });

  final bool success;
  final RefreshFailureKind failureKind;
  final String? accessToken;
  final String? refreshToken;

  factory RefreshResult.success({
    required String accessToken,
    String? refreshToken,
  }) {
    return RefreshResult._(
      success: true,
      failureKind: RefreshFailureKind.none,
      accessToken: accessToken,
      refreshToken: refreshToken,
    );
  }

  factory RefreshResult.failure(
    String message, {
    RefreshFailureKind kind = RefreshFailureKind.transient,
  }) {
    return RefreshResult._(success: false, failureKind: kind);
  }
}

enum RefreshFailureKind { none, transient, rejected }

/// Resultado registro
class RegisterResult {
  const RegisterResult._({required this.success, this.data, this.message});

  final bool success;
  final Map<String, dynamic>? data;
  final String? message;

  factory RegisterResult.success(Map<String, dynamic> data) {
    return RegisterResult._(success: true, data: data);
  }

  factory RegisterResult.failure(String message) {
    return RegisterResult._(success: false, message: message);
  }
}
