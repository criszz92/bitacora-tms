import 'package:flutter/foundation.dart';

/// Etiqueta obligatoria para toda constante legal/tributaria/laboral semilla (`CNT-004`, `CNT-037`).
const String kFiscalVerificationTag =
    '[VERIFICAR CON CONTADOR / SII / DT / PREVIRED]';

/// Tramo parametrizable de recuperación IEPD conforme a Ley N° 19.764 (`CNT-004`).
///
/// Las ventas anuales del giro en Chile se miden en UF según el Art. 2° de la Ley 19.764
/// (y se permite además almacenar tope en UTM si un contador configura conversión referencial).
/// Ningún porcentaje ni umbral es definitivo: deben verificarse con contador/SII.
class Ley19764Bracket {
  final String id;
  final double? maxVentasAnualesUtm;
  final double? maxVentasAnualesUf;
  final double porcentajeRecuperacion;
  final String etiqueta;

  const Ley19764Bracket({
    required this.id,
    this.maxVentasAnualesUtm,
    this.maxVentasAnualesUf,
    required this.porcentajeRecuperacion,
    required this.etiqueta,
  });

  factory Ley19764Bracket.fromMap(Map<String, dynamic> map) {
    final pct = (map['porcentajeRecuperacion'] as num?)?.toDouble() ?? 0.0;
    return Ley19764Bracket(
      id: (map['id'] ?? 'tramo_${pct.toString().replaceAll('.', '_')}').toString(),
      maxVentasAnualesUtm: (map['maxVentasAnualesUtm'] as num?)?.toDouble(),
      maxVentasAnualesUf: (map['maxVentasAnualesUf'] as num?)?.toDouble(),
      porcentajeRecuperacion: pct,
      etiqueta: (map['etiqueta'] ?? '$pct% $kFiscalVerificationTag').toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      if (maxVentasAnualesUtm != null) 'maxVentasAnualesUtm': maxVentasAnualesUtm,
      if (maxVentasAnualesUf != null) 'maxVentasAnualesUf': maxVentasAnualesUf,
      'porcentajeRecuperacion': porcentajeRecuperacion,
      'etiqueta': etiqueta,
    };
  }

  Ley19764Bracket copyWith({
    String? id,
    double? maxVentasAnualesUtm,
    bool clearMaxVentasAnualesUtm = false,
    double? maxVentasAnualesUf,
    bool clearMaxVentasAnualesUf = false,
    double? porcentajeRecuperacion,
    String? etiqueta,
  }) {
    return Ley19764Bracket(
      id: id ?? this.id,
      maxVentasAnualesUtm: clearMaxVentasAnualesUtm
          ? null
          : (maxVentasAnualesUtm ?? this.maxVentasAnualesUtm),
      maxVentasAnualesUf: clearMaxVentasAnualesUf
          ? null
          : (maxVentasAnualesUf ?? this.maxVentasAnualesUf),
      porcentajeRecuperacion:
          porcentajeRecuperacion ?? this.porcentajeRecuperacion,
      etiqueta: etiqueta ?? this.etiqueta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Ley19764Bracket &&
        other.id == id &&
        other.maxVentasAnualesUtm == maxVentasAnualesUtm &&
        other.maxVentasAnualesUf == maxVentasAnualesUf &&
        other.porcentajeRecuperacion == porcentajeRecuperacion &&
        other.etiqueta == etiqueta;
  }

  @override
  int get hashCode => Object.hash(
        id,
        maxVentasAnualesUtm,
        maxVentasAnualesUf,
        porcentajeRecuperacion,
        etiqueta,
      );
}

/// Conjunto de parámetros tributarios y laborales vigentes desde [vigenciaDesde] (`CNT-037`).
///
/// Todos los valores semilla son estrictamente referenciales y editables en Firestore.
class FiscalParameterSet {
  final DateTime vigenciaDesde;
  final double ivaRate;
  final double ppmDefaultRate;
  final List<Ley19764Bracket> tramosLey19764;
  final double iepdBaseUtmPorM3;
  final double immClp;
  final double gratificacionTopeMeses;
  final double sisRate;
  final double mutualBaseRate;
  final String notaVerificacion;

  const FiscalParameterSet({
    required this.vigenciaDesde,
    this.ivaRate = 0.19,
    this.ppmDefaultRate = 1.5,
    this.tramosLey19764 = const [],
    this.iepdBaseUtmPorM3 = 1.5,
    this.immClp = 553553.0,
    this.gratificacionTopeMeses = 4.75,
    this.sisRate = 3.5,
    this.mutualBaseRate = 3.48,
    this.notaVerificacion = kFiscalVerificationTag,
  });

  String get vigenciaDesdeKey =>
      '${vigenciaDesde.year.toString().padLeft(4, '0')}-${vigenciaDesde.month.toString().padLeft(2, '0')}-${vigenciaDesde.day.toString().padLeft(2, '0')}';

  DateTime get vigenciaDesdeDateOnly =>
      DateTime(vigenciaDesde.year, vigenciaDesde.month, vigenciaDesde.day);

  factory FiscalParameterSet.fromMap(Map<String, dynamic> map) {
    final rawDate = map['vigenciaDesde']?.toString() ?? '';
    final parsedDate = DateTime.tryParse(rawDate) ?? DateTime(2026, 1, 1);

    final rawTramos = map['tramosLey19764'];
    final List<Ley19764Bracket> tramos = [];
    if (rawTramos is List) {
      for (final item in rawTramos) {
        if (item is Map) {
          tramos.add(Ley19764Bracket.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }

    return FiscalParameterSet(
      vigenciaDesde: DateTime(parsedDate.year, parsedDate.month, parsedDate.day),
      ivaRate: (map['ivaRate'] as num?)?.toDouble() ?? 0.19,
      ppmDefaultRate: (map['ppmDefaultRate'] as num?)?.toDouble() ?? 1.5,
      tramosLey19764: tramos.isNotEmpty
          ? tramos
          : FiscalParametersCatalog.defaultSeedBrackets(),
      iepdBaseUtmPorM3: (map['iepdBaseUtmPorM3'] as num?)?.toDouble() ?? 1.5,
      immClp: (map['immClp'] as num?)?.toDouble() ?? 553553.0,
      gratificacionTopeMeses:
          (map['gratificacionTopeMeses'] as num?)?.toDouble() ?? 4.75,
      sisRate: (map['sisRate'] as num?)?.toDouble() ?? 3.5,
      mutualBaseRate: (map['mutualBaseRate'] as num?)?.toDouble() ?? 3.48,
      notaVerificacion:
          (map['notaVerificacion']?.toString().trim().isNotEmpty == true)
              ? map['notaVerificacion'].toString().trim()
              : kFiscalVerificationTag,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'vigenciaDesde': vigenciaDesdeKey,
      'ivaRate': ivaRate,
      'ppmDefaultRate': ppmDefaultRate,
      'tramosLey19764': tramosLey19764.map((b) => b.toMap()).toList(),
      'iepdBaseUtmPorM3': iepdBaseUtmPorM3,
      'immClp': immClp,
      'gratificacionTopeMeses': gratificacionTopeMeses,
      'sisRate': sisRate,
      'mutualBaseRate': mutualBaseRate,
      'notaVerificacion': notaVerificacion,
    };
  }

  FiscalParameterSet copyWith({
    DateTime? vigenciaDesde,
    double? ivaRate,
    double? ppmDefaultRate,
    List<Ley19764Bracket>? tramosLey19764,
    double? iepdBaseUtmPorM3,
    double? immClp,
    double? gratificacionTopeMeses,
    double? sisRate,
    double? mutualBaseRate,
    String? notaVerificacion,
  }) {
    return FiscalParameterSet(
      vigenciaDesde: vigenciaDesde ?? this.vigenciaDesde,
      ivaRate: ivaRate ?? this.ivaRate,
      ppmDefaultRate: ppmDefaultRate ?? this.ppmDefaultRate,
      tramosLey19764: tramosLey19764 ?? this.tramosLey19764,
      iepdBaseUtmPorM3: iepdBaseUtmPorM3 ?? this.iepdBaseUtmPorM3,
      immClp: immClp ?? this.immClp,
      gratificacionTopeMeses:
          gratificacionTopeMeses ?? this.gratificacionTopeMeses,
      sisRate: sisRate ?? this.sisRate,
      mutualBaseRate: mutualBaseRate ?? this.mutualBaseRate,
      notaVerificacion: notaVerificacion ?? this.notaVerificacion,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FiscalParameterSet &&
        other.vigenciaDesdeKey == vigenciaDesdeKey &&
        other.ivaRate == ivaRate &&
        other.ppmDefaultRate == ppmDefaultRate &&
        listEquals(other.tramosLey19764, tramosLey19764) &&
        other.iepdBaseUtmPorM3 == iepdBaseUtmPorM3 &&
        other.immClp == immClp &&
        other.gratificacionTopeMeses == gratificacionTopeMeses &&
        other.sisRate == sisRate &&
        other.mutualBaseRate == mutualBaseRate &&
        other.notaVerificacion == notaVerificacion;
  }

  @override
  int get hashCode => Object.hash(
        vigenciaDesdeKey,
        ivaRate,
        ppmDefaultRate,
        Object.hashAll(tramosLey19764),
        iepdBaseUtmPorM3,
        immClp,
        gratificacionTopeMeses,
        sisRate,
        mutualBaseRate,
        notaVerificacion,
      );
}

/// Catálogo versionado por fecha de vigencia de parámetros tributarios y laborales (`CNT-037`).
///
/// Se almacena bajo un único campo anidado (`parametrosFiscales`) en `configuraciones_empresa`.
class FiscalParametersCatalog {
  final List<FiscalParameterSet> vigencias;
  final String? selectedLey19764TramoId;
  final String notaVerificacion;

  const FiscalParametersCatalog({
    required this.vigencias,
    this.selectedLey19764TramoId,
    this.notaVerificacion =
        'Valores semilla referenciales — $kFiscalVerificationTag',
  });

  /// Tramos semilla Ley 19.764 (`0 / 31 / 52,5 / 70 / 80%`).
  /// Todos marcados explícitamente para verificación con Contador / SII.
  static List<Ley19764Bracket> defaultSeedBrackets() {
    return const [
      Ley19764Bracket(
        id: 'tramo_0',
        maxVentasAnualesUf: 0.0,
        maxVentasAnualesUtm: 0.0,
        porcentajeRecuperacion: 0.0,
        etiqueta:
            '0% — Sin recuperación / Flota PBV < 3.860 kg $kFiscalVerificationTag',
      ),
      Ley19764Bracket(
        id: 'tramo_80',
        maxVentasAnualesUf: 2400.0,
        porcentajeRecuperacion: 80.0,
        etiqueta:
            '80% — Ventas anuales ≤ 2.400 UF $kFiscalVerificationTag',
      ),
      Ley19764Bracket(
        id: 'tramo_70',
        maxVentasAnualesUf: 6000.0,
        porcentajeRecuperacion: 70.0,
        etiqueta:
            '70% — Ventas > 2.400 y ≤ 6.000 UF $kFiscalVerificationTag',
      ),
      Ley19764Bracket(
        id: 'tramo_52_5',
        maxVentasAnualesUf: 15000.0,
        porcentajeRecuperacion: 52.5,
        etiqueta:
            '52,5% — Ventas > 6.000 y ≤ 15.000/20.000 UF (prórroga) $kFiscalVerificationTag',
      ),
      Ley19764Bracket(
        id: 'tramo_31',
        maxVentasAnualesUf: null,
        maxVentasAnualesUtm: null,
        porcentajeRecuperacion: 31.0,
        etiqueta:
            '31% — Ventas sobre tramo medio $kFiscalVerificationTag',
      ),
    ];
  }

  /// Catálogo semilla referencial editable en Firestore.
  /// Ninguna constante se asume definitiva sin validación de Contador / SII / DT / PreviRed.
  factory FiscalParametersCatalog.defaultSeed({
    String? selectedLey19764TramoId,
  }) {
    final brackets = defaultSeedBrackets();
    return FiscalParametersCatalog(
      selectedLey19764TramoId: selectedLey19764TramoId,
      notaVerificacion:
          'Valores semilla referenciales — $kFiscalVerificationTag',
      vigencias: [
        FiscalParameterSet(
          vigenciaDesde: DateTime(2026, 1, 1),
          ivaRate: 0.19,
          ppmDefaultRate: 1.5,
          tramosLey19764: brackets,
          iepdBaseUtmPorM3: 1.5,
          immClp: 539000.0,
          gratificacionTopeMeses: 4.75,
          sisRate: 1.49,
          mutualBaseRate: 3.48,
          notaVerificacion:
              'Semilla referencial Ene-2026 — $kFiscalVerificationTag',
        ),
        FiscalParameterSet(
          vigenciaDesde: DateTime(2026, 5, 1),
          ivaRate: 0.19,
          ppmDefaultRate: 1.5,
          tramosLey19764: brackets,
          iepdBaseUtmPorM3: 1.5,
          immClp: 553553.0,
          gratificacionTopeMeses: 4.75,
          sisRate: 1.49,
          mutualBaseRate: 3.48,
          notaVerificacion:
              'Semilla referencial May-2026 (IMM Ley 21.830) — $kFiscalVerificationTag',
        ),
        FiscalParameterSet(
          vigenciaDesde: DateTime(2026, 8, 1),
          ivaRate: 0.19,
          ppmDefaultRate: 1.5,
          tramosLey19764: brackets,
          iepdBaseUtmPorM3: 1.5,
          immClp: 553553.0,
          gratificacionTopeMeses: 4.75,
          sisRate: 3.5,
          mutualBaseRate: 3.48,
          notaVerificacion:
              'Semilla referencial Ago-2026 (Reforma Previsional) — $kFiscalVerificationTag',
        ),
        FiscalParameterSet(
          vigenciaDesde: DateTime(2027, 1, 1),
          ivaRate: 0.19,
          ppmDefaultRate: 1.5,
          tramosLey19764: brackets,
          iepdBaseUtmPorM3: 1.5,
          immClp: 553553.0,
          gratificacionTopeMeses: 4.75,
          sisRate: 3.5,
          mutualBaseRate: 3.48,
          notaVerificacion:
              'Semilla referencial Ene-2027 (actualizar IPC/IMM/prórrogas) — $kFiscalVerificationTag',
        ),
      ],
    );
  }

  /// Selecciona determinísticamente la vigencia más reciente con `vigenciaDesde <= date`.
  /// Si [date] es anterior a todas las vigencias registradas, retorna la más antigua ordenada.
  FiscalParameterSet resolveForDate(DateTime date) {
    final source = vigencias.isNotEmpty
        ? vigencias
        : FiscalParametersCatalog.defaultSeed().vigencias;
    final sorted = List<FiscalParameterSet>.from(source)
      ..sort(
        (a, b) => a.vigenciaDesdeDateOnly.compareTo(b.vigenciaDesdeDateOnly),
      );
    final target = DateTime(date.year, date.month, date.day);

    FiscalParameterSet? match;
    for (final v in sorted) {
      if (!v.vigenciaDesdeDateOnly.isAfter(target)) {
        match = v;
      } else {
        break;
      }
    }
    return match ?? sorted.first;
  }

  /// Busca el tramo Ley 19.764 seleccionado por la empresa en la vigencia aplicable a [date].
  /// Retorna `null` si la empresa no tiene tramo seleccionado.
  Ley19764Bracket? resolveSelectedBracket(DateTime date) {
    final id = selectedLey19764TramoId?.trim();
    if (id == null || id.isEmpty) return null;
    final activeSet = resolveForDate(date);
    for (final b in activeSet.tramosLey19764) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// Busca el ID de tramo correspondiente a un porcentaje configurado (para migración/UI).
  String? findBracketIdByPercentage(double percentage, DateTime date) {
    final activeSet = resolveForDate(date);
    for (final b in activeSet.tramosLey19764) {
      if ((b.porcentajeRecuperacion - percentage).abs() < 0.05) {
        return b.id;
      }
    }
    return null;
  }

  factory FiscalParametersCatalog.fromMap(Map<String, dynamic> map) {
    final List<FiscalParameterSet> parsed = [];
    final rawList = map['vigencias'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          parsed.add(
            FiscalParameterSet.fromMap(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final rawTramoId = map['selectedLey19764TramoId']?.toString().trim();
    return FiscalParametersCatalog(
      vigencias: parsed.isNotEmpty
          ? parsed
          : FiscalParametersCatalog.defaultSeed().vigencias,
      selectedLey19764TramoId:
          (rawTramoId != null && rawTramoId.isNotEmpty) ? rawTramoId : null,
      notaVerificacion:
          (map['notaVerificacion']?.toString().trim().isNotEmpty == true)
              ? map['notaVerificacion'].toString().trim()
              : 'Valores semilla referenciales — $kFiscalVerificationTag',
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'vigencias': vigencias.map((v) => v.toMap()).toList(),
      if (selectedLey19764TramoId != null &&
          selectedLey19764TramoId!.trim().isNotEmpty)
        'selectedLey19764TramoId': selectedLey19764TramoId!.trim(),
      'notaVerificacion': notaVerificacion,
    };
  }

  FiscalParametersCatalog copyWith({
    List<FiscalParameterSet>? vigencias,
    String? selectedLey19764TramoId,
    bool clearSelectedLey19764TramoId = false,
    String? notaVerificacion,
  }) {
    return FiscalParametersCatalog(
      vigencias: vigencias ?? this.vigencias,
      selectedLey19764TramoId: clearSelectedLey19764TramoId
          ? null
          : (selectedLey19764TramoId ?? this.selectedLey19764TramoId),
      notaVerificacion: notaVerificacion ?? this.notaVerificacion,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FiscalParametersCatalog &&
        listEquals(other.vigencias, vigencias) &&
        other.selectedLey19764TramoId == selectedLey19764TramoId &&
        other.notaVerificacion == notaVerificacion;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(vigencias),
        selectedLey19764TramoId,
        notaVerificacion,
      );
}

