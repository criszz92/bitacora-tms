import 'dart:math' as math;
import '../models/client_tariff_model.dart';

/// Condiciones comerciales efectivas resueltas por herencia limpia (`Cliente` → `Tramo`).
class ResolvedCommercialConditions {
  final TariffCommercialConditions conditions;
  final bool isTramoOverride;

  const ResolvedCommercialConditions({
    required this.conditions,
    required this.isTramoOverride,
  });

  String get sourceLabel =>
      isTramoOverride ? 'Override del tramo' : 'Regla global del cliente';
}

/// Resultado determinista de cálculo de Sobre-estadía (Demurrage).
class SobreEstadiaCalculationResult {
  final double horasTotales;
  final double horasLibres;
  final double horasFacturables;
  final double montoPorHoraClp;
  final double totalClp;
  final String tipoCalculo;
  final bool isTramoOverride;

  const SobreEstadiaCalculationResult({
    required this.horasTotales,
    required this.horasLibres,
    required this.horasFacturables,
    required this.montoPorHoraClp,
    required this.totalClp,
    required this.tipoCalculo,
    required this.isTramoOverride,
  });
}

/// Resultado determinista de cálculo para Falso Posicionamiento o Falso Flete.
/// Ambos conceptos **reemplazan** la tarifa flete normal del viaje (jamás se agregan encima).
class FalsoTariffCalculationResult {
  final String concepto;
  final double tarifaFleteBaseOriginal;
  final double tarifaReemplazoClp;
  final bool replacesBaseFreight;
  final String tipoCalculo;
  final double valorConfigurado;
  final bool isTramoOverride;

  const FalsoTariffCalculationResult({
    required this.concepto,
    required this.tarifaFleteBaseOriginal,
    required this.tarifaReemplazoClp,
    this.replacesBaseFreight = true,
    required this.tipoCalculo,
    required this.valorConfigurado,
    required this.isTramoOverride,
  });
}

/// Escenarios de facturación comercial de un servicio.
enum CommercialTariffScenario {
  normal,
  falsoPosicionamiento,
  falsoFlete,
}

/// Servicio puro API-First para resolver herencia y calcular Sobre-estadía,
/// Falso Posicionamiento y Falso Flete (Ola 2 · Bloque 4D, Blueprint Sección 8.4.3).
///
/// Reglas inquebrantables:
/// 1. Herencia limpia sin doble cobro: si el tramo define `condicionesComercialesOverride`,
///    **reemplaza por completo** la regla global del cliente (jamás se suman).
/// 2. Interruptor único mutuamente excluyente: `$ CLP` o `% del flete inicial`.
/// 3. Falso Posicionamiento y Falso Flete **reemplazan** la tarifa flete normal del viaje.
/// 4. Todo porcentaje (`%`) se aplica **una sola vez estrictamente sobre la Tarifa Flete base**
///    (excluyendo peajes y cualquier otro recargo).
class TariffCommercialRulesService {
  static const String mandatorySinglePercentLegend =
      'Regla comercial: Falso Posicionamiento y Falso Flete reemplazan la tarifa flete normal '
      'del viaje (no se suman encima). Todo porcentaje (%) se aplica una sola vez estrictamente '
      'sobre la Tarifa Flete base (excluyendo peajes y otros recargos).';

  static const String overrideReplacementLegend =
      'Herencia limpia: si activas reglas propias en este tramo, reemplazan por completo '
      'la configuración global del cliente (jamás se suman).';

  /// Resuelve las condiciones vigentes: si el tramo tiene override, reemplaza la regla global.
  static ResolvedCommercialConditions resolveEffectiveConditions({
    required ClientTariffModel client,
    ContractedRouteTariff? tramo,
  }) {
    final tramoOverride = tramo?.condicionesComercialesOverride;
    if (tramoOverride != null) {
      return ResolvedCommercialConditions(
        conditions: tramoOverride,
        isTramoOverride: true,
      );
    }
    return ResolvedCommercialConditions(
      conditions: client.effectiveGlobalConditions,
      isTramoOverride: false,
    );
  }

  static double _cleanNonNegative(double value) =>
      (!value.isFinite || value < 0) ? 0.0 : value;

  static double _applySingleBaseCalculation({
    required double tarifaFleteBase,
    required double configuredValue,
    required bool isPorcentaje,
  }) {
    final base = _cleanNonNegative(tarifaFleteBase);
    final val = _cleanNonNegative(configuredValue);
    if (val <= 0) return 0.0;
    if (isPorcentaje) {
      return (base * (val / 100.0)).roundToDouble();
    }
    return val.roundToDouble();
  }

  /// Calcula la sobre-estadía aplicando horas libres y `$ CLP` o `%` único sobre `tarifaFleteBase`
  /// (excluyendo peajes y cualquier otro recargo).
  static SobreEstadiaCalculationResult calculateSobreEstadia({
    required double tarifaFleteBase,
    required double horasEsperaTotales,
    required ClientTariffModel client,
    ContractedRouteTariff? tramo,
  }) {
    final resolved = resolveEffectiveConditions(client: client, tramo: tramo);
    final cond = resolved.conditions;
    final totales = _cleanNonNegative(horasEsperaTotales);
    final libres = _cleanNonNegative(cond.horasLibresSobreEstadia);
    final facturables = math.max(0.0, totales - libres);

    final montoPorHora = _applySingleBaseCalculation(
      tarifaFleteBase: tarifaFleteBase,
      configuredValue: cond.sobreEstadiaValor,
      isPorcentaje: cond.isPorcentaje,
    );

    final totalClp = (facturables > 0 && montoPorHora > 0)
        ? (montoPorHora * facturables).roundToDouble()
        : 0.0;

    return SobreEstadiaCalculationResult(
      horasTotales: totales,
      horasLibres: libres,
      horasFacturables: double.parse(facturables.toStringAsFixed(2)),
      montoPorHoraClp: montoPorHora,
      totalClp: totalClp,
      tipoCalculo: cond.tipoCalculo,
      isTramoOverride: resolved.isTramoOverride,
    );
  }

  /// Calcula la tarifa de reemplazo para **Falso Posicionamiento**.
  /// Reemplaza la tarifa flete normal del viaje (jamás se suma encima) y aplica `%` una sola vez
  /// estrictamente sobre `tarifaFleteBase`.
  static FalsoTariffCalculationResult calculateFalsoPosicionamiento({
    required double tarifaFleteBase,
    required ClientTariffModel client,
    ContractedRouteTariff? tramo,
  }) {
    final resolved = resolveEffectiveConditions(client: client, tramo: tramo);
    final cond = resolved.conditions;
    final base = _cleanNonNegative(tarifaFleteBase);
    final reemplazo = _applySingleBaseCalculation(
      tarifaFleteBase: base,
      configuredValue: cond.falsoPosicionamientoValor,
      isPorcentaje: cond.isPorcentaje,
    );

    return FalsoTariffCalculationResult(
      concepto: 'Falso Posicionamiento',
      tarifaFleteBaseOriginal: base,
      tarifaReemplazoClp: reemplazo,
      replacesBaseFreight: true,
      tipoCalculo: cond.tipoCalculo,
      valorConfigurado: _cleanNonNegative(cond.falsoPosicionamientoValor),
      isTramoOverride: resolved.isTramoOverride,
    );
  }

  /// Calcula la tarifa de reemplazo para **Falso Flete**.
  /// Reemplaza la tarifa flete normal del viaje (jamás se suma encima) y aplica `%` una sola vez
  /// estrictamente sobre `tarifaFleteBase`.
  static FalsoTariffCalculationResult calculateFalsoFlete({
    required double tarifaFleteBase,
    required ClientTariffModel client,
    ContractedRouteTariff? tramo,
  }) {
    final resolved = resolveEffectiveConditions(client: client, tramo: tramo);
    final cond = resolved.conditions;
    final base = _cleanNonNegative(tarifaFleteBase);
    final reemplazo = _applySingleBaseCalculation(
      tarifaFleteBase: base,
      configuredValue: cond.falsoFleteValor,
      isPorcentaje: cond.isPorcentaje,
    );

    return FalsoTariffCalculationResult(
      concepto: 'Falso Flete',
      tarifaFleteBaseOriginal: base,
      tarifaReemplazoClp: reemplazo,
      replacesBaseFreight: true,
      tipoCalculo: cond.tipoCalculo,
      valorConfigurado: _cleanNonNegative(cond.falsoFleteValor),
      isTramoOverride: resolved.isTramoOverride,
    );
  }

  /// Calcula el monto neto final de flete (+ sobre-estadía en operación normal) según el escenario.
  /// En `falsoPosicionamiento` y `falsoFlete`, la tarifa resultante **reemplaza** la tarifa flete base
  /// (nunca suma encima ni aplica doble `%`).
  static double calculateFinalNetFreight({
    required double tarifaFleteBase,
    required CommercialTariffScenario scenario,
    required ClientTariffModel client,
    ContractedRouteTariff? tramo,
    double horasEsperaTotales = 0.0,
  }) {
    final base = _cleanNonNegative(tarifaFleteBase);
    switch (scenario) {
      case CommercialTariffScenario.falsoPosicionamiento:
        return calculateFalsoPosicionamiento(
          tarifaFleteBase: base,
          client: client,
          tramo: tramo,
        ).tarifaReemplazoClp;
      case CommercialTariffScenario.falsoFlete:
        return calculateFalsoFlete(
          tarifaFleteBase: base,
          client: client,
          tramo: tramo,
        ).tarifaReemplazoClp;
      case CommercialTariffScenario.normal:
        final se = calculateSobreEstadia(
          tarifaFleteBase: base,
          horasEsperaTotales: horasEsperaTotales,
          client: client,
          tramo: tramo,
        );
        return (base + se.totalClp).roundToDouble();
    }
  }

  /// Valida un valor numérico para el modo activo (`CLP` o `PORCENTAJE`).
  /// En modo `%`, impide porcentajes negativos o mayores a 100%.
  static String? validateConditionValue({
    required double? parsedValue,
    required bool isPorcentaje,
    required String fieldLabel,
  }) {
    if (parsedValue == null) return null; // campo vacío se trata como 0
    if (!parsedValue.isFinite || parsedValue < 0) {
      return '$fieldLabel debe ser >= 0';
    }
    if (isPorcentaje && parsedValue > 100.0) {
      return '$fieldLabel no puede superar 100%';
    }
    return null;
  }
}

