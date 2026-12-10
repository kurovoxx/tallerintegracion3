import 'dart:convert';

/// Catálogo único de mensajes de error que ve el usuario.
///
/// Regla del proyecto: una pantalla nunca muestra `statusCode`, `code`, el
/// nombre de una excepción ni hosts internos. Los códigos se conservan en las
/// excepciones (`*ApiException.code` / `.statusCode`) porque la lógica interna
/// los usa para decidir (reintentos, Drive, tutor, etc.); este archivo los
/// traduce a una frase entendible antes de pintarla.
abstract class ApiFailure {
  int? get statusCode;
  String? get code;
}

// --- Catálogo de mensajes (una sola redacción para toda la app) ------------

const String kErrorSesionVencida = 'Tu sesión venció. Vuelve a iniciar sesión.';
const String kErrorSinPermiso = 'No tienes permiso para hacer esto.';
const String kErrorNoMiembro = 'No perteneces a este grupo.';
const String kErrorNoEncontrado =
    'No encontramos lo que buscabas. Puede que se haya eliminado.';
const String kErrorGrupoInexistente = 'Ese grupo ya no existe o fue eliminado.';
const String kErrorApunteInexistente =
    'El apunte no existe o no tienes permiso para verlo.';
const String kErrorYaRegistrado = 'Eso ya estaba registrado.';
const String kErrorDatosInvalidos =
    'Revisa los datos ingresados e inténtalo de nuevo.';
const String kErrorDemasiadosIntentos =
    'Hiciste demasiados intentos. Espera un momento y vuelve a probar.';
const String kErrorServidor =
    'Tuvimos un problema al procesar la solicitud. Inténtalo en unos minutos.';
const String kErrorServicioNoDisponible =
    'El servicio no está disponible en este momento. Inténtalo más tarde.';
const String kErrorSinConexion =
    'No pudimos conectar con el servidor. Revisa tu conexión e inténtalo de '
    'nuevo.';
const String kErrorDriveRequerido =
    'Conecta o renueva tu Google Drive para continuar.';
const String kErrorIaNoDisponible =
    'El asistente no está disponible ahora. Inténtalo de nuevo.';
const String kErrorNoDisponible = 'Esto ya no está disponible.';
const String kErrorGenerico =
    'No se pudo completar la acción. Inténtalo de nuevo.';

// Mensajes de negocio que ya estaban redactados para el usuario.
const String kErrorCredenciales = 'Credenciales inválidas.';
const String kErrorCorreoRegistrado = 'Ese correo ya está registrado.';
const String kErrorCorreoInvalido = 'Formato de correo inválido.';
const String kErrorCorreoNoVerificado =
    'Debes confirmar tu correo antes de iniciar sesión.';
const String kErrorPasswordDebil =
    'Contraseña débil: mínimo 8 caracteres, al menos una letra y un dígito, '
    'sin espacios.';
const String kErrorNombreInvalido = 'Nombre inválido (1-255 caracteres).';
const String kErrorRolInvalido = 'Rol inválido (debe ser student o teacher).';
const String kErrorVisibilidadInvalida = 'Visibilidad inválida.';
const String kErrorApunteEliminado =
    'Apunte no disponible: su autor lo eliminó.';
const String kErrorDriveNoRespondio =
    'Google Drive no respondió. Inténtalo más tarde.';
const String kErrorApunteSinContenido =
    'El contenido del apunte no está disponible en Drive.';
const String kErrorApunteYaCompartido =
    'Este apunte ya está compartido en este grupo.';
const String kErrorApunteSoloPublico =
    'Solo los apuntes públicos pueden compartirse por enlace.';
const String kErrorApunteYaGuardado = 'Ya tenías este apunte en tus guardados.';
const String kErrorApunteYaLike = 'Ya le diste like a este apunte.';
const String kErrorApunteYaCopiado = 'Ya copiaste este apunte a tus apuntes.';
const String kErrorApuntePropio = 'No puedes guardar tus propios apuntes.';
const String kErrorCopiaEnCurso =
    'Ya estamos copiando este apunte. Aparecerá en tus apuntes en cuanto '
    'termine.';
const String kErrorCopiasSeguidas =
    'Demasiadas copias seguidas. Espera un minuto e inténtalo de nuevo.';

/// Mensaje listo para pintar, a partir de una excepción capturada.
String mensajeHumano(Object error) => causaDelError(error) ?? kErrorGenerico;

/// Antepone a la causa traducida el contexto que redacta la pantalla.
///
/// La pantalla conserva su propia concordancia ("No se pudieron cargar las
/// reuniones.") y este helper solo agrega qué pasó:
///
/// ```dart
/// conCausa('No se pudieron cargar las reuniones.', error)
/// // "No se pudieron cargar las reuniones. El servicio no está disponible…"
/// ```
String conCausa(String contexto, Object error) {
  final causa = causaDelError(error);
  return causa == null ? '$contexto Inténtalo de nuevo.' : '$contexto $causa';
}

/// Causa legible de [error], o `null` si el caso no está catalogado.
String? causaDelError(Object error) {
  final status = error is ApiFailure ? error.statusCode : null;
  final code = error is ApiFailure ? error.code : null;
  return causaDeCodigo(code) ?? causaDeStatus(status);
}

/// Traducción para los clientes HTTP: causa catalogada o [generico].
///
/// [generico] es el texto por endpoint que ya existía ("No se pudo eliminar la
/// nota."); solo se usa cuando el status/código no está catalogado.
String mensajeHumanoDe(int? statusCode, String? code, {String? generico}) {
  final causa = causaDeCodigo(code) ?? causaDeStatus(statusCode);
  if (causa != null) return causa;
  return (generico != null && generico.isNotEmpty) ? generico : kErrorGenerico;
}

/// Código de error del contrato `{"error": {"code": ..., "message": ...}}`.
///
/// Tolerante a las variantes del backend: `{"error": "texto"}` (sin código),
/// `{"error": "texto", "code": "..."}` (Social) y cuerpos vacíos, JSON con otro
/// charset o HTML del ingress.
String? codigoDeError(List<int> bodyBytes) {
  if (bodyBytes.isEmpty) return null;
  try {
    final json = jsonDecode(utf8.decode(bodyBytes));
    if (json is! Map) return null;
    final err = json['error'];
    if (err is Map) {
      final code = err['code']?.toString();
      return (code != null && code.isNotEmpty) ? code : null;
    }
    // Algunos handlers (Social) devuelven {"error": "texto", "code": "..."}.
    final code = json['code']?.toString();
    return (code != null && code.isNotEmpty) ? code : null;
  } catch (_) {
    // Body no-JSON (HTML del ingress, texto de gin, etc.): sin código.
    return null;
  }
}

/// Código estable para un status, para que la lógica interna siga teniendo
/// `e.code` aunque el backend no lo mande.
String? codigoPorStatus(int? status) {
  switch (status) {
    case 400:
    case 422:
      return 'bad_request';
    case 401:
      return 'unauthorized';
    case 403:
      return 'forbidden';
    case 404:
      return 'not_found';
    case 409:
      return 'conflict';
    case 410:
      return 'note_deleted';
    case 429:
      return 'rate_limited';
    case 500:
      return 'internal_error';
    case 502:
      return 'bad_gateway';
    case 503:
      return 'unavailable';
    case 504:
      return 'timeout';
  }
  return null;
}

/// Causa legible a partir del código de error del backend.
String? causaDeCodigo(String? code) {
  switch (code) {
    // Sesión y permisos.
    case 'unauthorized':
    case 'token_expired':
    case 'invalid_token':
    case 'no_session':
    case 'session_changed':
      return kErrorSesionVencida;
    case 'forbidden':
      return kErrorSinPermiso;
    case 'group_not_found':
      return kErrorGrupoInexistente;
    case 'not_found':
      return kErrorNoEncontrado;
    case 'conflict':
    case 'already_exists':
      return kErrorYaRegistrado;
    case 'rate_limited':
      return kErrorDemasiadosIntentos;
    case 'internal_error':
      return kErrorServidor;
    case 'unavailable':
    case 'bad_gateway':
    case 'timeout':
    case 'service_unavailable':
      return kErrorServicioNoDisponible;
    case 'network_error':
    case 'offline':
    case 'client_timeout':
      return kErrorSinConexion;

    // Validación genérica.
    case 'bad_request':
    case 'invalid_args':
    case 'invalid_body':
    case 'invalid_group_id':
    case 'invalid_task_id':
    case 'invalid_id':
    case 'invalid_uuid':
    case 'invalid_public_id':
    case 'invalid_name':
    case 'invalid_semester_count':
    case 'invalid_status':
    case 'invalid_day_of_week':
    case 'invalid_time_range':
    case 'invalid_time_format':
    case 'invalid_decimal_places':
      return kErrorDatosInvalidos;

    // Auth.
    case 'invalid_credentials':
      return kErrorCredenciales;
    case 'email_taken':
      return kErrorCorreoRegistrado;
    case 'invalid_email':
      return kErrorCorreoInvalido;
    case 'email_not_verified':
      return kErrorCorreoNoVerificado;
    case 'weak_password':
      return kErrorPasswordDebil;
    case 'invalid_role':
      return kErrorRolInvalido;
    case 'invalid_display_name':
      return kErrorNombreInvalido;
    case 'invalid_visibility':
      return kErrorVisibilidadInvalida;

    // Apuntes.
    case 'note_deleted':
      return kErrorApunteEliminado;
    case 'note_unavailable':
      return kErrorApunteSinContenido;
    case 'note_not_public':
      return kErrorApunteSoloPublico;
    case 'already_shared':
      return kErrorApunteYaCompartido;
    case 'already_saved':
      return kErrorApunteYaGuardado;
    case 'already_liked':
      return kErrorApunteYaLike;
    case 'already_copied':
      return kErrorApunteYaCopiado;
    case 'drive_not_connected':
      return kErrorDriveRequerido;
    case 'copy_in_progress':
      return kErrorCopiaEnCurso;
    case 'cannot_save_own_note':
      return kErrorApuntePropio;

    // Asistente de IA.
    case 'ssl_certificate_invalid':
    case 'connection_closed':
      return kErrorIaNoDisponible;
  }
  return null;
}

/// Causa legible a partir del status HTTP.
String? causaDeStatus(int? status) {
  switch (status) {
    // 0 y -1 son los "sin red" de los clientes (AiApiException, tutor).
    case 0:
    case -1:
      return kErrorSinConexion;
    case 400:
    case 422:
      return kErrorDatosInvalidos;
    case 401:
      return kErrorSesionVencida;
    case 403:
      return kErrorSinPermiso;
    case 404:
      return kErrorNoEncontrado;
    case 409:
      return kErrorYaRegistrado;
    case 410:
      return kErrorNoDisponible;
    case 429:
      return kErrorDemasiadosIntentos;
    case 500:
      return kErrorServidor;
    case 502:
    case 503:
    case 504:
      return kErrorServicioNoDisponible;
  }
  return null;
}
