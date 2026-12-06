import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'note_snapshot_store_base.dart';

NoteSnapshotStore createNoteSnapshotStore() => const _IoNoteSnapshotStore();

class _IoNoteSnapshotStore implements NoteSnapshotStore {
  const _IoNoteSnapshotStore();

  static const _rootName = 'sigma_academy_snapshots';

  bool get _disabled => Platform.environment['FLUTTER_TEST'] == 'true';

  String _safeSegment(String value) {
    final safe = value.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return safe.isEmpty ? 'unknown' : safe;
  }

  Future<Directory?> _ownerRoot(String ownerId) async {
    if (_disabled) return null;
    try {
      final base = await getApplicationSupportDirectory();
      if (base.path.isEmpty) return null;
      return Directory(
        '${base.path}${Platform.pathSeparator}$_rootName'
        '${Platform.pathSeparator}${_safeSegment(ownerId)}',
      );
    } catch (_) {
      return null;
    }
  }

  Future<File?> _noteFile(String ownerId, String noteId) async {
    final root = await _ownerRoot(ownerId);
    if (root == null) return null;
    return File(
      '${root.path}${Platform.pathSeparator}notes'
      '${Platform.pathSeparator}${_safeSegment(noteId)}.md',
    );
  }

  Future<File?> _attachmentFile(
    String ownerId,
    String attachmentId,
    String fileName,
    String mime,
  ) async {
    final root = await _ownerRoot(ownerId);
    if (root == null) return null;
    return File(
      '${root.path}${Platform.pathSeparator}attachments'
      '${Platform.pathSeparator}'
      '${snapshotAttachmentFileName(attachmentId, fileName, mime)}',
    );
  }

  Future<void> _writeAtomic(File file, List<int> bytes) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    if (await file.exists()) await file.delete();
    await temp.rename(file.path);
  }

  @override
  Future<String?> writeNote({
    required String ownerId,
    required String noteId,
    required String content,
  }) async {
    try {
      final file = await _noteFile(ownerId, noteId);
      if (file == null) return null;
      await _writeAtomic(file, utf8.encode(content));
      return 'notes/${_safeSegment(noteId)}.md';
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> writeAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
    required Uint8List bytes,
  }) async {
    try {
      final file = await _attachmentFile(ownerId, attachmentId, fileName, mime);
      if (file == null) return null;
      await _writeAtomic(file, bytes);
      return 'attachments/${file.uri.pathSegments.last}';
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  }) async {
    try {
      final file = await _attachmentFile(ownerId, attachmentId, fileName, mime);
      if (file == null || !await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> deleteAttachment({
    required String ownerId,
    required String attachmentId,
    required String fileName,
    required String mime,
  }) async {
    try {
      final file = await _attachmentFile(ownerId, attachmentId, fileName, mime);
      if (file == null || !await file.exists()) return false;
      await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> deleteNote({
    required String ownerId,
    required String noteId,
  }) async {
    try {
      final file = await _noteFile(ownerId, noteId);
      if (file == null || !await file.exists()) return false;
      await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> writeManifest({
    required String ownerId,
    required Map<String, dynamic> manifest,
  }) async {
    try {
      final root = await _ownerRoot(ownerId);
      if (root == null) return null;
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await _writeAtomic(
        file,
        utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
      );
      return 'manifest.json';
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clearOwner({required String ownerId}) async {
    try {
      final root = await _ownerRoot(ownerId);
      if (root != null && await root.exists()) {
        await root.delete(recursive: true);
      }
    } catch (_) {
      // La limpieza es best-effort: nunca debe bloquear el logout.
    }
  }
}
