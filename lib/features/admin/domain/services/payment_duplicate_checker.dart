import '../../../../core/models/payment_record.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../models/cuenta_por_pagar_model.dart';
import '../models/liquidacion_model.dart';

/// Coincidencia encontrada por el control anti-duplicados de pagos dentro del mismo tenant (`2.1`).
class PaymentDuplicateMatch {
  final String module; // 'Viático' | 'Gasto' | 'Remuneración' | 'Liquidación'
  final String docId;
  final String summary;
  final double? amount;
  final DateTime? fechaPago;
  final String bancoOrigen;
  final String numeroOperacion;

  const PaymentDuplicateMatch({
    required this.module,
    required this.docId,
    required this.summary,
    this.amount,
    this.fechaPago,
    required this.bancoOrigen,
    required this.numeroOperacion,
  });
}

/// Motor puro y determinista de control anti-duplicados por tenant (`idEmpresa`) sobre
/// `bancoOrigen + numeroOperacion` (Fase 2 · Bloque 2A).
///
/// Reutiliza los registros ya cargados en `AdminSessionStore` (`0` lecturas extra a Firestore,
/// `0` índices compuestos nuevos) y aísla estrictamente por `idEmpresa`.
class PaymentDuplicateChecker {
  const PaymentDuplicateChecker._();

  /// Busca coincidencias de `bancoOrigen + numeroOperacion` dentro de [idEmpresa] en
  /// viáticos, gastos/remuneraciones/mantenimiento y liquidaciones, excluyendo [excludeDocId]
  /// y registros anulados (`ANULADO`).
  static List<PaymentDuplicateMatch> findDuplicates({
    required String idEmpresa,
    required String? bancoOrigen,
    required String? numeroOperacion,
    Iterable<ViaticoModel> viaticos = const <ViaticoModel>[],
    Iterable<ExpenseModel> expenses = const <ExpenseModel>[],
    Iterable<LiquidacionModel> liquidaciones = const <LiquidacionModel>[],
    Iterable<CuentaPorPagarModel> cuentasPorPagar = const <CuentaPorPagarModel>[],
    String? excludeDocId,
  }) {
    final cleanEmp = idEmpresa.trim();
    if (cleanEmp.isEmpty) return const [];

    final targetKey = PaymentRecord.buildDuplicateKey(
      bancoOrigen: bancoOrigen,
      numeroOperacion: numeroOperacion,
    );
    if (targetKey == null) return const [];

    final matches = <PaymentDuplicateMatch>[];

    for (final v in viaticos) {
      if (v.idEmpresa.trim() != cleanEmp) continue;
      if (excludeDocId != null && v.id == excludeDocId) continue;
      final p = v.payment;
      if (p == null || p.isAnulado) continue;
      if (p.duplicateKey == targetKey) {
        matches.add(PaymentDuplicateMatch(
          module: 'Viático',
          docId: v.id,
          summary: 'Viático ${_fmtShort(v.fechaInicio)}–${_fmtShort(v.fechaFin)}',
          amount: v.montoTotal,
          fechaPago: p.fechaPago ?? v.fechaPago,
          bancoOrigen: p.bancoOrigen ?? bancoOrigen ?? '',
          numeroOperacion: p.numeroOperacion ?? numeroOperacion ?? '',
        ));
      }
    }

    for (final e in expenses) {
      if (e.idEmpresa.trim() != cleanEmp) continue;
      if (excludeDocId != null && e.id == excludeDocId) continue;
      final p = e.payment;
      if (p == null || p.isAnulado) continue;
      if (p.duplicateKey == targetKey) {
        final isPayroll = ExpenseModel.isSueldoCategory(e.type);
        matches.add(PaymentDuplicateMatch(
          module: isPayroll ? 'Remuneración' : 'Gasto',
          docId: e.id,
          summary: e.description.trim().isNotEmpty ? e.description.trim() : e.type,
          amount: e.amount,
          fechaPago: p.fechaPago ?? e.date,
          bancoOrigen: p.bancoOrigen ?? bancoOrigen ?? '',
          numeroOperacion: p.numeroOperacion ?? numeroOperacion ?? '',
        ));
      }
    }

    for (final l in liquidaciones) {
      if (l.idEmpresa.trim() != cleanEmp) continue;
      if (excludeDocId != null && l.id == excludeDocId) continue;
      if (l.isAnulada) continue;
      final p = l.payment;
      if (p == null || p.isAnulado) continue;
      if (p.duplicateKey == targetKey) {
        matches.add(PaymentDuplicateMatch(
          module: 'Liquidación',
          docId: l.id,
          summary: l.displayFolio,
          amount: l.effectiveMontoBruto,
          fechaPago: p.fechaPago ?? l.fechaPago,
          bancoOrigen: p.bancoOrigen ?? bancoOrigen ?? '',
          numeroOperacion: p.numeroOperacion ?? numeroOperacion ?? '',
        ));
      }
    }

    for (final c in cuentasPorPagar) {
      if (c.idEmpresa.trim() != cleanEmp) continue;
      if (excludeDocId != null && c.id == excludeDocId) continue;
      if (c.isAnulado) continue;
      final p = c.payment;
      if (p == null || p.isAnulado) continue;
      if (p.duplicateKey == targetKey) {
        matches.add(PaymentDuplicateMatch(
          module: 'Cuenta por Pagar',
          docId: c.id,
          summary: '${c.razonSocialEmisor} · #${c.folio}',
          amount: c.montoTotal,
          fechaPago: p.fechaPago ?? c.fechaDocumento,
          bancoOrigen: p.bancoOrigen ?? bancoOrigen ?? '',
          numeroOperacion: p.numeroOperacion ?? numeroOperacion ?? '',
        ));
      }
    }

    return matches;
  }

  static String _fmtShort(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
}

