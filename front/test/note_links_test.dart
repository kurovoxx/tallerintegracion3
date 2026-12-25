import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/services/note_links.dart';

const _id = '11111111-1111-4111-8111-111111111111';

void main() {
  group('extractDeepLinkedNoteId', () {
    test('acepta pathname /notes/<uuid> con query o barra final', () {
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://ti3-brojas.dev.censei.cl/notes/$_id'),
        ),
        _id,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/notes/${_id.toUpperCase()}?x=1'),
        ),
        _id,
      );
      expect(
        extractDeepLinkedNoteId(Uri.parse('https://sigma.test/notes/$_id/')),
        _id,
      );
    });

    test('acepta hash #/notes/<uuid>', () {
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/#/notes/$_id'),
        ),
        _id,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/#/notes/$_id?from=chat'),
        ),
        _id,
      );
    });

    test('rechaza rutas distintas o UUID embebidos fuera de /notes/', () {
      expect(extractDeepLinkedNoteId(Uri.parse('https://sigma.test/')), null);
      expect(
        extractDeepLinkedNoteId(Uri.parse('https://sigma.test/notes/not-uuid')),
        null,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/notes/$_id/edit'),
        ),
        null,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/groups/g1/notes/$_id'),
        ),
        null,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/?next=/notes/$_id'),
        ),
        null,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/notes?id=$_id'),
        ),
        null,
      );
      expect(
        extractDeepLinkedNoteId(Uri.parse('https://sigma.test/#/notes/bad')),
        null,
      );
      expect(
        extractDeepLinkedNoteId(
          Uri.parse('https://sigma.test/#foo=/notes/$_id'),
        ),
        null,
      );
    });
  });
}
