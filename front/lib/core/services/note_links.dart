import 'package:flutter/foundation.dart' show kIsWeb;

import 'api_config.dart';

final RegExp _strictUuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

final RegExp _noteRoutePattern = RegExp(r'^/notes/([^/]+)/?$');

/// Origen público del frontend para enlaces compartibles.
///
/// En web se usa el origen actual (respeta dominio propio y despliegues
/// locales); en apps nativas no hay origen de página, así que apunta a Pillán.
String appLinkOrigin({bool isWeb = kIsWeb, String? webOrigin}) =>
    isWeb ? (webOrigin ?? Uri.base.origin) : pillanOrigin;

/// Construye el enlace visible/copiable de un apunte: `<origen>/notes/<uuid>`.
///
/// El visor por ID acepta este formato mediante `extractNoteId`, por lo que no
/// requiere rutas nuevas ni almacenamiento adicional.
String buildNoteLink(
  String noteId, {
  String? origin,
  bool isWeb = kIsWeb,
  String? webOrigin,
}) {
  final id = noteId.trim().toLowerCase();
  if (!_strictUuidPattern.hasMatch(id)) {
    throw ArgumentError.value(noteId, 'noteId', 'UUID de apunte inválido');
  }
  var base = (origin ?? appLinkOrigin(isWeb: isWeb, webOrigin: webOrigin))
      .trim();
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  return '$base/notes/$id';
}

/// Resuelve el enlace visible/copiable de un apunte priorizando la URL que
/// envía el backend (`link_url`, generada con el origen público configurado)
/// solo si es http/https y apunta exactamente a `/notes/<uuid>` del mismo ID.
/// Si falta o no es válida, cae al fallback local de [buildNoteLink].
String resolveNoteLink(
  String noteId, {
  String? serverUrl,
  String? origin,
  bool isWeb = kIsWeb,
  String? webOrigin,
}) {
  final id = noteId.trim().toLowerCase();
  if (!_strictUuidPattern.hasMatch(id)) {
    throw ArgumentError.value(noteId, 'noteId', 'UUID de apunte inválido');
  }
  final candidate = serverUrl?.trim() ?? '';
  if (candidate.isNotEmpty) {
    final uri = Uri.tryParse(candidate);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        _noteIdFromRoute(uri.path) == id) {
      return buildNoteLink(id, origin: uri.origin);
    }
  }
  return buildNoteLink(
    id,
    origin: origin,
    isWeb: isWeb,
    webOrigin: webOrigin,
  );
}

/// Extrae el ID de un deep link `/notes/<uuid>` (pathname o hash `#/notes/<uuid>`).
///
/// Solo acepta esa ruta exacta: no basta con que el UUID aparezca en cualquier
/// parte de la URL. Devuelve el UUID en minúsculas o null si la ruta no aplica.
String? extractDeepLinkedNoteId(Uri uri) {
  final fromPath = _noteIdFromRoute(uri.path);
  if (fromPath != null) return fromPath;
  final fragment = uri.fragment;
  if (fragment.isEmpty || !fragment.startsWith('/')) return null;
  final Uri hashUri;
  try {
    hashUri = Uri.parse(fragment);
  } catch (_) {
    return null;
  }
  return _noteIdFromRoute(hashUri.path);
}

String? _noteIdFromRoute(String path) {
  final match = _noteRoutePattern.firstMatch(path);
  if (match == null) return null;
  final candidate = match.group(1)!;
  if (!_strictUuidPattern.hasMatch(candidate)) return null;
  return candidate.toLowerCase();
}
