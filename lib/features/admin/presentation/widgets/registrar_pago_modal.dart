import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import 'admin_responsive_header.dart';

/// Resultado devuelto por [RegistrarPagoModal] tras validar campos y control anti-duplicados.
class RegistrarPagoResult {
  final double amount;
  final PaymentRecord payment;

  const RegistrarPagoResult({
    required this.amount,
    required this.payment,
  });
}

/// Modal transversal único de registro de pagos (Fase 2 · Bloque 2A).
///
/// Reutilizable en Viáticos, Remuneraciones, Liquidaciones, Tercerizados (V1.3),
/// Mantenimiento 2.0 (2D) y Gastos. Reserva los campos de comprobante para Cloudflare R2
/// (Fase 5 · Bloque 8A) sin activar Firebase Storage.
class RegistrarPagoModal extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String? beneficiaryLabel;
  final String? beneficiaryBadge;
  final double amount;
  final bool allowEditAmount;
  final DateTime? initialDate;
  final PaymentRecord? initialPayment;
  final String actorUid;
  final Future<List<PaymentDuplicateMatch>> Function(
    String bancoOrigen,
    String numeroOperacion,
  )? onCheckDuplicate;

  const RegistrarPagoModal({
    super.key,
    required this.title,
    this.subtitle,
    this.beneficiaryLabel,
    this.beneficiaryBadge,
    required this.amount,
    this.allowEditAmount = false,
    this.initialDate,
    this.initialPayment,
    required this.actorUid,
    this.onCheckDuplicate,
  });

  static Future<RegistrarPagoResult?> show({
    required BuildContext context,
    required String title,
    String? subtitle,
    String? beneficiaryLabel,
    String? beneficiaryBadge,
    required double amount,
    bool allowEditAmount = false,
    DateTime? initialDate,
    PaymentRecord? initialPayment,
    required String actorUid,
    Future<List<PaymentDuplicateMatch>> Function(
      String bancoOrigen,
      String numeroOperacion,
    )? onCheckDuplicate,
  }) {
    return showDialog<RegistrarPagoResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RegistrarPagoModal(
        title: title,
        subtitle: subtitle,
        beneficiaryLabel: beneficiaryLabel,
        beneficiaryBadge: beneficiaryBadge,
        amount: amount,
        allowEditAmount: allowEditAmount,
        initialDate: initialDate,
        initialPayment: initialPayment,
        actorUid: actorUid,
        onCheckDuplicate: onCheckDuplicate,
      ),
    );
  }

  @override
  State<RegistrarPagoModal> createState() => _RegistrarPagoModalState();
}

class _RegistrarPagoModalState extends State<RegistrarPagoModal> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountCtrl;
  late final TextEditingController _customBankCtrl;
  late final TextEditingController _operationCtrl;
  late final TextEditingController _obsCtrl;

  late DateTime _fechaPago;
  late String _metodoPago;
  String? _selectedBank;

  bool _checkingDuplicate = false;
  List<PaymentDuplicateMatch> _duplicateMatches = const [];
  String? _lastCheckedDuplicateKey;
  bool _duplicateConfirmedByUser = false;

  @override
  void initState() {
    super.initState();
    final initP = widget.initialPayment;
    final now = DateTime.now();
    _fechaPago = initP?.fechaPago ?? widget.initialDate ?? DateTime(now.year, now.month, now.day);
    _metodoPago = initP?.metodoPago ?? PaymentRecord.metodoTransferencia;

    final initBank = initP?.bancoOrigen;
    if (initBank != null && initBank.isNotEmpty) {
      if (PaymentRecord.bancosChile.contains(initBank)) {
        _selectedBank = initBank;
        _customBankCtrl = TextEditingController();
      } else {
        _selectedBank = 'Otro';
        _customBankCtrl = TextEditingController(text: initBank);
      }
    } else {
      _selectedBank = PaymentRecord.bancosChile.first;
      _customBankCtrl = TextEditingController();
    }

    _amountCtrl = TextEditingController(
      text: widget.amount > 0 ? widget.amount.round().toString() : '',
    );
    _operationCtrl = TextEditingController(text: initP?.numeroOperacion ?? '');
    _obsCtrl = TextEditingController(text: initP?.observacionPago ?? '');
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _customBankCtrl.dispose();
    _operationCtrl.dispose();
    _obsCtrl.dispose();
    super.dispose();
  }

  bool get _requiresBankAndOp => PaymentRecord.requiresBankAndOperation(_metodoPago);

  String? get _resolvedBank {
    if (!_requiresBankAndOp && (_selectedBank == null || _selectedBank!.isEmpty)) {
      return null;
    }
    if (_selectedBank == 'Otro') {
      final custom = _customBankCtrl.text.trim();
      return custom.isEmpty ? null : custom;
    }
    return _selectedBank;
  }

  String? get _resolvedOperation =>
      PaymentRecord.normalizeOperationNumber(_operationCtrl.text);

  Future<void> _runDuplicateCheck({bool force = false}) async {
    final checker = widget.onCheckDuplicate;
    if (checker == null) {
      if (_duplicateMatches.isNotEmpty) {
        setState(() {
          _duplicateMatches = const [];
          _lastCheckedDuplicateKey = null;
          _duplicateConfirmedByUser = false;
        });
      }
      return;
    }

    final bank = _resolvedBank ?? '';
    final op = _resolvedOperation ?? '';
    final dupKey = PaymentRecord.buildDuplicateKey(
      bancoOrigen: bank,
      numeroOperacion: op,
    );
    if (dupKey == null) {
      if (_duplicateMatches.isNotEmpty || _lastCheckedDuplicateKey != null) {
        setState(() {
          _duplicateMatches = const [];
          _lastCheckedDuplicateKey = null;
          _duplicateConfirmedByUser = false;
        });
      }
      return;
    }
    if (!force && dupKey == _lastCheckedDuplicateKey) return;

    setState(() => _checkingDuplicate = true);
    try {
      final matches = await checker(bank, op);
      if (!mounted) return;
      setState(() {
        _duplicateMatches = matches;
        _lastCheckedDuplicateKey = dupKey;
        if (matches.isEmpty) _duplicateConfirmedByUser = false;
        _checkingDuplicate = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _checkingDuplicate = false);
    }
  }

  Future<void> _pickFechaPago() async {
    final picked = await showHeirlogDatePicker(
      context: context,
      initialDate: _fechaPago,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _fechaPago = DateTime(picked.year, picked.month, picked.day);
      });
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final resolvedAmount = widget.allowEditAmount
        ? (NumberUtils.parseClpInt(_amountCtrl.text)?.toDouble() ?? 0.0)
        : widget.amount;
    if (resolvedAmount <= 0 || !resolvedAmount.isFinite) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('El monto a registrar debe ser mayor a \$0.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    await _runDuplicateCheck();
    if (!mounted) return;

    if (_duplicateMatches.isNotEmpty && !_duplicateConfirmedByUser) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Se detectó un N° de operación duplicado en este banco. Revísalo y confirma explícitamente si corresponde continuar.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final payment = PaymentRecord(
      estadoPago: PaymentRecord.estadoPagado,
      fechaPago: _fechaPago,
      metodoPago: _metodoPago,
      bancoOrigen: _requiresBankAndOp ? _resolvedBank : null,
      numeroOperacion: _resolvedOperation,
      pagadoPor: widget.actorUid,
      pagadoAt: DateTime.now(),
      observacionPago: _obsCtrl.text.trim(),
      comprobanteKey: widget.initialPayment?.comprobanteKey,
      comprobanteMime: widget.initialPayment?.comprobanteMime,
      comprobanteSizeKb: widget.initialPayment?.comprobanteSizeKb,
      comprobanteSubidoAt: widget.initialPayment?.comprobanteSubidoAt,
    );

    Navigator.pop(
      context,
      RegistrarPagoResult(amount: resolvedAmount, payment: payment),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dateLabel = DateFormat('dd/MM/yyyy').format(_fechaPago);

    return AlertDialog(
      key: const Key('registrar_pago_modal'),
      backgroundColor: p.bgSurfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(22, 8, 22, 16),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: p.accentSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.payments_outlined, color: p.accentText, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (widget.subtitle != null && widget.subtitle!.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    widget.subtitle!,
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: adminResponsiveDialogWidth(context, 520),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Resumen beneficiario + monto
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.bgSurface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.beneficiaryLabel != null &&
                          widget.beneficiaryLabel!.trim().isNotEmpty) ...[
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              widget.beneficiaryLabel!,
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (widget.beneficiaryBadge != null &&
                                widget.beneficiaryBadge!.trim().isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: p.accentSoft,
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: p.accent.withValues(alpha: 0.45),
                                    width: 0.7,
                                  ),
                                ),
                                child: Text(
                                  widget.beneficiaryBadge!,
                                  style: TextStyle(
                                    color: p.accentText,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                      ],
                      if (widget.allowEditAmount)
                        TextFormField(
                          key: const Key('pago_amount_field'),
                          controller: _amountCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(
                            color: p.successText,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Monto a pagar (\$ CLP) *',
                            prefixIcon: const Icon(Icons.attach_money_rounded, size: 18),
                            filled: true,
                            fillColor: p.bgSurfaceElevated,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          validator: (v) {
                            final parsed = NumberUtils.parseClpInt(v ?? '');
                            if (parsed == null || parsed <= 0) {
                              return 'Ingresa un monto mayor a \$0';
                            }
                            return null;
                          },
                        )
                      else
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Monto a registrar:',
                              style: TextStyle(color: p.textSecondary, fontSize: 12),
                            ),
                            Text(
                              NumberUtils.formatClp(widget.amount),
                              style: TextStyle(
                                color: p.successText,
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Fecha de pago
                Text(
                  'Fecha de Pago *',
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                InkWell(
                  key: const Key('pago_fecha_picker'),
                  onTap: _pickFechaPago,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    decoration: BoxDecoration(
                      color: p.bgSurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.calendar_today_outlined, size: 16, color: p.accentText),
                        const SizedBox(width: 10),
                        Text(
                          dateLabel,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          'Cambiar',
                          style: TextStyle(
                            color: p.accentText,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // Medio de pago
                Text(
                  'Medio de Pago *',
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: PaymentRecord.metodosValidos.map((m) {
                    final selected = _metodoPago == m;
                    return ChoiceChip(
                      key: Key('pago_metodo_$m'),
                      label: Text(
                        PaymentRecord.metodosShortLabels[m] ?? m,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: selected ? p.accentText : p.textSecondary,
                        ),
                      ),
                      selected: selected,
                      selectedColor: p.accentSoft,
                      backgroundColor: p.bgSurface,
                      side: BorderSide(
                        color: selected ? p.accent : p.borderSubtle,
                      ),
                      onSelected: (_) {
                        setState(() {
                          _metodoPago = m;
                          _duplicateMatches = const [];
                          _lastCheckedDuplicateKey = null;
                          _duplicateConfirmedByUser = false;
                        });
                      },
                    );
                  }).toList(),
                ),
                if (_metodoPago == PaymentRecord.metodoEfectivo) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('pago_efectivo_doble_conformidad_notice'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.amber.withValues(alpha: 0.55)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.verified_user_outlined,
                          color: Colors.amber,
                          size: 18,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            'Doble Conformidad en Efectivo (VE-AAAA-NNNN): al confirmar se emitirá '
                            'un folio correlativo único con código SHA-256 en estado "Por confirmar recepción". '
                            'El beneficiario podrá confirmar en su APK o podrás cerrarlo por contingencia física con Vale de Caja PDF.',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 11.5,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),

                // Banco origen (requerido en Transferencia y Cheque)
                if (_requiresBankAndOp) ...[
                  DropdownButtonFormField<String>(
                    key: const Key('pago_banco_dropdown'),
                    initialValue: _selectedBank,
                    isExpanded: true,
                    dropdownColor: p.bgSurface,
                    style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      labelText: 'Banco Origen *',
                      prefixIcon: const Icon(Icons.account_balance_outlined, size: 18),
                      filled: true,
                      fillColor: p.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    items: PaymentRecord.bancosChile
                        .map((b) => DropdownMenuItem(
                              value: b,
                              child: Text(b, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (val) {
                      setState(() {
                        _selectedBank = val;
                        _duplicateMatches = const [];
                        _lastCheckedDuplicateKey = null;
                        _duplicateConfirmedByUser = false;
                      });
                      _runDuplicateCheck();
                    },
                    validator: (v) {
                      if (_requiresBankAndOp && (v == null || v.trim().isEmpty)) {
                        return 'Selecciona el banco de origen';
                      }
                      return null;
                    },
                  ),
                  if (_selectedBank == 'Otro') ...[
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const Key('pago_banco_otro_field'),
                      controller: _customBankCtrl,
                      style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                      decoration: InputDecoration(
                        labelText: 'Nombre del Banco / Entidad *',
                        filled: true,
                        fillColor: p.bgSurface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (_) => setState(() {
                        _lastCheckedDuplicateKey = null;
                        _duplicateConfirmedByUser = false;
                      }),
                      validator: (v) {
                        if (_requiresBankAndOp &&
                            _selectedBank == 'Otro' &&
                            (v == null || v.trim().length < 2)) {
                          return 'Especifica el banco o entidad';
                        }
                        return null;
                      },
                    ),
                  ],
                  const SizedBox(height: 12),
                ],

                // N° de operación / referencia
                Focus(
                  onFocusChange: (focused) {
                    if (!focused) _runDuplicateCheck();
                  },
                  child: TextFormField(
                    key: const Key('pago_numero_operacion_field'),
                    controller: _operationCtrl,
                    style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      labelText: _requiresBankAndOp
                          ? 'N° de Operación / Comprobante *'
                          : 'Referencia / Folio Interno (opcional)',
                      hintText: _metodoPago == PaymentRecord.metodoCheque
                          ? 'Ej: 00045821'
                          : 'Ej: 98451230',
                      prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                      suffixIcon: _checkingDuplicate
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            )
                          : null,
                      filled: true,
                      fillColor: p.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (_) {
                      setState(() {
                        _lastCheckedDuplicateKey = null;
                        _duplicateConfirmedByUser = false;
                      });
                    },
                    validator: (v) {
                      if (_requiresBankAndOp) {
                        final norm = PaymentRecord.normalizeOperationNumber(v);
                        if (norm == null || norm.length < 3) {
                          return 'Ingresa el N° de operación (mín. 3 caracteres)';
                        }
                      }
                      return null;
                    },
                  ),
                ),

                // Alerta anti-duplicados por tenant (bancoOrigen + numeroOperacion)
                if (_duplicateMatches.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('pago_duplicate_warning'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.amber.withValues(alpha: 0.65)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Alerta anti-duplicado detectada en tu empresa',
                                style: TextStyle(
                                  color: Colors.amber,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ..._duplicateMatches.take(3).map((m) {
                          final amtStr =
                              m.amount != null ? ' · ${NumberUtils.formatClp(m.amount)}' : '';
                          final dtStr = m.fechaPago != null
                              ? ' · ${DateFormat('dd/MM/yyyy').format(m.fechaPago!)}'
                              : '';
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              '• ${m.module}: ${m.summary}$amtStr$dtStr (${m.bancoOrigen} #${m.numeroOperacion})',
                              style: TextStyle(color: p.textPrimary, fontSize: 11.5),
                            ),
                          );
                        }),
                        const SizedBox(height: 4),
                        CheckboxListTile(
                          key: const Key('pago_duplicate_confirm_checkbox'),
                          value: _duplicateConfirmedByUser,
                          onChanged: (v) => setState(() => _duplicateConfirmedByUser = v ?? false),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            'Confirmo que el comprobante corresponde a un pago válido (ej. transferencia consolidada).',
                            style: TextStyle(color: p.textPrimary, fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),

                // Observaciones
                TextFormField(
                  key: const Key('pago_observacion_field'),
                  controller: _obsCtrl,
                  maxLines: 2,
                  maxLength: 300,
                  style: TextStyle(color: p.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    labelText: 'Observación / Nota interna (opcional)',
                    prefixIcon: const Icon(Icons.notes_outlined, size: 18),
                    filled: true,
                    fillColor: p.bgSurface,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),

                // Reserva Etapa 2 (Cloudflare R2 · Bloque 8A — 0 Firebase Storage)
                Container(
                  key: const Key('pago_r2_reserved_notice'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.bgSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.cloud_outlined, size: 16, color: p.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Comprobante adjunto (Cloudflare R2 · Fase 5): campos reservados sin cargo de Firebase Storage. '
                          'El registro quedará trazado como "Sin comprobante adjunto" hasta habilitar R2.',
                          style: TextStyle(color: p.textSecondary, fontSize: 11, height: 1.35),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancelar', style: TextStyle(color: p.textSecondary)),
        ),
        ElevatedButton.icon(
          key: const Key('pago_confirm_btn'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.isDark(context) ? Colors.white : p.accent,
            foregroundColor: AppTheme.isDark(context) ? Colors.black : Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: _checkingDuplicate ? null : _submit,
          icon: const Icon(Icons.check_circle_outline, size: 18),
          label: const Text(
            'Confirmar Pago',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}

