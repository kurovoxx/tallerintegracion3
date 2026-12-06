// 5_4_2: notas en escala 1.0–7.0 o 10–70, con punto o coma decimal.
//
// Representación canónica: el entero de décimas que guarda Academic
// (`academic.grades.score smallint CHECK (score BETWEEN 10 AND 70)`).
// "4,5", "4.5" y "45" dan el mismo canónico 45, así que el cálculo y el
// guardado son idénticos sea cual sea el formato con el que se escribió.
//
// La escala de cada entrada se deduce de su propia forma (los rangos no se
// solapan: 1–7 frente a 10–70); la escala de *visualización* de la
// calculadora la fija la primera nota válida confirmada.

/// Escala en la que se muestra (o se escribió) una nota.
enum GradeScale {
  /// 1.0 – 7.0, un decimal.
  oneToSeven,

  /// 10 – 70, enteros.
  tenToSeventy,
}

/// Etiqueta corta de la escala para la interfaz.
String gradeScaleLabel(GradeScale scale) =>
    scale == GradeScale.oneToSeven ? '1.0 – 7.0' : '10 – 70';

enum GradeInputStatus {
  /// Campo vacío: nota no ingresada (nunca un cero).
  empty,

  /// Escritura a medias (p. ej. "4," o "4."): aún no es una nota.
  incomplete,

  /// No es una nota admitida; [GradeInput.error] explica por qué.
  invalid,

  /// Nota válida; [GradeInput.raw] es el canónico 10–70.
  valid,
}

/// Resultado de interpretar el texto de un campo de nota.
class GradeInput {
  const GradeInput._(this.status, {this.raw, this.scale, this.error});

  const GradeInput.empty() : this._(GradeInputStatus.empty);
  const GradeInput.incomplete()
    : this._(
        GradeInputStatus.incomplete,
        error: 'Nota incompleta: falta el decimal.',
      );
  const GradeInput.invalid(String error)
    : this._(GradeInputStatus.invalid, error: error);
  const GradeInput.valid(int raw, GradeScale scale)
    : this._(GradeInputStatus.valid, raw: raw, scale: scale);

  final GradeInputStatus status;

  /// Canónico en décimas (10–70). Solo si [isValid].
  final int? raw;

  /// Escala en la que se escribió la nota. Solo si [isValid].
  final GradeScale? scale;

  /// Mensaje para el usuario si es inválida o incompleta.
  final String? error;

  bool get isValid => status == GradeInputStatus.valid;
  bool get isEmpty => status == GradeInputStatus.empty;

  /// Ni vacía ni válida: bloquea calcular y guardar.
  bool get blocks => !isValid && !isEmpty;

  /// Valor en escala 1–7 (la que usa el cálculo). null si no es válida.
  double? get ui => raw == null ? null : raw! / 10.0;
}

const String gradeOutOfRangeMessage =
    'Fuera de rango: usa de 1.0 a 7.0 o de 10 a 70.';
const String gradeFormatMessage =
    'Formato no válido: escribe por ejemplo 4.5, 4,5 o 45.';
const String gradePrecisionMessage =
    'Usa como máximo un decimal (p. ej. 6.3 o 63).';

final RegExp _gradeShape = RegExp(r'^(\d+)(?:[.,](\d*))?$');

/// Interpreta lo escrito en un campo de nota (punto o coma decimal).
///
/// - Entero 1–7 → escala 1.0–7.0 ("4" = 4.0 = 40).
/// - Entero 10–70 → escala 10–70.
/// - Decimal menor que 10 → escala 1.0–7.0 ("4,5" = 45); mayor o igual que
///   10 → escala 10–70 solo si es exacto ("45,0" = 45; "45,5" no existe).
/// - Más precisión que una décima en 1.0–7.0 se rechaza (Academic guarda
///   décimas: aceptarla haría que lo simulado no coincidiera con lo guardado).
GradeInput parseGradeInput(String text) {
  final s = text.trim();
  if (s.isEmpty) return const GradeInput.empty();
  if (s.startsWith('-')) {
    return const GradeInput.invalid('No se admiten notas negativas.');
  }
  final m = _gradeShape.firstMatch(s);
  if (m == null) return const GradeInput.invalid(gradeFormatMessage);
  final intPart = int.parse(m.group(1)!);
  final hasSeparator = s.contains('.') || s.contains(',');
  final decimals = m.group(2) ?? '';
  if (hasSeparator && decimals.isEmpty) return const GradeInput.incomplete();

  if (!hasSeparator) {
    if (intPart >= 1 && intPart <= 7) {
      return GradeInput.valid(intPart * 10, GradeScale.oneToSeven);
    }
    if (intPart >= 10 && intPart <= 70) {
      return GradeInput.valid(intPart, GradeScale.tenToSeventy);
    }
    return const GradeInput.invalid(gradeOutOfRangeMessage);
  }

  // Con decimales: se trabaja en enteros para no arrastrar error binario.
  final digits = decimals.replaceFirst(RegExp(r'0+$'), '');
  if (intPart >= 10) {
    // 10–70 es entera: solo se admite ",0" / ".00".
    if (digits.isNotEmpty) {
      return intPart > 70
          ? const GradeInput.invalid(gradeOutOfRangeMessage)
          : const GradeInput.invalid(gradePrecisionMessage);
    }
    if (intPart > 70) return const GradeInput.invalid(gradeOutOfRangeMessage);
    return GradeInput.valid(intPart, GradeScale.tenToSeventy);
  }
  if (digits.length > 1) {
    final tooBig = intPart > 7 || intPart < 1;
    return GradeInput.invalid(
      tooBig ? gradeOutOfRangeMessage : gradePrecisionMessage,
    );
  }
  final tenths = intPart * 10 + (digits.isEmpty ? 0 : int.parse(digits));
  if (tenths < 10 || tenths > 70) {
    return const GradeInput.invalid(gradeOutOfRangeMessage);
  }
  return GradeInput.valid(tenths, GradeScale.oneToSeven);
}

/// Canónico (10–70) → texto en la escala pedida: 45 → "4.5" / "45".
String formatGradeRaw(int raw, GradeScale scale) {
  if (scale == GradeScale.tenToSeventy) return '$raw';
  return (raw / 10).toStringAsFixed(1);
}

/// Valor 1–7 (p. ej. un promedio) → texto en la escala pedida, redondeado
/// half-up a la precisión de la escala (una décima = una unidad en 10–70),
/// con el mismo redondeo que ya usaba la calculadora (`roundHalfUp`).
String formatGradeValue(double ui, GradeScale scale) {
  final tenths = (ui * 10 + 0.5).floor();
  if (scale == GradeScale.tenToSeventy) return '$tenths';
  return (tenths / 10).toStringAsFixed(1);
}

/// Texto que debe quedar en el campo para mostrarlo en [scale], o null si
/// no hay que tocarlo: vacío, a medias, inválido o ya escrito en esa escala.
/// Por eso es idempotente: una nota ya normalizada nunca se reconvierte, y
/// lo que el usuario escribió en la escala vigente ("4,5") se respeta.
String? normalizeGradeText(String text, GradeScale scale) {
  final p = parseGradeInput(text);
  if (!p.isValid || p.scale == scale) return null;
  return formatGradeRaw(p.raw!, scale);
}

/// Escala de visualización tras confirmar un campo.
///
/// [others] son los demás campos de nota (sin el confirmado).
///
/// - Si el campo confirmado es la única nota válida, él decide la escala
///   (como una primera nota). Así, borrar las otras notas y cambiar la que
///   queda de "40" a "4.0" adopta 1.0–7.0 de inmediato, sin arrastrar la
///   escala de notas que ya no existen (Fase 17).
/// - Sin ninguna nota válida → null (detección reiniciada).
/// - Si hay otras notas válidas y ya hay escala, se mantiene: la nota
///   confirmada se adapta a ella ("4.0" → "40" en 10–70).
/// - Si no había escala, la fija la nota confirmada (si es válida). Una
///   entrada vacía, incompleta o inválida nunca decide la escala.
/// - [pinned] (elegida a mano en el indicador): nunca cambia sola.
GradeScale? resolveGradeScale({
  required GradeScale? current,
  required String committed,
  required Iterable<String> others,
  bool pinned = false,
}) {
  final c = parseGradeInput(committed);
  if (pinned && current != null) return current;
  final othersValid = others.any((t) => parseGradeInput(t).isValid);
  if (!othersValid) return c.isValid ? c.scale : null;
  if (current != null) return current;
  return c.isValid ? c.scale : null;
}

/// Resultado calculado (promedio, meta, nota necesaria, nota padre…) para
/// mostrar. Regla de producto (Fase 17): la entrada admite 1.0–7.0 o 10–70,
/// pero todo resultado académico se presenta en 1.0–7.0, con el redondeo
/// half-up a una décima que ya usaba la calculadora.
String formatGradeResult(double ui) =>
    formatGradeValue(ui, GradeScale.oneToSeven);
