import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/services/note_links.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';

const _id = '11111111-1111-4111-8111-111111111111';

void main() {
  group('buildNoteLink', () {
    test('construye <origen>/notes/<uuid> y normaliza el ID', () {
      expect(
        buildNoteLink(_id.toUpperCase(), origin: 'https://sigma.test/'),
        'https://sigma.test/notes/$_id',
      );
    });

    test('en nativo usa Pillán y en web el origen actual o inyectado', () {
      expect(
        buildNoteLink(_id, isWeb: false),
        'https://ti3-brojas.dev.censei.cl/notes/$_id',
      );
      expect(
        buildNoteLink(
          _id,
          isWeb: true,
          webOrigin: 'https://app.local:8086',
        ),
        'https://app.local:8086/notes/$_id',
      );
    });

    test('rechaza IDs que no son UUID', () {
      expect(() => buildNoteLink('no-es-uuid'), throwsArgumentError);
      expect(() => buildNoteLink(''), throwsArgumentError);
    });

    test('el enlace generado es reconocido por el visor por ID', () {
      final link = buildNoteLink(_id, origin: 'https://sigma.test');
      expect(extractNoteId(link), _id);
    });
  });

  group('resolveNoteLink', () {
    test('prefiere link_url válido del backend y normaliza el UUID', () {
      expect(
        resolveNoteLink(
          _id,
          serverUrl: 'https://sigma.test/notes/${_id.toUpperCase()}/',
          origin: 'https://fallback.test',
        ),
        'https://sigma.test/notes/$_id',
      );
    });

    test('ignora link_url inválido, ajeno o de otro apunte y usa fallback', () {
      for (final bad in <String?>[
        null,
        '',
        'no-es-url',
        'javascript:alert(1)',
        'ftp://sigma.test/notes/$_id',
        'https://user:pass@sigma.test/notes/$_id',
        'https://sigma.test/notes/$_id?x=1',
        'https://sigma.test/notes/$_id#frag',
        'https://sigma.test/otra/$_id',
        'https://sigma.test/notes/22222222-2222-4222-8222-222222222222',
        'https://sigma.test/notes/no-uuid',
      ]) {
        expect(
          resolveNoteLink(
            _id,
            serverUrl: bad,
            origin: 'https://fallback.test/',
          ),
          'https://fallback.test/notes/$_id',
          reason: 'serverUrl=$bad',
        );
      }
    });

    test('fallback respeta webOrigin en web y Pillán en nativo', () {
      expect(
        resolveNoteLink(
          _id,
          serverUrl: 'malformada',
          isWeb: true,
          webOrigin: 'https://app.local:8086',
        ),
        'https://app.local:8086/notes/$_id',
      );
      expect(
        resolveNoteLink(_id, serverUrl: null, isWeb: false),
        'https://ti3-brojas.dev.censei.cl/notes/$_id',
      );
    });

    test('rechaza IDs que no son UUID', () {
      expect(() => resolveNoteLink('no-es-uuid'), throwsArgumentError);
    });
  });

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
