import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/models/payment_record.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/models/cuenta_por_pagar_model.dart';
import '../../presentation/providers/admin_provider.dart';
import 'admin_repository.dart';

final cuentaPorPagarRepositoryProvider = Provider<CuentaPorPagarRepository>((ref) {
  return CuentaPorPagarRepository(db: ref.watch(adminFirestoreProvider));
});

/// Repositorio Firestore para el Libro Espejo de Cuentas por Pagar (`cuentas_por_pagar`, Bloque 2C).
///
/// Disciplina Spark estricta:
/// - Consultas solo por igualdad (`idEmpresa`, `periodoContable`) → **0 índices compuestos nuevos**.
/// - Cero listeners en tiempo real; todo bajo demanda `.get()`.
/// - Conexión nativa a `PaymentRecord` (`2A`), correlativo atómico `VE-AAAA-NNNN` (`2B`) y `auditoria`.
class CuentaPorPagarRepository {
  static const String collectionName = 'cuentas_por_pagar';
  static const String cxcCollectionName = 'movimientos_cuenta_corriente';
  static const int maxBatchOps = 380;

  final FirebaseFirestore _db;

  CuentaPorPagarRepository({FirebaseFirestore? db})
      : _db = db ?? FirebaseFirestore.instance;

  /// Consulta acotada bajo demanda de Cuentas por Pagar por empresa y opcionalmente por `periodoContable` (`YYYY-MM`).
  /// Usa únicamente cláusulas de igualdad (`0` índices compuestos requeridos).
  Future<List<CuentaPorPagarModel>> fetchCuentasPorPagar({
    required String idEmpresa,
    String? periodoContable,
    int limit = 300,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const [];

    Query<Map<String, dynamic>> query =
        _db.collection(collectionName).where('idEmpresa', isEqualTo: emp);

    final per = periodoContable?.trim() ?? '';
    if (per.isNotEmpty) {
      query = query.where('periodoContable', isEqualTo: per);
    }

    final snap = await query.limit(limit).get();
    final list = snap.docs
        .map((d) => CuentaPorPagarModel.fromMap(d.data(), d.id))
        .toList()
      ..sort((a, b) => b.fechaDocumento.compareTo(a.fechaDocumento));
    return list;
  }

  /// Consulta acotada bajo demanda de todos los movimientos CxC de la empresa en un período (`YYYY-MM`)
  /// para alimentar el tablero **Flujo de Caja Real (CxC vs. CxP)** e **IVA Neto Estimado** (`0` índices nuevos).
  Future<List<MovimientoCuentaCorriente>> fetchMovimientosCxcPeriodo({
    required String idEmpresa,
    required String periodoContable,
    int limit = 400,
  }) async {
    final emp = idEmpresa.trim();
    final per = periodoContable.trim();
    if (emp.isEmpty || per.isEmpty) return const [];

    final snap = await _db
        .collection(cxcCollectionName)
        .where('idEmpresa', isEqualTo: emp)
        .where('periodoContable', isEqualTo: per)
        .limit(limit)
        .get();

    final list = snap.docs
        .map((d) => MovimientoCuentaCorriente.fromMap(d.data(), d.id))
        .toList()
      ..sort((a, b) => b.fechaDocumento.compareTo(a.fechaDocumento));
    return list;
  }

  /// Importa un lote deduplicado de documentos `RCV_COMPRAS` en chunks atómicos (`WriteBatch`)
  /// dejando trazabilidad inmutable en `auditoria`.
  Future<int> importarLoteRcvCompras({
    required String idEmpresa,
    required List<CuentaPorPagarModel> items,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios para importar RCV_COMPRAS.');
    }
    if (items.isEmpty) return 0;

    for (final item in items) {
      if (item.idEmpresa.trim() != emp) {
        throw StateError('Aislamiento multi-tenant: documento CxP pertenece a otra empresa.');
      }
      if (item.montoTotal <= 0 || !item.montoTotal.isFinite) {
        throw ArgumentError('Monto total inválido en folio ${item.folio}.');
      }
    }

    int written = 0;
    final affectedDates = <DateTime>[];
    for (int offset = 0; offset < items.length; offset += maxBatchOps) {
      final end = (offset + maxBatchOps) < items.length
          ? (offset + maxBatchOps)
          : items.length;
      final batch = _db.batch();
      for (int i = offset; i < end; i++) {
        final item = items[i];
        final docId = item.id.trim().isNotEmpty
            ? item.id.trim()
            : CuentaPorPagarModel.buildDeterministicDocId(
                idEmpresa: emp,
                tipoDte: item.tipoDte,
                rutEmisor: item.rutEmisor,
                folio: item.folio,
              );
        final payload = item.copyWith(id: docId, idEmpresa: emp).toMap(
              useFirestoreTimestamps: true,
            );
        batch.set(_db.collection(collectionName).doc(docId), payload);
        affectedDates.add(item.fechaDocumento);
        written++;
      }

      if (offset == 0) {
        final auditId = const Uuid().v4();
        final audit = AuditLogModel(
          id: auditId,
          idUsuario: actorUid,
          nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
          idEmpresa: emp,
          accion: 'IMPORTACION_RCV_COMPRAS',
          coleccion: collectionName,
          documentoId: 'lote_${items.first.periodoContable}',
          detalles: {
            'cantidadDocumentos': items.length,
            'periodoPrincipal': items.first.periodoContable,
            'totalBrutoFirmado': items.fold<double>(0.0, (s, x) => s + x.signedTotal),
            'totalIvaCredito': items.fold<double>(0.0, (s, x) => s + x.signedIvaCredito),
          },
          fecha: DateTime.now(),
        );
        final auditMap = audit.toMap();
        auditMap['fecha'] = FieldValue.serverTimestamp();
        batch.set(_db.collection('auditoria').doc(auditId), auditMap);
      }

      await batch.commit();
    }

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.cuentasPorPagar},
      affectedDates: affectedDates,
    );
    return written;
  }

  /// Registra una obligación CxP manual (cuota de leasing, servicio sin DTE, etc.) con auditoría.
  Future<CuentaPorPagarModel> registrarCuentaPorPagarManual({
    required CuentaPorPagarModel item,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = item.idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios.');
    }
    if (item.montoTotal <= 0 || !item.montoTotal.isFinite) {
      throw ArgumentError('El monto total de la obligación debe ser mayor a \$0.');
    }

    final docId = item.id.trim().isNotEmpty
        ? item.id.trim()
        : 'cxp_man_${DateTime.now().millisecondsSinceEpoch}_${const Uuid().v4().substring(0, 6)}';
    final built = item.copyWith(
      id: docId,
      idEmpresa: emp,
      origen: CuentaPorPagarModel.origenManual,
      creadoPor: actorUid,
    );

    final auditId = const Uuid().v4();
    final audit = AuditLogModel(
      id: auditId,
      idUsuario: actorUid,
      nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
      idEmpresa: emp,
      accion: 'CREACION_CXP_MANUAL',
      coleccion: collectionName,
      documentoId: docId,
      detalles: {
        'razonSocialEmisor': built.razonSocialEmisor,
        'folio': built.folio,
        'categoria': built.categoria,
        'montoTotal': built.montoTotal,
        'periodoContable': built.periodoContable,
      },
      fecha: DateTime.now(),
    );
    final auditMap = audit.toMap();
    auditMap['fecha'] = FieldValue.serverTimestamp();

    final batch = _db.batch();
    batch.set(
      _db.collection(collectionName).doc(docId),
      built.toMap(useFirestoreTimestamps: true),
    );
    batch.set(_db.collection('auditoria').doc(auditId), auditMap);
    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.cuentasPorPagar},
      affectedDates: [built.fechaDocumento],
    );
    return built;
  }

  /// Registra el pago de una Cuenta por Pagar desde `RegistrarPagoModal`.
  /// - Si `payment.isCashPayment == true`, emite correlativo atómico `VE-AAAA-NNNN` + `hashVerificacion`
  ///   en `contadores/vales_efectivo_${idEmpresa}_${YYYY}` (`ENTREGADO_POR_CONFIRMAR`).
  /// - Registra trazabilidad inmutable en `auditoria`.
  Future<PaymentRecord> marcarCuentaPorPagarPagada({
    required CuentaPorPagarModel item,
    required PaymentRecord payment,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = item.idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios para pagar CxP.');
    }
    if (!item.isPendiente) {
      throw StateError('Solo se puede registrar pago sobre una obligación CxP en estado PENDIENTE.');
    }

    final now = DateTime.now();
    final payDate = payment.fechaPago ?? now;
    final paidBase = payment.copyWith(
      estadoPago: PaymentRecord.estadoPagado,
      fechaPago: payDate,
      pagadoPor: payment.pagadoPor ?? actorUid,
      pagadoAt: payment.pagadoAt ?? now,
    );

    final docRef = _db.collection(collectionName).doc(item.id);
    final auditId = const Uuid().v4();
    late PaymentRecord savedPayment;

    if (paidBase.isCashPayment) {
      final year = payDate.year;
      final counterRef = _db.collection('contadores').doc('vales_efectivo_${emp}_$year');

      savedPayment = await _db.runTransaction<PaymentRecord>((tx) async {
        // TODAS las lecturas ANTES de cualquier escritura
        final cxpSnap = await tx.get(docRef);
        final counterSnap = await tx.get(counterRef);

        if (!cxpSnap.exists || cxpSnap.data() == null) {
          throw StateError('La obligación CxP ${item.id} no existe.');
        }
        final cxpData = cxpSnap.data()!;
        if ((cxpData['idEmpresa'] ?? '').toString().trim() != emp) {
          throw StateError('Acceso denegado: la obligación CxP pertenece a otra empresa.');
        }
        if ((cxpData['estado'] ?? '') != EstadoCuentaPorPagar.pendiente) {
          throw StateError('La obligación CxP ${item.folio} ya no está pendiente.');
        }

        final nextSeq = ((counterSnap.data()?['seq'] as num?)?.toInt() ?? 0) + 1;
        final folio = PaymentRecord.formatCashVoucherFolio(year, nextSeq);
        final hash = PaymentRecord.computeVerificationHash(
          folioEfectivo: folio,
          idEmpresa: emp,
          receptorUid: item.rutEmisor,
          monto: item.montoTotal,
          fechaPago: payDate,
        );
        final enriched = paidBase.copyWith(
          folioEfectivo: folio,
          estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
          hashVerificacion: hash,
        );

        final counterPayload = <String, dynamic>{
          'idEmpresa': emp,
          'tipo': 'vales_efectivo',
          'anio': year,
          'seq': nextSeq,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (counterSnap.exists) {
          tx.update(counterRef, counterPayload);
        } else {
          tx.set(counterRef, counterPayload);
        }

        tx.update(docRef, {
          'estado': EstadoCuentaPorPagar.pagado,
          'updatedBy': actorUid,
          'updatedAt': FieldValue.serverTimestamp(),
          ...enriched.toFlatMap(useFirestoreTimestamps: true),
        });

        final audit = AuditLogModel(
          id: auditId,
          idUsuario: actorUid,
          nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
          idEmpresa: emp,
          accion: 'PAGO_CXP_2C',
          coleccion: collectionName,
          documentoId: item.id,
          detalles: {
            'razonSocialEmisor': item.razonSocialEmisor,
            'folio': item.folio,
            'montoTotal': item.montoTotal,
            'metodoPago': enriched.metodoPago,
            'folioEfectivo': enriched.folioEfectivo,
            'estadoConformidad': enriched.estadoConformidad,
          },
          fecha: now,
        );
        final auditMap = audit.toMap();
        auditMap['fecha'] = FieldValue.serverTimestamp();
        tx.set(_db.collection('auditoria').doc(auditId), auditMap);

        return enriched;
      });
    } else {
      savedPayment = paidBase;
      final audit = AuditLogModel(
        id: auditId,
        idUsuario: actorUid,
        nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
        idEmpresa: emp,
        accion: 'PAGO_CXP_2C',
        coleccion: collectionName,
        documentoId: item.id,
        detalles: {
          'razonSocialEmisor': item.razonSocialEmisor,
          'folio': item.folio,
          'montoTotal': item.montoTotal,
          'metodoPago': paidBase.metodoPago,
          'bancoOrigen': paidBase.bancoOrigen,
          'numeroOperacion': paidBase.numeroOperacion,
        },
        fecha: now,
      );
      final auditMap = audit.toMap();
      auditMap['fecha'] = FieldValue.serverTimestamp();

      final batch = _db.batch();
      batch.update(docRef, {
        'estado': EstadoCuentaPorPagar.pagado,
        'updatedBy': actorUid,
        'updatedAt': FieldValue.serverTimestamp(),
        ...paidBase.toFlatMap(useFirestoreTimestamps: true),
      });
      batch.set(_db.collection('auditoria').doc(auditId), auditMap);
      await batch.commit();
    }

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.cuentasPorPagar},
      affectedDates: [item.fechaDocumento],
    );
    return savedPayment;
  }

  /// Anulación lógica (sin borrado físico) de una obligación CxP pendiente con trazabilidad inmutable.
  Future<void> anularCuentaPorPagar({
    required CuentaPorPagarModel item,
    required String motivo,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = item.idEmpresa.trim();
    final actorUid = adminUid.trim();
    final cleanMotivo = motivo.trim();
    if (cleanMotivo.length < 5) {
      throw ArgumentError('Ingresa un motivo de anulación de al menos 5 caracteres.');
    }
    if (!item.isPendiente) {
      throw StateError('Solo se pueden anular obligaciones CxP en estado PENDIENTE.');
    }

    final auditId = const Uuid().v4();
    final audit = AuditLogModel(
      id: auditId,
      idUsuario: actorUid,
      nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
      idEmpresa: emp,
      accion: 'ANULACION_CXP_2C',
      coleccion: collectionName,
      documentoId: item.id,
      detalles: {
        'razonSocialEmisor': item.razonSocialEmisor,
        'folio': item.folio,
        'montoTotal': item.montoTotal,
        'motivo': cleanMotivo,
      },
      fecha: DateTime.now(),
    );
    final auditMap = audit.toMap();
    auditMap['fecha'] = FieldValue.serverTimestamp();

    final batch = _db.batch();
    batch.update(_db.collection(collectionName).doc(item.id), {
      'estado': EstadoCuentaPorPagar.anulado,
      'notas': cleanMotivo,
      'updatedBy': actorUid,
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.set(_db.collection('auditoria').doc(auditId), auditMap);
    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.cuentasPorPagar},
      affectedDates: [item.fechaDocumento],
    );
  }
}
