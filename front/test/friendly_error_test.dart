// Catálogo de mensajes de error (tarea: mensajes interpretables para el
// usuario). Regla: la vista nunca muestra statusCode, code, nombres de
// excepción ni hosts internos; el código sigue disponible para la lógica.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/models/profile_models.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/friendly_error.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';

List<int> _json(Map<String, dynamic> body) => utf8.encode(jsonEncode(body));

void main() {
  group('mensajeHumano: causa por status', () {
    final casos = <int, String>{
      400: kErrorDatosInvalidos,
      401: kErrorSesionVencida,
      402: kErrorGenerico,
      403: kErrorSinPermiso,
      404: kErrorNoEncontrado,
      409: kErrorYaRegistrado,
      410: kErrorNoDisponible,
      422: kErrorDatosInvalidos,
      429: kErrorDemasiadosIntentos,
      500: kErrorServidor,
      502: kErrorServicioNoDisponible,
      503: kErrorServicioNoDisponible,
      504: kErrorServicioNoDisponible,
      0: kErrorSinConexion,
      -1: kErrorSinConexion,
      418: kErrorGenerico,
    };

    casos.forEach((status, esperado) {
      test('status $status -> "$esperado"', () {
        final error = SocialApiException(
          '[algo:$status] texto técnico',
          statusCode: status,
        );
        expect(mensajeHumano(error), esperado);
      });
    });
  });

  group('mensajeHumano: causa por código de negocio', () {
    final casos = <String, String>{
      'note_deleted': kErrorApunteEliminado,
      'note_unavailable': kErrorApunteSinContenido,
      'already_shared': kErrorApunteYaCompartido,
      'already_saved': kErrorApunteYaGuardado,
      'already_liked': kErrorApunteYaLike,
      'already_copied': kErrorApunteYaCopiado,
      'note_not_public': kErrorApunteSoloPublico,
      'cannot_save_own_note': kErrorApuntePropio,
      'rate_limited': kErrorDemasiadosIntentos,
      'email_taken': kErrorCorreoRegistrado,
      'invalid_credentials': kErrorCredenciales,
      'weak_password': kErrorPasswordDebil,
      'email_not_verified': kErrorCorreoNoVerificado,
      'group_not_found': kErrorGrupoInexistente,
      'forbidden': kErrorSinPermiso,
      'unauthorized': kErrorSesionVencida,
      'token_expired': kErrorSesionVencida,
      'ssl_certificate_invalid': kErrorIaNoDisponible,
      'drive_not_connected': kErrorDriveRequerido,
      'copy_in_progress': kErrorCopiaEnCurso,
    };

    casos.forEach((code, esperado) {
      test('code $code -> "$esperado"', () {
        expect(mensajeHumano(SocialApiException('x', code: code)), esperado);
      });
    });
  });

  group('conCausa: contexto de la pantalla + causa traducida', () {
    test('antepone el contexto que redacta la pantalla', () {
      final error = AcademicApiException(
        'No encontrado (404).',
        statusCode: 404,
        code: 'not_found',
      );
      expect(
        conCausa('No se pudo asociar la evaluación.', error),
        'No se pudo asociar la evaluación. $kErrorNoEncontrado',
      );
    });

    test('mantiene la concordancia plural del contexto', () {
      expect(
        conCausa('No se pudieron cargar las reuniones.', Exception('x')),
        'No se pudieron cargar las reuniones. Inténtalo de nuevo.',
      );
    });

    test('sin causa catalogada pide reintentar', () {
      expect(
        conCausa('No se pudo guardar el evento.', Exception('boom')),
        'No se pudo guardar el evento. Inténtalo de nuevo.',
      );
    });

    test('sin causa catalogada y sin contexto usa el genérico global', () {
      expect(mensajeHumano(Exception('boom')), kErrorGenerico);
    });
  });

  test('funciona con cualquier excepción que exponga status/code', () {
    expect(
      mensajeHumano(ProfileApiException('Error HTTP 503', statusCode: 503)),
      kErrorServicioNoDisponible,
    );
  });

  group('nunca se filtra texto técnico', () {
    test('ningún mensaje contiene status, código, corchetes ni HTTP', () {
      final errores = <Object>[
        for (final status in [400, 401, 403, 404, 409, 410, 429, 500, 502, 503])
          AcademicApiException(
            '[internal_error:$status] Error HTTP $status',
            statusCode: status,
            code: 'internal_error',
          ),
        Exception('[TypeError: null check]'),
      ];
      for (final error in errores) {
        final texto = conCausa('No se pudo guardar la nota.', error);
        expect(texto, isNot(contains('HTTP')));
        expect(texto, isNot(contains('[')));
        expect(texto, isNot(contains('Exception')));
        expect(texto, isNot(contains('internal_error')));
        expect(
          RegExp(r'\b(4\d\d|5\d\d)\b').hasMatch(texto),
          isFalse,
          reason: 'no debe mostrar el status: $texto',
        );
      }
    });
  });

  group('codigoDeError', () {
    test('contrato {error:{code,message}}', () {
      expect(
        codigoDeError(
          _json({
            'error': {'code': 'note_deleted', 'message': 'no'},
          }),
        ),
        'note_deleted',
      );
    });

    test('variante Social {error:"texto", code:"..."}', () {
      expect(
        codigoDeError(
          _json({'error': 'group not found', 'code': 'group_not_found'}),
        ),
        'group_not_found',
      );
    });

    test('body vacío, texto plano o HTML del ingress', () {
      expect(codigoDeError(const []), isNull);
      expect(codigoDeError(utf8.encode('404 page not found')), isNull);
      expect(codigoDeError(utf8.encode('<html>404</html>')), isNull);
    });
  });

  test('codigoPorStatus mantiene los códigos que usa la lógica interna', () {
    expect(codigoPorStatus(401), 'unauthorized');
    expect(codigoPorStatus(403), 'forbidden');
    expect(codigoPorStatus(404), 'not_found');
    expect(codigoPorStatus(409), 'conflict');
    expect(codigoPorStatus(410), 'note_deleted');
    expect(codigoPorStatus(429), 'rate_limited');
    expect(codigoPorStatus(200), isNull);
  });

  group('Apuntes conserva sus mensajes accionables', () {
    test('403 pide conectar Drive', () {
      expect(notesFriendlyMessage(403, null), kErrorDriveRequerido);
    });

    test('sin conexión', () {
      expect(notesFriendlyMessage(-1, null), kErrorSinConexion);
    });

    test('404 no revela si existe o no hay permiso', () {
      expect(notesFriendlyMessage(404, null), kErrorApunteInexistente);
    });

    test('código de negocio manda sobre el status', () {
      expect(
        notesFriendlyMessage(409, 'already_shared'),
        kErrorApunteYaCompartido,
      );
    });

    test('drive_not_connected explica cómo conectarlo', () {
      expect(
        notesFriendlyMessage(403, 'drive_not_connected'),
        kDriveRequiredToCopyMessage,
      );
    });
  });

  test('la excepción ya no expone el formato [code:status] en toString', () {
    final error = SocialApiException(
      'No encontrado (404).',
      statusCode: 404,
      code: 'not_found',
    );
    expect(error.toString(), 'No encontrado (404).');
    expect(error.debugLabel, '[not_found:404] No encontrado (404).');
  });
}
