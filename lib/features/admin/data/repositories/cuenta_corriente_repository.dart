import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/services/cuenta_corriente_service.dart';

final cuentaCorrienteRepositoryProvider = Provider<CuentaCorrienteRepository>((ref) {
  return CuentaCorrienteRepository();
});

/// Repositorio Firestore para `movimientos_cuenta_corriente` y `cierres_contables`.
/// Estricto aislamiento multi-tenant (`idEmpresa`), consultas acotadas (Spark-First)
/// e inmutabilidad sobre períodos en `PERIODO_CERRADO`.
class CuentaCorrienteRepository {
  static const String movimientosCollection = 'movimientos_cuenta_corriente';
  static const String cierresCollection = 'cierres_contables';

  final FirebaseFirestore _db;

  CuentaCorrienteRepository({FirebaseFirestore? db})
      : _db = db ?? FirebaseFirestore.instance;

  /// Consulta acotada (sin listeners globales) de movimientos por empresa y mandante.
  Future<List<MovimientoCuentaCorriente>> fetchMovimientosMandante({
    required String idEmpresa,
    required String clienteId,
    int limit = 200,
  }) async {
    final emp = idEmpresa.trim();
    final cli = clienteId.trim();
    if (emp.isEmpty || cli.isEmpty) return const [];

    final snap = await _db
        .collection(movimientosCollection)
        .where('idEmpresa', isEqualTo: emp)
        .where('clienteId', isEqualTo: cli)
        .limit(limit)
        .get();

    final list = snap.docs
        .map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id))
        .toList();
    list.sort((a, b) => b.fechaDocumento.compareTo(a.fechaDocumento));
    return list;
  }

  /// Verifica si `cierres_contables/{idEmpresa}_{YYYY-MM}` está en estado `PERIODO_CERRADO`.
  Future<bool> isPeriodoCerrado({
    required String idEmpresa,
    required String periodo,
  }) async {
    final emp = idEmpresa.trim();
    final per = periodo.trim();
    if (emp.isEmpty || per.isEmpty) return false;
    final docId = CierreContableModel.buildDocId(emp, per);
    final doc = await _db.collection(cierresCollection).doc(docId).get();
    if (!doc.exists || doc.data() == null) return false;
    final data = doc.data()!;
    return (data['idEmpresa'] ?? '').toString().trim() == emp &&
        (data['estado'] ?? '').toString().trim() == CierreContableModel.estadoCerrado;
  }

  /// Lista períodos cerrados de la empresa (consulta acotada, máx. 60 meses).
  Future<Set<String>> fetchPeriodosCerrados(String idEmpresa) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const {};
    final snap = await _db
        .collection(cierresCollection)
        .where('idEmpresa', isEqualTo: emp)
        .limit(60)
        .get();
    return snap.docs
        .where((d) => (d.data()['estado'] ?? '') == CierreContableModel.estadoCerrado)
        .map((d) => (d.data()['periodo'] ?? '').toString().trim())
        .where((p) => p.isNotEmpty)
        .toSet();
  }

  /// Registra un nuevo movimiento validando integridad contable y bloqueo de `PERIODO_CERRADO`.
  Future<String> registrarMovimiento(MovimientoCuentaCorriente movimiento) async {
    final cerrado = await isPeriodoCerrado(
      idEmpresa: movimiento.idEmpresa,
      periodo: movimiento.periodoContable,
    );
    CuentaCorrienteService.validarMovimiento(
      movimiento,
      periodosCerrados: cerrado ? {movimiento.periodoContable} : const {},
    );

    final docRef = movimiento.id.trim().isNotEmpty
        ? _db.collection(movimientosCollection).doc(movimiento.id.trim())
        : _db.collection(movimientosCollection).doc();

    await docRef.set(movimiento.copyWith(id: docRef.id).toMap());
    return docRef.id;
  }

  /// Actualiza únicamente campos controlados de conciliación/estado en un movimiento existente,
  /// validando que su `periodoContable` no esté cerrado y respetando inmutabilidad de montos base.
  Future<void> actualizarEstadoConciliacion({
    required String movId,
    required String idEmpresa,
    required String estadoDocumento,
    required String updatedBy,
    double? montoAbonado,
    String? compensadoConFolio,
  }) async {
    final docRef = _db.collection(movimientosCollection).doc(movId.trim());
    final snap = await docRef.get();
    if (!snap.exists || snap.data() == null) {
      throw StateError('El movimiento $movId no existe.');
    }
    final data = snap.data()!;
    if ((data['idEmpresa'] ?? '').toString().trim() != idEmpresa.trim()) {
      throw StateError('Acceso denegado: el movimiento pertenece a otra empresa.');
    }
    final periodo = (data['periodoContable'] ?? '').toString().trim();
    if (await isPeriodoCerrado(idEmpresa: idEmpresa, periodo: periodo)) {
      throw PeriodoContableCerradoException(periodo);
    }

    final patch = <String, dynamic>{
      'estadoDocumento': estadoDocumento,
      'updatedBy': updatedBy.trim(),
      'updatedAt': DateTime.now().toIso8601String(),
    };
    if (montoAbonado != null) {
      patch['montoAbonado'] = montoAbonado;
    }
    if (compensadoConFolio != null && compensadoConFolio.trim().isNotEmpty) {
      patch['compensadoConFolio'] = compensadoConFolio.trim();
    }

    await docRef.update(patch);
  }

  /// Congela un período contable (`cierres_contables/{idEmpresa}_{YYYY-MM}` en `PERIODO_CERRADO`).
  Future<void> cerrarPeriodoContable({
    required String idEmpresa,
    required String periodo,
    required String cerradoPor,
  }) async {
    final emp = idEmpresa.trim();
    final per = periodo.trim();
    if (emp.isEmpty || per.isEmpty) {
      throw ArgumentError('idEmpresa y periodo son obligatorios para cerrar período.');
    }
    final docId = CierreContableModel.buildDocId(emp, per);
    final cierre = CierreContableModel(
      id: docId,
      idEmpresa: emp,
      periodo: per,
      estado: CierreContableModel.estadoCerrado,
      cerradoPor: cerradoPor.trim(),
      cerradoAt: DateTime.now(),
    );
    await _db.collection(cierresCollection).doc(docId).set(cierre.toMap());
  }
}
