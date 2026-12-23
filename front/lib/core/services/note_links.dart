final RegExp _strictUuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

final RegExp _noteRoutePattern = RegExp(r'^/notes/([^/]+)/?$');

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
