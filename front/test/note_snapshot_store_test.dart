import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/storage/note_snapshot_store_base.dart';

void main() {
  test('nombre canónico: UUID + extensión original en minúsculas', () {
    expect(
      snapshotAttachmentFileName(
        'abcdefab-1234-4234-8234-123456789abc',
        'Foto.JPG',
        'image/jpeg',
      ),
      'abcdefab-1234-4234-8234-123456789abc.jpg',
    );
  });

  test('sin extensión en el nombre usa el mime', () {
    expect(
      snapshotAttachmentFileName('id', 'adjunto', 'application/pdf'),
      'id.pdf',
    );
    expect(snapshotAttachmentFileName('id', 'adjunto', 'image/png'), 'id.png');
  });

  test('sanea placeholders locales para que no rompan la ruta', () {
    final name = snapshotAttachmentFileName(
      'attachment-pending://temporal',
      'temporal.pdf',
      'application/pdf',
    );
    expect(name, isNot(contains('/')));
    expect(name, isNot(contains(':')));
    expect(name, endsWith('.pdf'));
  });
}
