import 'dart:math' as math;
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';

enum FleetUnitAvailabilityStatus {
  disponible,
  enRuta,
  enTaller,
}

class FleetUnitStatus {
  final VehicleModel vehicle;
  final FleetUnitAvailabilityStatus status;
  final TripModel? activeTrip;
  final bool isHabitual;

  const FleetUnitStatus({
    required this.vehicle,
    required this.status,
    this.activeTrip,
    this.isHabitual = false,
  });

  bool get isBlocked => status == FleetUnitAvailabilityStatus.enTaller;
  bool get isDisponible => status == FleetUnitAvailabilityStatus.disponible;
  bool get isEnRuta => status == FleetUnitAvailabilityStatus.enRuta;
}

class DriverAvailabilityStatus {
  final UserModel driver;
  final bool bloqueadoPorAusencia;
  final String? motivoAusencia;
  final DateTime? fechaRetorno;
  final double? descansoHoras;
  final double? descansoIninterrumpido24h;
  final double horasMes; // Alias retrocompatible de horasConduccionMes
  final double horasConduccionMes;
  final double horasEsperaMes;
  final double horasDescansoMes;
  final double horasConduccionContinua;
  final bool excedeConduccionContinua5h;
  final bool deficitDescanso24h;
  final bool usaSupuestoConservadorSinDesglose;
  final String? notaSupuestoConservador;
  final int diasContinuos;
  final List<String> advertencias;
  final bool bloqueadoPorNorma;

  const DriverAvailabilityStatus({
    required this.driver,
    required this.bloqueadoPorAusencia,
    this.motivoAusencia,
    this.fechaRetorno,
    this.descansoHoras,
    this.descansoIninterrumpido24h,
    required this.horasMes,
    double? horasConduccionMes,
    this.horasEsperaMes = 0.0,
    this.horasDescansoMes = 0.0,
    this.horasConduccionContinua = 0.0,
    this.excedeConduccionContinua5h = false,
    this.deficitDescanso24h = false,
    this.usaSupuestoConservadorSinDesglose = false,
    this.notaSupuestoConservador,
    required this.diasContinuos,
    required this.advertencias,
    required this.bloqueadoPorNorma,
  }) : horasConduccionMes = horasConduccionMes ?? horasMes;

  bool get tieneAdvertencia => advertencias.isNotEmpty;
  bool get bloqueado => bloqueadoPorAusencia || bloqueadoPorNorma;
  bool get isChoferPasivo => driver.isChoferPasivo;
  bool get sinJornadasMoviles =>
      driver.isChoferPasivo &&
      horasConduccionMes == 0.0 &&
      horasEsperaMes == 0.0 &&
      diasContinuos == 0;
}

/// Motor puro de disponibilidad de flota, ordenamiento de unidades y cumplimiento Art. 25 bis CT (`CNT-017`).
class DispatchAvailabilityService {
  static const double topeConduccionMensualHoras = 180.0;
  static const double topeEsperaMensualHoras = 88.0;
  static const double topeConduccionContinuaHoras = 5.0;
  static const double descansoMinimoTras5hHoras = 2.0;
  static const double descansoMinimoEn24hHoras = 8.0;
  static const int maxDaysWindow = 62;

  static const String notaSupuestoConservadorTexto =
      'Jornadas históricas sin desglose conducción/espera/descanso: '
      'duración imputada de forma conservadora a conducción (Art. 25 bis).';

  static String _normPlate(String? raw) =>
      (raw ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static bool _isTripActive(TripModel t) {
    final s = t.status.trim().toLowerCase();
    return s == 'en ruta' || s == 'en tránsito' || s == 'en transito';
  }

  /// Verifica de forma incondicional si el conductor está habilitado laboralmente para despacho (`CNT-017`).
  /// Bloquea cualquier cuenta con `activo == false` o `estadoLaboral != 'activo'`.
  static bool isDriverLaborallyActive(UserModel driver) {
    return driver.isOperationalDriver &&
        driver.estadoLaboral.trim().toLowerCase() == 'activo';
  }

  /// Etiqueta legible para un estado laboral distinto de `'activo'`.
  static String describeLaboralBlock(UserModel driver) {
    final estadoNorm = driver.estadoLaboral.trim().toLowerCase();
    if (!driver.activo && estadoNorm == 'activo') {
      return 'Cuenta inactiva';
    }
    final tipoLabel = switch (estadoNorm) {
      'vacaciones' => 'Vacaciones',
      'licencia' || 'licencia_medica' => 'Licencia Médica',
      'permiso' => 'Permiso',
      'suspendido' => 'Suspendido',
      'desvinculado' => 'Desvinculado',
      _ => driver.estadoLaboral.trim().isNotEmpty ? driver.estadoLaboral.trim() : 'No activo',
    };
    final motivo = driver.motivoAusencia?.trim();
    final base = (motivo != null && motivo.isNotEmpty) ? '$tipoLabel · $motivo' : tipoLabel;
    return !driver.activo ? '$base (Cuenta inactiva)' : base;
  }

  /// Clasifica las unidades motorizadas activas de la empresa (excluyendo semirremolques y bajas/fuera de servicio)
  /// y las ordena inteligentemente según el conductor elegido:
  /// 1) Unidad habitual (`patenteAsignada`, `isHabitual = true`)
  /// 2) Resto de `disponible`
  /// 3) `enRuta` (habilitados solo para programación futura)
  /// 4) `enTaller` (bloqueados)
  static List<FleetUnitStatus> evaluateFleet({
    required List<VehicleModel> vehicles,
    required List<TripModel> trips,
    UserModel? selectedDriver,
  }) {
    final activeTrips = trips.where(_isTripActive).toList();
    final habitualNorm = _normPlate(selectedDriver?.patenteAsignada);

    final statuses = <FleetUnitStatus>[];
    for (final v in vehicles.where((u) => u.isUnidadMotorizadaActiva)) {
      final plateNorm = _normPlate(v.patente);
      final isHabitual = habitualNorm.isNotEmpty && plateNorm == habitualNorm;

      if (v.estadoOperativo != 'disponible') {
        statuses.add(FleetUnitStatus(
          vehicle: v,
          status: FleetUnitAvailabilityStatus.enTaller,
          isHabitual: isHabitual,
        ));
        continue;
      }

      TripModel? runningTrip;
      for (final t in activeTrips) {
        if (_normPlate(t.vehicleId) == plateNorm) {
          runningTrip = t;
          break;
        }
      }

      statuses.add(FleetUnitStatus(
        vehicle: v,
        status: runningTrip != null
            ? FleetUnitAvailabilityStatus.enRuta
            : FleetUnitAvailabilityStatus.disponible,
        activeTrip: runningTrip,
        isHabitual: isHabitual,
      ));
    }

    int priority(FleetUnitStatus item) {
      if (item.isHabitual && !item.isBlocked) return 0;
      if (item.status == FleetUnitAvailabilityStatus.disponible) return 1;
      if (item.status == FleetUnitAvailabilityStatus.enRuta) return 2;
      return 3;
    }

    statuses.sort((a, b) {
      final cmp = priority(a).compareTo(priority(b));
      if (cmp != 0) return cmp;
      return a.vehicle.patente.compareTo(b.vehicle.patente);
    });
    return statuses;
  }

  /// Ordena semirremolques/ramplas priorizando el vinculado al tractocamión seleccionado y luego Pool / Relevos.
  static List<VehicleModel> sortTrailersForTractor({
    required List<VehicleModel> vehicles,
    String? selectedTractorPlate,
  }) {
    final tractoNorm = _normPlate(selectedTractorPlate);
    final trailers = vehicles
        .where((v) => v.isSemirremolqueActivo && v.estadoOperativo == 'disponible')
        .toList();

    int priority(VehicleModel r) {
      final linkedNorm = _normPlate(r.tractoVinculadoPatente);
      if (tractoNorm.isNotEmpty && linkedNorm == tractoNorm) return 0;
      if (linkedNorm.isEmpty) return 1; // Pool / Relevos
      return 2;
    }

    trailers.sort((a, b) {
      final cmp = priority(a).compareTo(priority(b));
      if (cmp != 0) return cmp;
      return a.patente.compareTo(b.patente);
    });
    return trailers;
  }

  static double _overlapHours(
    DateTime aStart,
    DateTime aEnd,
    DateTime bStart,
    DateTime bEnd,
  ) {
    if (!aEnd.isAfter(aStart) || !bEnd.isAfter(bStart)) return 0.0;
    final start = aStart.isAfter(bStart) ? aStart : bStart;
    final end = aEnd.isBefore(bEnd) ? aEnd : bEnd;
    if (!end.isAfter(start)) return 0.0;
    final mins = end.difference(start).inMinutes;
    return mins > 0 ? mins / 60.0 : 0.0;
  }

  static DateTime _resolveShiftEnd(ShiftModel shift, DateTime refTime) {
    if (shift.endTime != null) return shift.endTime!;
    if (shift.status.trim().toLowerCase() == 'activa') {
      return refTime.isAfter(shift.startTime) ? refTime : shift.startTime;
    }
    return shift.startTime;
  }

  /// Evalúa bloqueo incondicional por estado laboral y cumplimiento Art. 25 bis CT
  /// (conducción mensual 180 h vs espera 88 h, conducción continua 5 h / pausa 2 h,
  /// descanso ininterrumpido 8 h en ciclo 24 h y días continuos acotados a `maxDays = 62`).
  static List<DriverAvailabilityStatus> evaluateDrivers({
    required List<UserModel> drivers,
    required List<ShiftModel> shifts,
    required DateTime fechaProgramada,
    required bool exigirArt25BisEstricto,
  }) {
    final refDateOnly = DateTime(fechaProgramada.year, fechaProgramada.month, fechaProgramada.day);
    final monthStart = DateTime(fechaProgramada.year, fechaProgramada.month, 1);
    final nextMonthStart = DateTime(fechaProgramada.year, fechaProgramada.month + 1, 1);
    final window48hStart = fechaProgramada.subtract(const Duration(hours: 48));
    final cycle24hStart = fechaProgramada.subtract(const Duration(hours: 24));

    final results = <DriverAvailabilityStatus>[];
    for (final driver in drivers) {
      // 0) Bloqueo INCONDICIONAL por estado laboral != 'activo' o cuenta inactiva (`CNT-017`)
      final bool bloqueadoPorAusencia = !isDriverLaborallyActive(driver);
      String? motivoAusencia;
      DateTime? fechaRetorno;

      if (bloqueadoPorAusencia) {
        motivoAusencia = describeLaboralBlock(driver);
        if (driver.ausenciaHasta != null) {
          fechaRetorno = DateTime(
            driver.ausenciaHasta!.year,
            driver.ausenciaHasta!.month,
            driver.ausenciaHasta!.day + 1,
          );
        }
      }

      final driverShifts = shifts.where((s) => s.idChofer == driver.uid).toList()
        ..sort((a, b) => b.startTime.compareTo(a.startTime));

      // 1) Horas acumuladas en el mes calendario de fechaProgramada (con recorte al límite de mes)
      //    separando conducción efectiva, tiempos de espera y descanso (`CNT-017`).
      double horasConduccionMes = 0.0;
      double horasEsperaMes = 0.0;
      double horasDescansoMes = 0.0;
      bool usaSupuestoConservador = false;

      for (final s in driverShifts) {
        final effectiveEnd = _resolveShiftEnd(s, fechaProgramada);
        if (effectiveEnd.isBefore(s.startTime)) continue; // Guarda fechas invertidas (B01A)

        final segments = s.segmentosActividad;
        if (segments != null && segments.isNotEmpty) {
          for (final seg in segments) {
            if (!seg.fin.isAfter(seg.inicio)) continue;
            final overlap = _overlapHours(seg.inicio, seg.fin, monthStart, nextMonthStart);
            if (overlap <= 0) continue;
            switch (seg.tipo) {
              case ShiftActivitySegment.conduccion:
                horasConduccionMes += overlap;
                break;
              case ShiftActivitySegment.espera:
                horasEsperaMes += overlap;
                break;
              case ShiftActivitySegment.descanso:
                horasDescansoMes += overlap;
                break;
              default:
                horasConduccionMes += overlap;
                break;
            }
          }
          continue;
        }

        final monthOverlapH = _overlapHours(s.startTime, effectiveEnd, monthStart, nextMonthStart);
        if (monthOverlapH <= 0) continue;

        final totalShiftMins = effectiveEnd.difference(s.startTime).inMinutes;
        if (totalShiftMins <= 0) continue;
        final totalShiftH = totalShiftMins / 60.0;
        final fraction = (monthOverlapH / totalShiftH).clamp(0.0, 1.0);

        if (s.horasConduccion != null || s.horasEspera != null || s.horasDescanso != null) {
          final esp = (s.horasEspera ?? 0.0).isFinite ? math.max(0.0, s.horasEspera ?? 0.0) : 0.0;
          final desc = (s.horasDescanso ?? 0.0).isFinite ? math.max(0.0, s.horasDescanso ?? 0.0) : 0.0;
          final double cond;
          if (s.horasConduccion != null && s.horasConduccion!.isFinite) {
            cond = math.max(0.0, s.horasConduccion!);
          } else {
            cond = math.max(0.0, totalShiftH - esp - desc);
          }
          horasConduccionMes += cond * fraction;
          horasEsperaMes += esp * fraction;
          horasDescansoMes += desc * fraction;
        } else {
          // Retrocompatibilidad conservadora: jornada histórica sin desglose
          usaSupuestoConservador = true;
          horasConduccionMes += monthOverlapH;
        }
      }

      // 2) Línea de tiempo reciente (48 h) para validar:
      //    (a) Conducción continua máx. 5 h sin descanso mínimo de 2 h
      //    (b) Descanso mínimo ininterrumpido de 8 h dentro del ciclo de 24 h
      final recentSegments = <ShiftActivitySegment>[];
      final busyIntervals24h = <({DateTime start, DateTime end})>[];

      bool hasOpenShift = false;
      ShiftModel? lastClosedShiftBeforeRef;

      for (final s in driverShifts) {
        final isOpen = s.status.trim().toLowerCase() == 'activa' && s.endTime == null;
        if (isOpen && !s.startTime.isAfter(fechaProgramada)) {
          hasOpenShift = true;
        }
        final effectiveEnd = _resolveShiftEnd(s, fechaProgramada);
        if (effectiveEnd.isBefore(s.startTime)) continue; // Guarda fechas invertidas (B01A)

        if (!isOpen && s.endTime != null && !s.endTime!.isAfter(fechaProgramada)) {
          if (lastClosedShiftBeforeRef == null ||
              s.endTime!.isAfter(lastClosedShiftBeforeRef.endTime!)) {
            lastClosedShiftBeforeRef = s;
          }
        }

        if (!effectiveEnd.isAfter(window48hStart) || !s.startTime.isBefore(fechaProgramada)) {
          continue;
        }

        final clippedStart = s.startTime.isBefore(window48hStart) ? window48hStart : s.startTime;
        final clippedEnd = effectiveEnd.isAfter(fechaProgramada) ? fechaProgramada : effectiveEnd;
        if (!clippedEnd.isAfter(clippedStart)) continue;

        final segs = s.segmentosActividad;
        if (segs != null && segs.isNotEmpty) {
          for (final seg in segs) {
            if (!seg.fin.isAfter(seg.inicio)) continue;
            if (!seg.fin.isAfter(window48hStart) || !seg.inicio.isBefore(fechaProgramada)) continue;
            final segStart = seg.inicio.isBefore(window48hStart) ? window48hStart : seg.inicio;
            final segEnd = seg.fin.isAfter(fechaProgramada) ? fechaProgramada : seg.fin;
            if (!segEnd.isAfter(segStart)) continue;
            recentSegments.add(ShiftActivitySegment(tipo: seg.tipo, inicio: segStart, fin: segEnd));
            if (seg.tipo != ShiftActivitySegment.descanso && segEnd.isAfter(cycle24hStart)) {
              busyIntervals24h.add((
                start: segStart.isBefore(cycle24hStart) ? cycle24hStart : segStart,
                end: segEnd,
              ));
            }
          }
        } else if (s.horasConduccion != null || s.horasEspera != null || s.horasDescanso != null) {
          final spanMins = clippedEnd.difference(clippedStart).inMinutes;
          final spanH = spanMins / 60.0;
          final esp = (s.horasEspera ?? 0.0).isFinite ? math.max(0.0, s.horasEspera ?? 0.0) : 0.0;
          final desc = (s.horasDescanso ?? 0.0).isFinite ? math.max(0.0, s.horasDescanso ?? 0.0) : 0.0;
          final condRaw = (s.horasConduccion != null && s.horasConduccion!.isFinite)
              ? math.max(0.0, s.horasConduccion!)
              : math.max(0.0, spanH - esp - desc);
          final condClamped = math.min(spanH, condRaw);
          final espClamped = math.min(math.max(0.0, spanH - condClamped), esp);
          final descClamped = math.min(math.max(0.0, spanH - condClamped - espClamped), desc);

          var cursor = clippedStart;
          if (descClamped >= descansoMinimoTras5hHoras) {
            // Si acreditó descanso >= 2h en la jornada, se ubica antes del último bloque de conducción
            final descEnd = cursor.add(Duration(minutes: (descClamped * 60).round()));
            if (descEnd.isAfter(cursor)) {
              recentSegments.add(ShiftActivitySegment(
                tipo: ShiftActivitySegment.descanso,
                inicio: cursor,
                fin: descEnd,
              ));
              cursor = descEnd;
            }
          }
          if (espClamped > 0) {
            final espEnd = cursor.add(Duration(minutes: (espClamped * 60).round()));
            final boundedEnd = espEnd.isAfter(clippedEnd) ? clippedEnd : espEnd;
            if (boundedEnd.isAfter(cursor)) {
              recentSegments.add(ShiftActivitySegment(
                tipo: ShiftActivitySegment.espera,
                inicio: cursor,
                fin: boundedEnd,
              ));
              if (boundedEnd.isAfter(cycle24hStart)) {
                busyIntervals24h.add((
                  start: cursor.isBefore(cycle24hStart) ? cycle24hStart : cursor,
                  end: boundedEnd,
                ));
              }
              cursor = boundedEnd;
            }
          }
          if (condClamped > 0) {
            final condEnd = cursor.add(Duration(minutes: (condClamped * 60).round()));
            final boundedEnd = condEnd.isAfter(clippedEnd) ? clippedEnd : condEnd;
            if (boundedEnd.isAfter(cursor)) {
              recentSegments.add(ShiftActivitySegment(
                tipo: ShiftActivitySegment.conduccion,
                inicio: cursor,
                fin: boundedEnd,
              ));
              if (boundedEnd.isAfter(cycle24hStart)) {
                busyIntervals24h.add((
                  start: cursor.isBefore(cycle24hStart) ? cycle24hStart : cursor,
                  end: boundedEnd,
                ));
              }
              cursor = boundedEnd;
            }
          }
          if (descClamped > 0 && descClamped < descansoMinimoTras5hHoras && clippedEnd.isAfter(cursor)) {
            recentSegments.add(ShiftActivitySegment(
              tipo: ShiftActivitySegment.descanso,
              inicio: cursor,
              fin: clippedEnd,
            ));
          }
        } else {
          // Jornada histórica sin desglose: todo el bloque cuenta conservadoramente como conducción
          usaSupuestoConservador = true;
          recentSegments.add(ShiftActivitySegment(
            tipo: ShiftActivitySegment.conduccion,
            inicio: clippedStart,
            fin: clippedEnd,
          ));
          if (clippedEnd.isAfter(cycle24hStart)) {
            busyIntervals24h.add((
              start: clippedStart.isBefore(cycle24hStart) ? cycle24hStart : clippedStart,
              end: clippedEnd,
            ));
          }
        }
      }

      // Evaluar conducción continua máx. 5 h sin pausa mínima de 2 h
      recentSegments.sort((a, b) => a.inicio.compareTo(b.inicio));
      double runningDrivingHours = 0.0;
      double consecutiveRestHours = 0.0;
      DateTime? prevSegEnd;

      for (final seg in recentSegments) {
        if (prevSegEnd != null && seg.inicio.isAfter(prevSegEnd)) {
          final gapH = seg.inicio.difference(prevSegEnd).inMinutes / 60.0;
          consecutiveRestHours += gapH;
          if (consecutiveRestHours >= descansoMinimoTras5hHoras - 0.001) {
            runningDrivingHours = 0.0;
          }
        }

        if (seg.tipo == ShiftActivitySegment.descanso) {
          consecutiveRestHours += seg.durationHours;
          if (consecutiveRestHours >= descansoMinimoTras5hHoras - 0.001) {
            runningDrivingHours = 0.0;
          }
        } else if (seg.tipo == ShiftActivitySegment.conduccion) {
          consecutiveRestHours = 0.0;
          runningDrivingHours += seg.durationHours;
        } else {
          // ESPERA: tiempo a disposición del empleador, interrumpe descanso pero no suma conducción
          consecutiveRestHours = 0.0;
        }

        if (prevSegEnd == null || seg.fin.isAfter(prevSegEnd)) {
          prevSegEnd = seg.fin;
        }
      }

      if (prevSegEnd != null && fechaProgramada.isAfter(prevSegEnd)) {
        final tailGapH = fechaProgramada.difference(prevSegEnd).inMinutes / 60.0;
        consecutiveRestHours += tailGapH;
        if (consecutiveRestHours >= descansoMinimoTras5hHoras - 0.001) {
          runningDrivingHours = 0.0;
        }
      }

      final double horasConduccionContinua = runningDrivingHours;
      final bool excedeConduccionContinua5h =
          horasConduccionContinua >= topeConduccionContinuaHoras - 0.001;

      // Evaluar descanso mínimo ininterrumpido de 8 h en ciclo de 24 h
      double? descansoDesdeUltimoCierre;
      if (hasOpenShift) {
        descansoDesdeUltimoCierre = 0.0;
      } else if (lastClosedShiftBeforeRef != null) {
        final diffMin = fechaProgramada.difference(lastClosedShiftBeforeRef.endTime!).inMinutes;
        descansoDesdeUltimoCierre = diffMin <= 0 ? 0.0 : diffMin / 60.0;
      }

      double? descansoIninterrumpido24h;
      if (busyIntervals24h.isNotEmpty) {
        busyIntervals24h.sort((a, b) => a.start.compareTo(b.start));
        final merged = <({DateTime start, DateTime end})>[];
        for (final iv in busyIntervals24h) {
          if (merged.isEmpty || iv.start.isAfter(merged.last.end)) {
            merged.add(iv);
          } else if (iv.end.isAfter(merged.last.end)) {
            merged[merged.length - 1] = (start: merged.last.start, end: iv.end);
          }
        }

        double maxRest = 0.0;
        final leadGap = merged.first.start.difference(cycle24hStart).inMinutes / 60.0;
        if (leadGap > maxRest) maxRest = leadGap;
        for (int i = 0; i < merged.length - 1; i++) {
          final midGap = merged[i + 1].start.difference(merged[i].end).inMinutes / 60.0;
          if (midGap > maxRest) maxRest = midGap;
        }
        final tailGap = fechaProgramada.difference(merged.last.end).inMinutes / 60.0;
        if (tailGap > maxRest) maxRest = tailGap;
        descansoIninterrumpido24h = maxRest;
      } else if (driverShifts.isNotEmpty) {
        descansoIninterrumpido24h = 24.0;
      }

      // Verificar también el ciclo tras una jornada completa (>= 8 h) recién cerrada
      final double? lastShiftDurationH = (lastClosedShiftBeforeRef != null &&
              lastClosedShiftBeforeRef.endTime != null)
          ? lastClosedShiftBeforeRef.endTime!
                  .difference(lastClosedShiftBeforeRef.startTime)
                  .inMinutes /
              60.0
          : null;
      final bool deficitTrasJornadaCompleta = lastShiftDurationH != null &&
          lastShiftDurationH >= descansoMinimoEn24hHoras &&
          descansoDesdeUltimoCierre != null &&
          descansoDesdeUltimoCierre < descansoMinimoEn24hHoras - 0.001;

      final bool deficitCiclo24h = (descansoIninterrumpido24h != null &&
              descansoIninterrumpido24h < descansoMinimoEn24hHoras - 0.001) ||
          deficitTrasJornadaCompleta ||
          hasOpenShift;

      final double? descansoHorasEfectivo;
      if (hasOpenShift) {
        descansoHorasEfectivo = 0.0;
      } else if (descansoIninterrumpido24h != null && descansoDesdeUltimoCierre != null) {
        descansoHorasEfectivo = deficitTrasJornadaCompleta
            ? math.min(descansoIninterrumpido24h, descansoDesdeUltimoCierre)
            : descansoIninterrumpido24h;
      } else {
        descansoHorasEfectivo = descansoIninterrumpido24h ?? descansoDesdeUltimoCierre;
      }

      // 3) Días consecutivos trabajados hasta la fecha programada (acotado a maxDays = 62 · B01A)
      //    Un turno nocturno único <= 16h que cruza medianoche imputa solo a su día de inicio (CNT-017).
      const maxDays = maxDaysWindow;
      final minWindowDate = DateTime(refDateOnly.year, refDateOnly.month, refDateOnly.day - (maxDays - 1));
      final maxWindowDate = refDateOnly;
      final workedDays = <DateTime>{};
      for (final s in driverShifts) {
        final endRaw = s.endTime ?? s.startTime;
        if (endRaw.isBefore(s.startTime)) continue; // Guarda fechas invertidas (B01A)

        final startD = DateTime(s.startTime.year, s.startTime.month, s.startTime.day);
        var endD = DateTime(endRaw.year, endRaw.month, endRaw.day);
        if (endD.isBefore(startD)) continue;

        final nextCalendarDay = DateTime(startD.year, startD.month, startD.day + 1);
        final bool isSingleOvernightShift = endD == nextCalendarDay &&
            endRaw.difference(s.startTime) <= const Duration(hours: 16);
        if (isSingleOvernightShift) {
          endD = startD;
        }

        if (endD.isBefore(minWindowDate) || startD.isAfter(maxWindowDate)) continue;

        final clampedStart = startD.isBefore(minWindowDate) ? minWindowDate : startD;
        final clampedEnd = endD.isAfter(maxWindowDate) ? maxWindowDate : endD;
        var cur = clampedStart;
        var daysIterated = 0;
        while (!cur.isAfter(clampedEnd) && daysIterated < maxDays) {
          workedDays.add(cur);
          cur = DateTime(cur.year, cur.month, cur.day + 1);
          daysIterated++;
        }
      }

      int diasContinuos = 0;
      var cursor = workedDays.contains(refDateOnly)
          ? refDateOnly
          : DateTime(refDateOnly.year, refDateOnly.month, refDateOnly.day - 1);
      while (workedDays.contains(cursor) && diasContinuos < maxDays) {
        diasContinuos++;
        cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
      }

      final advertencias = <String>[];
      if (excedeConduccionContinua5h) {
        advertencias.add(
          'Conducción continua ${horasConduccionContinua.toStringAsFixed(1)}h '
          '(>= 5h sin descanso mínimo 2h · Art. 25 bis)',
        );
      }
      if (deficitCiclo24h) {
        final dispRest = (descansoHorasEfectivo ?? 0.0).toStringAsFixed(1);
        advertencias.add('Descanso ininterrumpido ${dispRest}h en ciclo 24h (< 8h Art. 25 bis)');
      }
      if (horasConduccionMes >= topeConduccionMensualHoras) {
        advertencias.add(
          'Conducción mensual ${horasConduccionMes.toStringAsFixed(1)}h (>= 180h Art. 25 bis)',
        );
      }
      if (horasEsperaMes > topeEsperaMensualHoras) {
        advertencias.add(
          'Tiempos de espera mensuales ${horasEsperaMes.toStringAsFixed(1)}h (> 88h Art. 25 bis)',
        );
      }
      if (diasContinuos >= 6) {
        advertencias.add('$diasContinuos días continuos trabajados (>= 6)');
      }

      results.add(DriverAvailabilityStatus(
        driver: driver,
        bloqueadoPorAusencia: bloqueadoPorAusencia,
        motivoAusencia: motivoAusencia,
        fechaRetorno: fechaRetorno,
        descansoHoras: descansoHorasEfectivo,
        descansoIninterrumpido24h: descansoIninterrumpido24h,
        horasMes: horasConduccionMes,
        horasConduccionMes: horasConduccionMes,
        horasEsperaMes: horasEsperaMes,
        horasDescansoMes: horasDescansoMes,
        horasConduccionContinua: horasConduccionContinua,
        excedeConduccionContinua5h: excedeConduccionContinua5h,
        deficitDescanso24h: deficitCiclo24h,
        usaSupuestoConservadorSinDesglose: usaSupuestoConservador,
        notaSupuestoConservador: usaSupuestoConservador ? notaSupuestoConservadorTexto : null,
        diasContinuos: diasContinuos,
        advertencias: advertencias,
        bloqueadoPorNorma: advertencias.isNotEmpty && exigirArt25BisEstricto,
      ));
    }

    results.sort((a, b) {
      if (a.bloqueado != b.bloqueado) return a.bloqueado ? 1 : -1;
      if (a.tieneAdvertencia != b.tieneAdvertencia) return a.tieneAdvertencia ? 1 : -1;
      return a.driver.nombre.toLowerCase().compareTo(b.driver.nombre.toLowerCase());
    });
    return results;
  }

  /// Evalúa si una fecha/hora cae en el bloque horario filtrado ('todos' | 'am' | 'pm' | 'noche').
  static bool matchesTurnBlock(DateTime dt, String turnFilter) {
    final h = dt.hour;
    return switch (turnFilter) {
      'am' => h >= 6 && h < 14,
      'pm' => h >= 14 && h < 22,
      'noche' => h >= 22 || h < 6,
      _ => true,
    };
  }

  /// Detecta conflictos horarios cuando dos servicios del día comparten tractocamión o conductor
  /// dentro de una ventana de solapamiento (por defecto 3 horas).
  static Map<String, List<String>> detectScheduleConflicts(
    List<TripModel> dayTrips, {
    int overlapWindowMinutes = 180,
  }) {
    final conflicts = <String, List<String>>{};
    final active = dayTrips.where((t) {
      final s = t.status.trim().toLowerCase();
      return s != 'cancelado' && s != 'borrador';
    }).toList();

    for (int i = 0; i < active.length; i++) {
      for (int j = i + 1; j < active.length; j++) {
        final a = active[i];
        final b = active[j];
        final timeA = a.fechaProgramada ?? a.startDate;
        final timeB = b.fechaProgramada ?? b.startDate;
        final diffMin = timeA.difference(timeB).inMinutes.abs();
        if (diffMin >= overlapWindowMinutes) continue;

        final plateA = _normPlate(a.vehicleId);
        final plateB = _normPlate(b.vehicleId);
        if (plateA.isNotEmpty && plateA == plateB) {
          conflicts.putIfAbsent(a.id, () => []).add('Conflicto de unidad ($plateA)');
          conflicts.putIfAbsent(b.id, () => []).add('Conflicto de unidad ($plateB)');
        }
        if (a.idChofer.isNotEmpty && a.idChofer == b.idChofer) {
          conflicts.putIfAbsent(a.id, () => []).add('Conflicto de conductor');
          conflicts.putIfAbsent(b.id, () => []).add('Conflicto de conductor');
        }
      }
    }
    return conflicts;
  }
}
