/// Máquina de hitos operativos canónica para el ciclo de vida de un viaje (`ARQ-004`).
/// Centraliza valores persistidos en Firestore, etiquetas de UI, detección T1/T2
/// y transiciones estrictas hacia adelante sin retrocesos.
enum TripMilestone {
  borrador('Borrador', 'Borrador'),
  asignado('Asignado', 'Asignado'),
  enRutaOrigen('En Ruta a Origen', 'En Ruta a Origen'),
  enFaenaCarga('En Faena (Carga / Retiro)', 'En Faena (Carga / Retiro)'),
  enRutaDestino('En Ruta a Destino', 'En Ruta a Destino'),
  enDestinoDescarga('Llegada a Destino (Descarga)', 'Llegada a Destino (Descarga)'),
  retornoBase('Retorno a Base / Cierre', 'Retorno a Base / Cierre'),
  finalizado('Finalizado', 'Finalizado'),
  cancelado('Cancelado', 'Cancelado');

  /// Etiqueta canónica estable persistida en `viajes.hitoActual` (compatible con UI actual).
  final String persistedValue;

  /// Texto legible en español para cabina y web.
  final String label;

  const TripMilestone(this.persistedValue, this.label);

  /// Secuencia estricta hacia adelante:
  /// `asignado → enRutaOrigen → enFaenaCarga → enRutaDestino → enDestinoDescarga → retornoBase → finalizado`.
  TripMilestone? get next => switch (this) {
        TripMilestone.borrador => null,
        TripMilestone.asignado => TripMilestone.enRutaOrigen,
        TripMilestone.enRutaOrigen => TripMilestone.enFaenaCarga,
        TripMilestone.enFaenaCarga => TripMilestone.enRutaDestino,
        TripMilestone.enRutaDestino => TripMilestone.enDestinoDescarga,
        TripMilestone.enDestinoDescarga => TripMilestone.retornoBase,
        TripMilestone.retornoBase => TripMilestone.finalizado,
        TripMilestone.finalizado => null,
        TripMilestone.cancelado => null,
      };

  /// `true` para `{enRutaDestino, enDestinoDescarga, retornoBase, finalizado}`.
  bool get isInTramoT2 =>
      this == TripMilestone.enRutaDestino ||
      this == TripMilestone.enDestinoDescarga ||
      this == TripMilestone.retornoBase ||
      this == TripMilestone.finalizado;

  /// `true` únicamente en faena / planta de carga (`enFaenaCarga`).
  bool get isInFaena => this == TripMilestone.enFaenaCarga;

  /// `true` cuando el botón **Finalizar** debe destacarse visualmente (`enDestinoDescarga`, `retornoBase`).
  bool get shouldHighlightFinish =>
      this == TripMilestone.enDestinoDescarga || this == TripMilestone.retornoBase;

  static String _normalize(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Mapea de forma determinística todos los literales legacy y actuales a [TripMilestone].
  /// Verifica primero las coincidencias más específicas para garantizar que
  /// `'En Tránsito a Destino'` jamás caiga en [enDestinoDescarga].
  static TripMilestone fromRaw(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return TripMilestone.enRutaOrigen;
    }

    final norm = _normalize(raw);

    for (final m in TripMilestone.values) {
      if (_normalize(m.name) == norm || _normalize(m.persistedValue) == norm) {
        return m;
      }
    }

    if (norm.contains('cancel') || norm.contains('anulad')) {
      return TripMilestone.cancelado;
    }
    if (norm.contains('finaliz') || norm.contains('completad')) {
      return TripMilestone.finalizado;
    }
    if (norm.contains('borrador') || norm.contains('draft')) {
      return TripMilestone.borrador;
    }
    if (norm.contains('retorno') || norm.contains('cierre')) {
      return TripMilestone.retornoBase;
    }

    // Coincidencias específicas de tránsito/ruta a destino ANTES de evaluar 'destino' genérico
    if (norm.contains('ruta a destino') ||
        norm.contains('transito a destino') ||
        norm.contains('rumbo a destino') ||
        norm.contains('rumbo a puerto') ||
        norm.contains('transito a cliente') ||
        (norm.contains('en ruta a ') &&
            !norm.contains('origen') &&
            !norm.contains('carga') &&
            !norm.contains('base'))) {
      return TripMilestone.enRutaDestino;
    }

    if (norm.contains('llegada a destino') ||
        norm.contains('en destino') ||
        norm.contains('destino final') ||
        norm.contains('descarga') ||
        norm.contains('entrega') ||
        norm.contains('devolucion')) {
      return TripMilestone.enDestinoDescarga;
    }

    if (norm.contains('en faena') ||
        norm.contains('faena') ||
        norm.contains('en planta') ||
        norm.contains('en carga') ||
        norm.contains('cargando') ||
        norm.contains('en cliente') ||
        norm.contains('en origen') ||
        norm.contains('antepuerto') ||
        norm.contains('en puerto') ||
        norm.contains('en deposito') ||
        norm.contains('retiro')) {
      return TripMilestone.enFaenaCarga;
    }

    if (norm.contains('ruta a origen') ||
        norm.contains('transito a carga') ||
        norm.contains('transito inicial') ||
        norm.contains('a carga') ||
        norm.contains('transito a puerto') ||
        norm.contains('en ruta') ||
        norm.contains('en transito')) {
      return TripMilestone.enRutaOrigen;
    }

    if (norm.contains('asignad') ||
        norm == 'inicio' ||
        norm.contains('en base') ||
        norm.contains('preparacion')) {
      return TripMilestone.asignado;
    }

    return TripMilestone.enRutaOrigen;
  }
}

