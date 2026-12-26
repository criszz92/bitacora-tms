import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import 'admin_repository.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/services/bank_payroll_parser.dart';
import '../../domain/services/cuenta_corriente_service.dart';

final cuentaCorrienteRepositoryProvider = Provider<CuentaCorrienteRepository>((ref) {
  return CuentaCorrienteRepository();
});

/// Excepción de dominio cuando una conciliación bancaria intenta aplicar una operación + folio
/// que ya existe en `movimientos_cuenta_corriente` del mismo `idEmpresa` (mismo u otro mandante).
class ConciliacionBancariaDuplicadaException implements Exception {
  final String message;
  final String numeroOperacion;
  final String folioDte;
  final String? mandanteExistente;
  final String? periodoExistente;
  final bool enOtroMandante;

  const ConciliacionBancariaDuplicadaException({
    required this.message,
    required this.numeroOperacion,
    required this.folioDte,
    this.mandanteExistente,
    this.periodoExistente,
    this.enOtroMandante = false,
  });

  @override
  String toString() => message;
}

/// Repositorio Firestore para `movimientos_cuenta_corriente` y `cierres_contables`.
/// Estricto aislamiento multi-tenant (`idEmpresa`), consultas acotadas (Spark-First)
/// e inmutabilidad sobre períodos en `PERIODO_CERRADO`.
class CuentaCorrienteRepository {
  static const String movimientosCollection = 'movimientos_cuenta_corriente';
  static const String cierresCollection = 'cierres_contables';
  static const int maxBatchOps = 400;

  final FirebaseFirestore _db;

  CuentaCorrienteRepository({FirebaseFirestore? db})
      : _db = db ?? FirebaseFirestore.instance;

  /// Consulta acotada (sin listeners globales) de movimientos por empresa y mandante.
  /// Permite filtrar opcionalmente por [periodoContable] (`YYYY-MM`, consulta directa en Firestore
  /// sin índice compuesto) o por [anio] (`YYYY`).
  Future<List<MovimientoCuentaCorriente>> fetchMovimientosMandante({
    required String idEmpresa,
    required String clienteId,
    String? periodoContable,
    int? anio,
    int limit = 200,
  }) async {
    final emp = idEmpresa.trim();
    final cli = clienteId.trim();
    if (emp.isEmpty || cli.isEmpty) return const [];

    Query<Map<String, dynamic>> query = _db
        .collection(movimientosCollection)
        .where('idEmpresa', isEqualTo: emp)
        .where('clienteId', isEqualTo: cli);

    final per = periodoContable?.trim() ?? '';
    if (per.isNotEmpty) {
      query = query.where('periodoContable', isEqualTo: per);
    }

    final snap = await query.limit(limit).get();

    var list = snap.docs
        .map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id))
        .toList();

    if (per.isEmpty && anio != null) {
      final prefix = '${anio.toString().padLeft(4, '0')}-';
      list = list.where((m) => m.periodoContable.startsWith(prefix)).toList();
    }

    list.sort((a, b) => b.fechaDocumento.compareTo(a.fechaDocumento));
    return list;
  }

  /// Fetch ligero complementario cross-mes (sin restricción de `periodoContable`) de
  /// Notas de Crédito, Compensaciones NC y las facturas referenciadas por dichas NC,
  /// asegurando que una NC abierta de un mes anterior compense correctamente una nómina actual.
  Future<List<MovimientoCuentaCorriente>> fetchContextoCreditosNcCrossMes({
    required String idEmpresa,
    required String clienteId,
    int limit = 150,
  }) async {
    final emp = idEmpresa.trim();
    final cli = clienteId.trim();
    if (emp.isEmpty || cli.isEmpty) return const [];

    final ncSnap = await _db
        .collection(movimientosCollection)
        .where('idEmpresa', isEqualTo: emp)
        .where('clienteId', isEqualTo: cli)
        .where('tipoMovimiento', isEqualTo: TipoMovimientoCuentaCorriente.notaCredito)
        .limit(limit)
        .get();

    if (ncSnap.docs.isEmpty) return const [];

    final result = <MovimientoCuentaCorriente>[
      ...ncSnap.docs.map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id)),
    ];

    final compSnap = await _db
        .collection(movimientosCollection)
        .where('idEmpresa', isEqualTo: emp)
        .where('clienteId', isEqualTo: cli)
        .where('tipoMovimiento', isEqualTo: TipoMovimientoCuentaCorriente.compensacionNc)
        .limit(limit)
        .get();
    result.addAll(
      compSnap.docs.map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id)),
    );

    final refFolios = result
        .where((m) => m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito)
        .map((m) => (m.folioReferencia ?? '').trim())
        .where((f) => f.isNotEmpty)
        .toSet();

    for (final folio in refFolios) {
      final facSnap = await _db
          .collection(movimientosCollection)
          .where('idEmpresa', isEqualTo: emp)
          .where('clienteId', isEqualTo: cli)
          .where('folioDte', isEqualTo: folio)
          .limit(5)
          .get();
      result.addAll(
        facSnap.docs.map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id)),
      );
    }

    return CuentaCorrienteService.fusionarMovimientosSinDuplicados(result, const []);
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

  /// Registra un nuevo movimiento validando integridad contable, bloqueo de `PERIODO_CERRADO`
  /// y trazabilidad opcional de `liquidacionId` dentro de la misma empresa (Bloque 3C).
  Future<String> registrarMovimiento(MovimientoCuentaCorriente movimiento) async {
    final cerrado = await isPeriodoCerrado(
      idEmpresa: movimiento.idEmpresa,
      periodo: movimiento.periodoContable,
    );
    CuentaCorrienteService.validarMovimiento(
      movimiento,
      periodosCerrados: cerrado ? {movimiento.periodoContable} : const {},
    );

    final liqId = (movimiento.liquidacionId ?? '').trim();
    if (liqId.isNotEmpty) {
      final liqSnap = await _db.collection('liquidaciones').doc(liqId).get();
      if (!liqSnap.exists || liqSnap.data() == null) {
        throw StateError('La liquidación referenciada ($liqId) no existe.');
      }
      final liqEmpresa = (liqSnap.data()!['idEmpresa'] ?? '').toString().trim();
      if (liqEmpresa != movimiento.idEmpresa.trim()) {
        throw StateError(
          'Acceso denegado: la liquidación $liqId pertenece a otra empresa.',
        );
      }
    }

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

  /// Importa un lote de facturas validadas desde CSV SII de forma atómica (`WriteBatch`,
  /// máximo 400 operaciones por lote) respetando el bloqueo `PERIODO_CERRADO`.
  Future<int> importarMovimientosSii(List<MovimientoCuentaCorriente> movimientos) async {
    if (movimientos.isEmpty) return 0;
    final idEmpresa = movimientos.first.idEmpresa.trim();
    final cerrados = await fetchPeriodosCerrados(idEmpresa);
    for (final mov in movimientos) {
      CuentaCorrienteService.validarMovimiento(mov, periodosCerrados: cerrados);
    }

    int count = 0;
    for (int offset = 0; offset < movimientos.length; offset += maxBatchOps) {
      final end = (offset + maxBatchOps) < movimientos.length
          ? (offset + maxBatchOps)
          : movimientos.length;
      final batch = _db.batch();
      for (int i = offset; i < end; i++) {
        final mov = movimientos[i];
        final docRef = mov.id.trim().isNotEmpty
            ? _db.collection(movimientosCollection).doc(mov.id.trim())
            : _db.collection(movimientosCollection).doc();
        batch.set(docRef, mov.copyWith(id: docRef.id).toMap());
        count++;
      }
      await batch.commit();
    }
    return count;
  }

  /// Aplica una compensación de Nota de Crédito en 1 clic sobre una factura individual.
  Future<void> aplicarCompensacionNcEnUnClic({
    required MovimientoCuentaCorriente factura,
    required ResultadoImputacionMixta resultado,
    required String updatedBy,
  }) async {
    if (!resultado.calzaConNc || resultado.asientoCompensacionPropuesto == null) {
      throw StateError('No existe una compensación de NC coincidente para la factura #${factura.folioDte}.');
    }
    final asiento = resultado.asientoCompensacionPropuesto!;
    final cerrados = await fetchPeriodosCerrados(factura.idEmpresa);
    CuentaCorrienteService.validarMovimiento(asiento, periodosCerrados: cerrados);
    if (cerrados.contains(factura.periodoContable)) {
      throw PeriodoContableCerradoException(factura.periodoContable);
    }

    final batch = _db.batch();
    final asientoRef = asiento.id.trim().isNotEmpty
        ? _db.collection(movimientosCollection).doc(asiento.id.trim())
        : _db.collection(movimientosCollection).doc();
    batch.set(asientoRef, asiento.copyWith(id: asientoRef.id).toMap());

    final facturaRef = _db.collection(movimientosCollection).doc(factura.id.trim());
    final patch = <String, dynamic>{
      'estadoDocumento': EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
      'updatedBy': updatedBy.trim(),
      'updatedAt': DateTime.now().toIso8601String(),
      'montoAbonado': resultado.montoAbonoRecibido,
      if (asiento.folioReferencia != null && asiento.folioReferencia!.trim().isNotEmpty)
        'compensadoConFolio': asiento.folioReferencia!.trim(),
    };
    batch.update(facturaRef, patch);
    await batch.commit();
  }

  static String _normFolioKey(String raw) =>
      raw.trim().toUpperCase().replaceAll(RegExp(r'^0+(?=\d)'), '');

  /// Aplica una nómina bancaria conciliada de forma atómica (`WriteBatch` en chunks
  /// de máximo 400 operaciones) escribiendo abonos, compensaciones NC y actualizaciones de estado.
  ///
  /// Incluye pre-flight anti-duplicados por `(idEmpresa, numeroOperacion, folioDte)` usando
  /// consultas de igualdad pura (0 índices compuestos nuevos) para evitar sobrescribir asientos
  /// inmutables ya registrados bajo el mismo u otro mandante del tenant.
  Future<int> aplicarConciliacionNomina({
    required ResultadoConciliacionNomina conciliacion,
    required String idEmpresa,
    required String updatedBy,
  }) async {
    final aplicables = conciliacion.lineasAplicables;
    if (aplicables.isEmpty) return 0;

    final emp = idEmpresa.trim();
    final cerrados = await fetchPeriodosCerrados(emp);
    final seenBatchAbonoKeys = <String>{};
    final uniqueOps = <String>{};
    final uniqueCompFolios = <String>{};

    for (final item in aplicables) {
      if (item.asientoAbonoPropuesto != null) {
        final abono = item.asientoAbonoPropuesto!;
        CuentaCorrienteService.validarMovimiento(
          abono,
          periodosCerrados: cerrados,
        );
        final op = (abono.numeroOperacion ?? '').trim();
        final fol = _normFolioKey(abono.folioDte);
        if (op.isNotEmpty) {
          final key = '$op|$fol';
          if (!seenBatchAbonoKeys.add(key)) {
            throw ConciliacionBancariaDuplicadaException(
              message:
                  'La nómina contiene la operación $op repetida para el Folio #${abono.folioDte}. Revisa el aviso antes de aplicar.',
              numeroOperacion: op,
              folioDte: abono.folioDte,
            );
          }
          uniqueOps.add(op);
        }
      }
      if (item.asientoCompensacionPropuesto != null) {
        final comp = item.asientoCompensacionPropuesto!;
        CuentaCorrienteService.validarMovimiento(
          comp,
          periodosCerrados: cerrados,
        );
        if (comp.folioDte.trim().isNotEmpty) {
          uniqueCompFolios.add(comp.folioDte.trim());
        }
      }
      if (item.facturaMatched != null) {
        if (item.facturaMatched!.idEmpresa.trim() != emp) {
          throw StateError('Acceso denegado: la factura pertenece a otra empresa.');
        }
        if (cerrados.contains(item.facturaMatched!.periodoContable)) {
          throw PeriodoContableCerradoException(item.facturaMatched!.periodoContable);
        }
      }
    }

    // Pre-flight anti-colisión en Firestore (1 .get() por operación única, igualdad pura -> 0 índices nuevos)
    final existingByOp = <String, List<MovimientoCuentaCorriente>>{};
    for (final op in uniqueOps) {
      final snap = await _db
          .collection(movimientosCollection)
          .where('idEmpresa', isEqualTo: emp)
          .where('numeroOperacion', isEqualTo: op)
          .limit(50)
          .get();
      existingByOp[op] = snap.docs
          .map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id))
          .where((m) => m.tipoMovimiento == TipoMovimientoCuentaCorriente.abonoBancario)
          .toList();
    }

    for (final item in aplicables) {
      final abono = item.asientoAbonoPropuesto;
      if (abono == null) continue;
      final op = (abono.numeroOperacion ?? '').trim();
      if (op.isEmpty) continue;
      final targetFolio = _normFolioKey(abono.folioDte);
      final matches = existingByOp[op] ?? const <MovimientoCuentaCorriente>[];
      for (final existing in matches) {
        if (_normFolioKey(existing.folioDte) == targetFolio) {
          final isOtherClient = existing.clienteId.trim() != abono.clienteId.trim();
          final msg = isOtherClient
              ? 'No se aplicó el lote: la operación bancaria $op para el Folio #${abono.folioDte} ya fue conciliada anteriormente bajo otro mandante ("${existing.clienteNombre}", período ${existing.periodoContable}). Revisa o consolida ese mandante para evitar duplicar el cobro en Caja.'
              : 'No se aplicó el lote: la operación bancaria $op para el Folio #${abono.folioDte} ya fue registrada anteriormente en "${existing.clienteNombre}" (período ${existing.periodoContable}).';
          throw ConciliacionBancariaDuplicadaException(
            message: msg,
            numeroOperacion: op,
            folioDte: abono.folioDte,
            mandanteExistente: existing.clienteNombre,
            periodoExistente: existing.periodoContable,
            enOtroMandante: isOtherClient,
          );
        }
      }
    }

    // Pre-flight anti-colisión para asientos COMPENSACION_NC (igualdad pura -> 0 índices nuevos)
    if (uniqueCompFolios.isNotEmpty) {
      final existingCompsByFolio = <String, List<MovimientoCuentaCorriente>>{};
      for (final fol in uniqueCompFolios) {
        final snap = await _db
            .collection(movimientosCollection)
            .where('idEmpresa', isEqualTo: emp)
            .where('tipoMovimiento', isEqualTo: TipoMovimientoCuentaCorriente.compensacionNc)
            .where('folioDte', isEqualTo: fol)
            .limit(20)
            .get();
        existingCompsByFolio[fol] =
            snap.docs.map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id)).toList();
      }
      for (final item in aplicables) {
        final comp = item.asientoCompensacionPropuesto;
        if (comp == null) continue;
        final existingList = existingCompsByFolio[comp.folioDte.trim()] ?? const [];
        final targetNc = _normFolioKey(comp.folioReferencia ?? '');
        for (final existing in existingList) {
          if (_normFolioKey(existing.folioReferencia ?? '') == targetNc) {
            throw ConciliacionBancariaDuplicadaException(
              message:
                  'No se aplicó el lote: la compensación NC #${comp.folioReferencia} sobre la Factura #${comp.folioDte} ya fue registrada en "${existing.clienteNombre}" (período ${existing.periodoContable}).',
              numeroOperacion: item.lineaBanco.folioOperacion,
              folioDte: comp.folioDte,
              mandanteExistente: existing.clienteNombre,
              periodoExistente: existing.periodoContable,
              enOtroMandante: existing.clienteId.trim() != comp.clienteId.trim(),
            );
          }
        }
      }
    }

    WriteBatch batch = _db.batch();
    int opsInBatch = 0;
    int aplicadas = 0;
    final nowIso = DateTime.now().toIso8601String();

    Future<void> flushIfNeeded(int incomingOps) async {
      if (opsInBatch > 0 && (opsInBatch + incomingOps) > maxBatchOps) {
        await batch.commit();
        batch = _db.batch();
        opsInBatch = 0;
      }
    }

    for (final item in aplicables) {
      final factura = item.facturaMatched;
      if (factura == null || item.nuevoEstadoFactura == null) continue;

      final neededOps = 1 +
          (item.asientoAbonoPropuesto != null ? 1 : 0) +
          (item.asientoCompensacionPropuesto != null ? 1 : 0);
      await flushIfNeeded(neededOps);

      if (item.asientoAbonoPropuesto != null) {
        final abono = item.asientoAbonoPropuesto!;
        final abonoRef = abono.id.trim().isNotEmpty
            ? _db.collection(movimientosCollection).doc(abono.id.trim())
            : _db.collection(movimientosCollection).doc();
        batch.set(abonoRef, abono.copyWith(id: abonoRef.id).toMap());
        opsInBatch++;
      }

      if (item.asientoCompensacionPropuesto != null) {
        final comp = item.asientoCompensacionPropuesto!;
        final compRef = comp.id.trim().isNotEmpty
            ? _db.collection(movimientosCollection).doc(comp.id.trim())
            : _db.collection(movimientosCollection).doc();
        batch.set(compRef, comp.copyWith(id: compRef.id).toMap());
        opsInBatch++;
      }

      final nuevoAbonado = factura.montoAbonado + item.montoAbonado;
      final patch = <String, dynamic>{
        'estadoDocumento': item.nuevoEstadoFactura!,
        'updatedBy': updatedBy.trim(),
        'updatedAt': nowIso,
        'montoAbonado': nuevoAbonado,
        if (item.asientoCompensacionPropuesto?.folioReferencia != null &&
            item.asientoCompensacionPropuesto!.folioReferencia!.trim().isNotEmpty)
          'compensadoConFolio': item.asientoCompensacionPropuesto!.folioReferencia!.trim(),
      };
      batch.update(_db.collection(movimientosCollection).doc(factura.id.trim()), patch);
      opsInBatch++;
      aplicadas++;
    }

    if (opsInBatch > 0) {
      await batch.commit();
    }
    return aplicadas;
  }

  /// Consulta acotada bajo demanda de viajes del período (usa índice existente `idEmpresa + startDate`).
  Future<List<TripModel>> fetchViajesPeriodo({
    required String idEmpresa,
    required DateTime start,
    required DateTime end,
    int limit = 300,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const [];
    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: emp)
        .where('startDate', isGreaterThanOrEqualTo: TripModel.serializeStartDate(start))
        .where('startDate', isLessThan: TripModel.serializeStartDate(end))
        .limit(limit)
        .get();
    return snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  }

  /// Consulta acotada bajo demanda de gastos del período (usa índice existente `idEmpresa + date`).
  Future<List<ExpenseModel>> fetchGastosPeriodo({
    required String idEmpresa,
    required DateTime start,
    required DateTime end,
    int limit = 400,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const [];
    final snap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: emp)
        .where('date', isGreaterThanOrEqualTo: start.toIso8601String())
        .where('date', isLessThan: end.toIso8601String())
        .limit(limit)
        .get();
    return snap.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList();
  }

  /// Consulta acotada bajo demanda de viáticos del período (reutiliza índice existente `idEmpresa + creadoEn DESC`).
  Future<List<ViaticoModel>> fetchViaticosPeriodo({
    required String idEmpresa,
    required DateTime start,
    required DateTime end,
    int limit = 200,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const [];
    final snap = await _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: emp)
        .where('creadoEn', isGreaterThanOrEqualTo: start.toIso8601String())
        .where('creadoEn', isLessThan: end.toIso8601String())
        .orderBy('creadoEn', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) => ViaticoModel.fromMap(d.data(), d.id)).toList();
  }

  /// Persiste la reversa por NC o re-liquidación de un viaje en `runTransaction`,
  /// verificando `cierres_contables` (`PERIODO_CERRADO`) y registrando traza en `auditoria`
  /// (Bloque 3C — respetando aislamiento `idEmpresa` y tope `keys().size() <= 85`).
  Future<void> persistirReliquidacionViaje({
    required TripModel updatedTrip,
    required String idEmpresa,
    String? adminUid,
    String? adminNombre,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty || updatedTrip.idEmpresa.trim() != emp) {
      throw StateError('Acceso denegado: el viaje pertenece a otra empresa.');
    }
    final tripId = updatedTrip.id.trim();
    if (tripId.isEmpty) {
      throw ArgumentError('El viaje debe tener un ID válido para reliquidar.');
    }

    final periodo =
        '${updatedTrip.startDate.year.toString().padLeft(4, '0')}-${updatedTrip.startDate.month.toString().padLeft(2, '0')}';
    final docRef = _db.collection('viajes').doc(tripId);
    final cierreRef = _db
        .collection(cierresCollection)
        .doc(CierreContableModel.buildDocId(emp, periodo));
    final auditId = 'audit_reliq_${tripId}_${DateTime.now().millisecondsSinceEpoch}';
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final tripSnap = await tx.get(docRef);
      final cierreSnap = await tx.get(cierreRef);

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje $tripId no existe.');
      }
      final existing = tripSnap.data()!;
      if ((existing['idEmpresa'] ?? '').toString().trim() != emp) {
        throw StateError('Acceso denegado: el viaje pertenece a otra empresa.');
      }
      if (cierreSnap.exists &&
          (cierreSnap.data()?['estado'] ?? '') == CierreContableModel.estadoCerrado) {
        throw PeriodoContableCerradoException(periodo);
      }

      final previousStatus = (existing['status'] ?? '').toString();
      final patch = <String, dynamic>{
        'status': updatedTrip.status,
        'historialLiquidaciones': updatedTrip.historialLiquidaciones ?? const [],
        'liquidacionId': updatedTrip.liquidacionId,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      tx.update(docRef, patch);
      tx.set(auditRef, {
        'id': auditId,
        'idEmpresa': emp,
        'adminUid': (adminUid ?? 'admin').trim().isNotEmpty ? (adminUid ?? 'admin').trim() : 'admin',
        'adminNombre': (adminNombre ?? 'Cuenta Corriente').trim(),
        'accion': 'RELIQUIDACION_VIAJE_CXC',
        'coleccion': 'viajes',
        'documentoId': tripId,
        'detalles': {
          'periodoContable': periodo,
          'statusAnterior': previousStatus,
          'statusNuevo': updatedTrip.status,
          'liquidacionId': updatedTrip.liquidacionId,
          'historialCount': (updatedTrip.historialLiquidaciones ?? const []).length,
        },
        'fecha': FieldValue.serverTimestamp(),
      });
    });

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.viajes},
      affectedDates: [updatedTrip.startDate],
    );
  }
}
