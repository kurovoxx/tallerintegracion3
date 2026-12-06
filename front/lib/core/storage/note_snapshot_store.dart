import 'note_snapshot_store_base.dart';
import 'note_snapshot_store_stub.dart'
    if (dart.library.io) 'note_snapshot_store_io.dart'
    if (dart.library.html) 'note_snapshot_store_web.dart'
    as impl;

export 'note_snapshot_store_base.dart';

NoteSnapshotStore createNoteSnapshotStore() => impl.createNoteSnapshotStore();
