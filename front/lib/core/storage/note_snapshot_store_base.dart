import 'dart:typed_data';

/// Copia local de los apuntes de Drive: `.md` por nota y binarios por UUID.
///
/// El almacenamiento es opcional: en Web o en pruebas sin filesystem las
/// implementaciones devuelven null y el repositorio conserva los bytes en
/// SQLite como fallback.
abstract class NoteSnapshotStore {
  Future<String?> writeNote({
    required String ownerId,
    required String noteId,
    required String content,
  });

  Future<String?> writeAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
    required Uint8List bytes,
  });

  Future<Uint8List?> readAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  });

  Future<bool> deleteAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  });

  Future<bool> deleteNote({required String ownerId, required String noteId});

  Future<String?> writeManifest({
    required String ownerId,
    required Map<String, dynamic> manifest,
  });

  Future<void> clearOwner({required String ownerId});
}

/// Nombre canónico del binario cacheado: `<attachmentId><extensión>`.
/// Así el archivo del disco queda ligado al UUID que referencia el Markdown
/// sin depender del nombre original ni de colisiones.
String snapshotAttachmentFileName(
  String attachmentId,
  String fileName,
  String mime,
) {
  final safe = attachmentId.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final safeId = safe.isEmpty ? 'attachment' : safe;
  final lower = fileName.toLowerCase();
  final extension = RegExp(r'\.[a-z0-9]{2,5}$').firstMatch(lower)?.group(0);
  if (extension != null && extension.isNotEmpty) {
    return '$safeId$extension';
  }
  final resolved = mime.toLowerCase();
  if (resolved == 'application/pdf') return '$safeId.pdf';
  if (resolved == 'image/png') return '$safeId.png';
  if (resolved == 'image/jpeg') return '$safeId.jpg';
  if (resolved == 'image/gif') return '$safeId.gif';
  if (resolved == 'image/webp') return '$safeId.webp';
  return safeId;
}

/// Implementación usada en Web o plataformas sin filesystem.
/// El repositorio cae a los bytes persistidos en SQLite.
class NoopNoteSnapshotStore implements NoteSnapshotStore {
  const NoopNoteSnapshotStore();

  @override
  Future<String?> writeNote({
    required String ownerId,
    required String noteId,
    required String content,
  }) async => null;

  @override
  Future<String?> writeAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
    required Uint8List bytes,
  }) async => null;

  @override
  Future<Uint8List?> readAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  }) async => null;

  @override
  Future<bool> deleteAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  }) async => false;

  @override
  Future<bool> deleteNote({
    required String ownerId,
    required String noteId,
  }) async => false;

  @override
  Future<String?> writeManifest({
    required String ownerId,
    required Map<String, dynamic> manifest,
  }) async => null;

  @override
  Future<void> clearOwner({required String ownerId}) async {}
}
