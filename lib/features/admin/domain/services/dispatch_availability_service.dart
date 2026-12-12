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
  final double horasMes;
  final int diasContinuos;
  final List<String> advertencias;
  final bool bloqueadoPorNorma;

  const DriverAvailabilityStatus({
    required this.driver,
    required this.bloqueadoPorAusencia,
    this.motivoAusencia,
    this.fechaRetorno,
    this.descansoHoras,
    required this.horasMes,
    required this.diasContinuos,
    required this.advertencias,
    required this.bloqueadoPorNorma,
  });

  bool get tieneAdvertencia => advertencias.isNotEmpty;
  bool get bloqueado => bloqueadoPorAusencia || bloqueadoPorNorma;
}

/// Motor puro de disponibilidad de flota, ordenamiento de unidades y cumplimiento Art. 25 bis.
class DispatchAvailabilityService {
  static String _normPlate(String? raw) =>
      (raw ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static bool _isTripActive(TripModel t) {
    final s = t.status.trim().toLowerCase();
    return s == 'en ruta' || s == 'en tránsito' || s == 'en transito';
  }

  /// Clasifica los tractocamiones de la empresa y los ordena inteligentemente según el conductor elegido:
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
    for (final v in vehicles.where((u) => u.isTractocamion)) {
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
    final trailers = vehicles.where((v) => v.isSemirremolque && v.estadoOperativo == 'disponible').toList();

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

  /// Evalúa ausencias laborales y cumplimiento Art. 25 bis sobre las jornadas en memoria.
  static List<DriverAvailabilityStatus> evaluateDrivers({
    required List<UserModel> drivers,
    required List<ShiftModel> shifts,
    required DateTime fechaProgramada,
    required bool exigirArt25BisEstricto,
  }) {
    final refDateOnly = DateTime(fechaProgramada.year, fechaProgramada.month, fechaProgramada.day);
    final now = DateTime.now();

    final results = <DriverAvailabilityStatus>[];
    for (final driver in drivers) {
      bool bloqueadoPorAusencia = false;
      String? motivoAusencia;
      DateTime? fechaRetorno;

      if (driver.estadoLaboral != 'activo' &&
          driver.ausenciaDesde != null &&
          driver.ausenciaHasta != null) {
        final desde = DateTime(
          driver.ausenciaDesde!.year,
          driver.ausenciaDesde!.month,
          driver.ausenciaDesde!.day,
        );
        final hasta = DateTime(
          driver.ausenciaHasta!.year,
          driver.ausenciaHasta!.month,
          driver.ausenciaHasta!.day,
        );
        if (!refDateOnly.isBefore(desde) && !refDateOnly.isAfter(hasta)) {
          bloqueadoPorAusencia = true;
          final tipoLabel = switch (driver.estadoLaboral) {
            'vacaciones' => 'Vacaciones',
            'licencia_medica' => 'Licencia Médica',
            'permiso' => 'Permiso',
            _ => driver.estadoLaboral,
          };
          motivoAusencia = (driver.motivoAusencia?.trim().isNotEmpty == true)
              ? '$tipoLabel · ${driver.motivoAusencia!.trim()}'
              : tipoLabel;
          fechaRetorno = hasta.add(const Duration(days: 1));
        }
      }

      final driverShifts = shifts.where((s) => s.idChofer == driver.uid).toList()
        ..sort((a, b) => b.startTime.compareTo(a.startTime));

      // 1) Horas acumuladas en el mes calendario de fechaProgramada
      double horasMes = 0.0;
      for (final s in driverShifts) {
        if (s.startTime.year == fechaProgramada.year && s.startTime.month == fechaProgramada.month) {
          final end = s.endTime ?? (s.status.toLowerCase() == 'activa' ? now : s.startTime);
          final mins = end.difference(s.startTime).inMinutes;
          if (mins > 0) horasMes += mins / 60.0;
        }
      }

      // 2) Descanso continuo desde último cierre de jornada hasta fechaProgramada
      double? descansoHoras;
      final hasOpenShift = driverShifts.any((s) => s.status.toLowerCase() == 'activa' && s.endTime == null);
      if (hasOpenShift) {
        descansoHoras = 0.0;
      } else {
        final closedShifts = driverShifts.where((s) => s.endTime != null).toList()
          ..sort((a, b) => b.endTime!.compareTo(a.endTime!));
        if (closedShifts.isNotEmpty) {
          final lastEnd = closedShifts.first.endTime!;
          final diffMin = fechaProgramada.difference(lastEnd).inMinutes;
          descansoHoras = diffMin <= 0 ? 0.0 : diffMin / 60.0;
        }
      }

      // 3) Días consecutivos trabajados hasta la fecha programada (acotado a maxDays = 62)
      const maxDays = 62;
      final minWindowDate = DateTime(refDateOnly.year, refDateOnly.month, refDateOnly.day - (maxDays - 1));
      final maxWindowDate = refDateOnly;
      final workedDays = <DateTime>{};
      for (final s in driverShifts) {
        final startD = DateTime(s.startTime.year, s.startTime.month, s.startTime.day);
        final endRaw = s.endTime ?? s.startTime;
        final endD = DateTime(endRaw.year, endRaw.month, endRaw.day);
        if (endD.isBefore(startD)) continue;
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
      if (descansoHoras != null && descansoHoras < 8.0) {
        advertencias.add('Descanso ${descansoHoras.toStringAsFixed(1)}h (< 8h Art. 25 bis)');
      }
      if (horasMes >= 180.0) {
        advertencias.add('Jornada mensual ${horasMes.toStringAsFixed(0)}h (>= 180h)');
      }
      if (diasContinuos >= 6) {
        advertencias.add('$diasContinuos días continuos trabajados (>= 6)');
      }

      results.add(DriverAvailabilityStatus(
        driver: driver,
        bloqueadoPorAusencia: bloqueadoPorAusencia,
        motivoAusencia: motivoAusencia,
        fechaRetorno: fechaRetorno,
        descansoHoras: descansoHoras,
        horasMes: horasMes,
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

