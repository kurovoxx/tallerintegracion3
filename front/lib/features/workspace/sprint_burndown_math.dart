/// Cálculo puro (sin Flutter) del Burndown de la hoja de sprint.
///
/// Responsabilidades, separadas por sección:
///  1. Precisión: todas las sumas se hacen en **centésimas de hora** (enteros),
///     la misma precisión que guarda la base (`numeric(4,2)`). El redondeo a
///     pantalla se hace solo al formatear ([formatBurndownHours],
///     [formatHoursPerDay]).
///  2. Línea ideal y ritmo recomendado.
///  3. Línea real: horas que faltan al cierre de cada día.
///  4. Reparto por tarea y agregado por responsable (pendientes / excedidas).
///  5. Estado de ritmo del grupo (adelantado / al ritmo / atrasado).
library;

// ---------------------------------------------------------------------------
// 1. Precisión
// ---------------------------------------------------------------------------

/// Horas → centésimas de hora (entero). Elimina el ruido de coma flotante.
int toCentis(double hours) => (hours * 100).round();

double _fromCentis(int centis) => centis / 100.0;

/// Horas con unidad para pantalla: «12h», «12.5h», «3.33h» (hasta 2 decimales,
/// sin ceros sobrantes). Solo presentación.
String formatBurndownHours(double v) {
  final r = _trimDecimals(_fromCentis(toCentis(v)));
  return '${r}h';
}

/// Número de horas sin unidad ni ceros sobrantes: «5», «2.5», «3.33».
String formatHoursNumber(double v) => _trimDecimals(_fromCentis(toCentis(v)));

String _trimDecimals(double v) {
  var s = v.toStringAsFixed(2);
  if (s.endsWith('00')) return s.substring(0, s.length - 3);
  if (s.endsWith('0')) s = s.substring(0, s.length - 1);
  return s;
}

/// Ritmo recomendado para pantalla: al menos un decimal, hasta dos
/// («3.4», «1.0», «2.83»). Solo presentación.
String formatHoursPerDay(double v) {
  final s = _fromCentis(toCentis(v)).toStringAsFixed(2);
  return s.endsWith('0') ? s.substring(0, s.length - 1) : s;
}

// ---------------------------------------------------------------------------
// 2. Línea ideal y ritmo recomendado
// ---------------------------------------------------------------------------

/// Horas recomendadas por día: estimación total ÷ días del sprint.
/// `null` si el sprint no tiene días.
double? burndownRecommendedPerDay(double totalEstimate, int dayCount) {
  if (dayCount <= 0) return null;
  return toCentis(totalEstimate) / dayCount / 100;
}

/// Horas que deberían quedar en la [position] del eje X del burndown, donde 0
/// es el inicio del sprint (antes del primer día) y `k` el final del día `k`
/// (1…[dayCount]). Reparte la estimación en [dayCount] pasos iguales, de modo
/// que 5 h en 5 días dejan 5, 4, 3, 2, 1, 0 h. Sin días no hay ritmo: devuelve
/// la estimación completa.
double burndownIdealRemaining(
  double totalEstimate,
  int dayCount,
  int position,
) {
  if (dayCount <= 0) return totalEstimate;
  final k = position.clamp(0, dayCount);
  return toCentis(totalEstimate) * (dayCount - k) / dayCount / 100;
}

// ---------------------------------------------------------------------------
// 3. Línea real
// ---------------------------------------------------------------------------

/// Horas que faltan al cierre de cada día, con el mismo criterio que el tile
/// «HORAS RESTANTES»: suma del restante de cada tarea (estimación menos horas
/// imputadas hasta ese día), con mínimo 0 por tarea. Una tarea que excede su
/// estimación no reduce lo que falta de las demás.
List<double> burndownRemainingByDay({
  required List<double> estimates,
  required List<List<double>> dailyHours,
  required int dayCount,
}) {
  final est = [for (final e in estimates) toCentis(e)];
  final acc = List<int>.filled(est.length, 0);
  final result = <double>[];
  for (var d = 0; d < dayCount; d++) {
    var total = 0;
    for (var t = 0; t < est.length; t++) {
      acc[t] += d < dailyHours[t].length ? toCentis(dailyHours[t][d]) : 0;
      final left = est[t] - acc[t];
      if (left > 0) total += left;
    }
    result.add(_fromCentis(total));
  }
  return result;
}

/// Índice del último día con horas imputadas (-1 si ninguno), a partir del
/// acumulado total por día.
int burndownLastLoggedDay(List<double> cumulativeUsed, int dayCount) {
  var last = -1;
  var prev = 0;
  for (var i = 0; i < dayCount && i < cumulativeUsed.length; i++) {
    final c = toCentis(cumulativeUsed[i]);
    if (c > prev) last = i;
    prev = c;
  }
  return last;
}

// ---------------------------------------------------------------------------
// 4. Reparto por tarea, agregado por responsable
// ---------------------------------------------------------------------------

/// Datos mínimos de una tarea para el reparto individual.
///
/// El modelo actual tiene **un** responsable por tarea y los registros de horas
/// no guardan quién los ingresó: las horas de una tarea se atribuyen siempre a
/// su responsable.
class BurndownTaskInput {
  const BurndownTaskInput({
    required this.memberKey,
    required this.memberName,
    required this.estimate,
    required this.registered,
  });

  /// Identidad estable del responsable (id de usuario; o nombre en vista local).
  final String memberKey;
  final String memberName;

  /// Horas asignadas (estimadas) de la tarea.
  final double estimate;

  /// Total de horas registradas en la tarea (todas las fechas, igual que la
  /// hoja de sprint).
  final double registered;
}

/// Resultado agregado por responsable. Se calcula tarea por tarea: lo
/// excedido de una tarea nunca compensa lo pendiente de otra, ni siquiera
/// dentro del mismo responsable.
class MemberHours {
  const MemberHours({
    required this.key,
    required this.name,
    required this.assigned,
    required this.registered,
    required this.counted,
    required this.pending,
    required this.exceeded,
  });

  final String key;
  final String name;

  /// Suma de horas estimadas de sus tareas.
  final double assigned;

  /// Suma de horas registradas en sus tareas (incluye el exceso).
  final double registered;

  /// Progreso contabilizado: por tarea, `min(registradas, asignadas)`.
  final double counted;

  /// Suma por tarea de `max(0, asignadas − registradas)`.
  final double pending;

  /// Suma por tarea de `max(0, registradas − asignadas)`.
  final double exceeded;

  bool get hasPending => toCentis(pending) > 0;
  bool get hasExceeded => toCentis(exceeded) > 0;
}

/// Agrupa por responsable. Orden: nombre (sin distinguir mayúsculas) y luego
/// clave, para que la lista sea estable.
List<MemberHours> computeMemberHours(Iterable<BurndownTaskInput> tasks) {
  final names = <String, String>{};
  final acc =
      <String, List<int>>{}; // assigned, registered, counted, pending, exceeded
  for (final t in tasks) {
    final a = toCentis(t.estimate);
    final r = toCentis(t.registered);
    final row = acc.putIfAbsent(t.memberKey, () => List<int>.filled(5, 0));
    names.putIfAbsent(t.memberKey, () => t.memberName);
    row[0] += a;
    row[1] += r;
    row[2] += r < a ? r : a;
    row[3] += a > r ? a - r : 0;
    row[4] += r > a ? r - a : 0;
  }
  final out = [
    for (final e in acc.entries)
      MemberHours(
        key: e.key,
        name: names[e.key] ?? e.key,
        assigned: _fromCentis(e.value[0]),
        registered: _fromCentis(e.value[1]),
        counted: _fromCentis(e.value[2]),
        pending: _fromCentis(e.value[3]),
        exceeded: _fromCentis(e.value[4]),
      ),
  ];
  out.sort((a, b) {
    final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return c != 0 ? c : a.key.compareTo(b.key);
  });
  return out;
}

/// Totales del grupo para el resumen de avisos.
class BurndownHoursSummary {
  const BurndownHoursSummary({
    required this.pending,
    required this.exceeded,
    required this.membersPending,
    required this.membersExceeded,
  });

  final double pending;
  final double exceeded;
  final int membersPending;
  final int membersExceeded;

  bool get isClear => membersPending == 0 && membersExceeded == 0;
}

BurndownHoursSummary summarizeMemberHours(Iterable<MemberHours> members) {
  var pending = 0;
  var exceeded = 0;
  var mp = 0;
  var me = 0;
  for (final m in members) {
    final p = toCentis(m.pending);
    final e = toCentis(m.exceeded);
    pending += p;
    exceeded += e;
    if (p > 0) mp++;
    if (e > 0) me++;
  }
  return BurndownHoursSummary(
    pending: _fromCentis(pending),
    exceeded: _fromCentis(exceeded),
    membersPending: mp,
    membersExceeded: me,
  );
}

// ---------------------------------------------------------------------------
// 5. Estado de ritmo del grupo
// ---------------------------------------------------------------------------

/// Ritmo del sprint respecto de la línea ideal del burndown.
enum BurndownPace { noData, ahead, onTrack, behind }

/// Resumen derivado de los mismos datos del gráfico (no altera su cálculo):
/// compara las horas que quedan el último día con horas imputadas contra lo
/// que marca la línea ideal al final de ese mismo día.
class BurndownStatus {
  const BurndownStatus({
    required this.pace,
    required this.dayIndex,
    required this.remaining,
    required this.ideal,
  });

  final BurndownPace pace;

  /// Índice del último día con horas imputadas (-1 si no hay).
  final int dayIndex;
  final double remaining;
  final double ideal;

  /// Horas de diferencia con lo ideal (positivo = atraso).
  double get delta => remaining - ideal;

  String semanticsSummary(double totalEstimate) {
    return 'Gráfico burndown de horas que faltan por día. '
        'Estimación total ${formatBurndownHours(totalEstimate)}. $message';
  }

  String get message {
    switch (pace) {
      case BurndownPace.noData:
        return 'Aún no hay horas imputadas: la línea azul empezará a bajar '
            'cuando se registren.';
      case BurndownPace.ahead:
        return 'Adelantado: faltan ${formatBurndownHours(remaining)} y lo '
            'ideal sería ${formatBurndownHours(ideal)} '
            '(${formatBurndownHours(-delta)} de ventaja).';
      case BurndownPace.onTrack:
        return 'Al ritmo ideal: faltan ${formatBurndownHours(remaining)}.';
      case BurndownPace.behind:
        return 'Atrasado: faltan ${formatBurndownHours(remaining)} y lo '
            'ideal sería ${formatBurndownHours(ideal)} '
            '(${formatBurndownHours(delta)} de atraso).';
    }
  }
}

BurndownStatus computeBurndownStatus({
  required List<double> cumulativeUsed,
  required List<double> remainingByDay,
  required double totalEstimate,
  required int dayCount,
  double tolerance = 0.25,
}) {
  final i = burndownLastLoggedDay(cumulativeUsed, dayCount);
  if (i < 0 || toCentis(totalEstimate) <= 0) {
    return BurndownStatus(
      pace: BurndownPace.noData,
      dayIndex: -1,
      remaining: totalEstimate,
      ideal: totalEstimate,
    );
  }
  var remaining = i < remainingByDay.length ? remainingByDay[i] : 0.0;
  if (remaining > totalEstimate) remaining = totalEstimate;
  if (remaining < 0) remaining = 0;
  // El día i (0-based) termina en la posición i + 1 del eje (0 = inicio).
  final ideal = burndownIdealRemaining(totalEstimate, dayCount, i + 1);
  final delta = remaining - ideal;
  final pace = delta.abs() <= tolerance
      ? BurndownPace.onTrack
      : (delta < 0 ? BurndownPace.ahead : BurndownPace.behind);
  return BurndownStatus(
    pace: pace,
    dayIndex: i,
    remaining: remaining,
    ideal: ideal,
  );
}
