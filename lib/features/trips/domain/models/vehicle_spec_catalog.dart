import 'vehicle_model.dart';

/// Catálogo técnico puro multi-rubro para unidades motorizadas y semirremolques/ramplas.
class VehicleSpecCatalog {
  static const String subtipoRamplaFurgon = 'Semirremolque Furgón (sin motor)';

  static const List<String> subtiposMotorizado = [
    'Tractocamión',
    'Camión Rígido',
    'Camión 3/4',
    'Furgón / Van Carga',
    'Transporte de Pasajeros',
    'Camioneta / Escolta',
  ];

  static const List<String> subtiposRampla = [
    'Portacontenedor',
    'Plana / Abierta',
    subtipoRamplaFurgon,
    'Frigorífico / Reefer',
    'Tolva / Batea',
    'Estanque / Cisterna',
    'Cama Baja / Lowboy',
    'Forestal / Atrilera',
  ];

  static const List<String> configuracionesTraccion = ['4x2', '6x2', '6x4', '8x4'];
  static const List<String> rodadosEjeApoyo = [
    'Rodado Doble (2RD · 18t)',
    'Rodado Simple (RSRD · 16t)',
  ];
  static const Map<String, String> configuracionesEjesMop = {
    '3RD': '3RD (25 t) · Trídem rodado doble',
    'RSRDRD': 'RS+2RD (23 t) · 1 simple + 2 dobles',
    '2RS+RD': '2RS+RD (21 t) · 2 simples + 1 doble',
    '3RS': '3RS (19 t) · Trídem rodado simple',
    'RD_2RD': 'RD_2RD (29 t si >2,40 m · 11+18 t)',
    '2RD': '2RD (18 t) · Tándem rodado doble',
    '2RS': '2RS (14 t) · Tándem rodado simple',
    'RD_RD': 'RD_RD (22 t si >2,40 m · 11+11 t)',
    'RD': 'RD (11 t) · 1 eje rodado doble',
  };
  static const Map<String, String> configuracionesEjesMopShort = {
    '3RD': 'Trídem 3RD (25 t)',
    'RSRDRD': 'RS+2RD (23 t)',
    '2RS+RD': '2RS+RD (21 t)',
    '3RS': 'Trídem 3RS (19 t)',
    'RD_2RD': 'RD_2RD (>2,40 m)',
    '2RD': 'Tándem 2RD (18 t)',
    '2RS': 'Tándem 2RS (14 t)',
    'RD_RD': '2 Sep. RD_RD',
    'RD': '1 Eje RD (11 t)',
  };
  static const List<String> traccionesRequeridas = ['4x2', '6x2 / 6x4', 'Solo 6x4', '8x4'];

  /// Taras estándar de contenedores vacíos y equipo auxiliar según D.S. 158 MOP (`CNT-029`).
  static const Map<String, double> tarasContenedorTon = {
    "20' Dry": 2.3,
    "40' Dry": 3.8,
    "40' HC": 3.9,
    "20' Reefer": 3.1,
    "40' Reefer": 4.7,
    "40' HC Reefer": 4.8,
    "2×20' Dry": 4.6,
    "45' HC": 4.8,
  };
  static const double taraGensetEstandarTon = 0.9;
  static const double margenCombustibleOperacionalTon = 0.5;
  static const List<String> tiposSuspension = ['Neumática', 'Paquete de Resortes', 'Mixta'];
  static const List<String> enganchesTracto = ['Quinta Rueda 2"', 'Quinta Rueda 3.5"'];
  static const List<String> enganchesPortacontenedor = ['Quinta Rueda', 'Lanza / Dolly'];
  static const List<String> enganchesRigido = ['Sin enganche', 'Lanza / Carro'];
  static const List<String> carroceriasRigido = [
    'Plana',
    'Furgón Seco',
    'Frigorífico',
    'Tolva',
    'Estanque',
    'Grúa Pluma',
    'Ganadero',
  ];
  static const List<String> usosVanCarga = ['Carga Seca', 'Refrigerado', 'Congelado'];
  static const List<String> configuracionesContenedor = [
    "1×20'",
    "2×20'",
    "1×40'",
    "1×40' HC",
    "1×45'",
  ];
  static const List<String> tiposPisoPlana = ['Madera', 'Acero / Diamantado', 'Mixto'];
  static const List<String> tiposBarandaPlana = [
    'Sin baranda',
    'Baranda baja',
    'Baranda alta',
    'Estacas / Atriles',
  ];
  static const List<String> cargasPlana = [
    'Carga General',
    'Madera / Forestal',
    'Acero / Bobinas',
    'Maquinaria',
    'Contenedores',
  ];
  static const List<String> tiposPuertaFurgon = [
    'Doble hoja',
    'Cortina / Roll-up',
    'Puerta lateral',
  ];
  static const List<String> tiposDescargaTolva = [
    'Volteo trasero',
    'Volteo lateral',
    'Descarga inferior',
  ];
  static const List<String> materialesTolva = ['Acero Hardox', 'Acero Carbono', 'Aluminio'];
  static const List<String> carpasTolva = ['Manual', 'Eléctrica', 'Sin carpa'];
  static const List<String> cargasTolva = [
    'Áridos',
    'Minería / Concentrado',
    'Granos / Agrícola',
    'Asfalto',
    'Escombros',
  ];
  static const List<String> tiposCargaEstanque = [
    'Combustible',
    'Químicos',
    'Grado Alimenticio',
    'Agua Industrial',
    'Silo / Polvo',
  ];
  static const List<String> sistemasDescargaEstanque = ['Gravedad', 'Bomba', 'Presurizado'];
  static const List<String> configuracionesCamaBaja = [
    'Cuello desmontable',
    'Rampas hidráulicas',
    'Rampas mecánicas',
  ];
  static const List<String> largosTrozaForestal = ['Metro ruma', 'Estándar 2.44m+', 'Mixto'];
  static const List<String> clasesCargaPeligrosa = [
    'Clase 1 - Explosivos',
    'Clase 2 - Gases',
    'Clase 3 - Líquidos Inflamables',
    'Clase 4 - Sólidos Inflamables',
    'Clase 5 - Comburentes',
    'Clase 6 - Tóxicos',
    'Clase 8 - Corrosivos',
    'Clase 9 - Misceláneos',
  ];

  /// Devuelve etiqueta corta y clara del subtipo motorizado para selectores y tarjetas de Despacho
  /// (`Tracto`, `Rígido`, `3/4`, `Furgón`, `Camioneta`, `Pasajeros`).
  static String shortMotorizedSubtypeLabel(String? subtipoVehiculo) {
    final clean = (subtipoVehiculo ?? '').trim();
    if (clean.isEmpty) return 'Tracto';
    final low = clean.toLowerCase();
    if (low.contains('tracto')) return 'Tracto';
    if (low.contains('rígido') || low.contains('rigido')) return 'Rígido';
    if (low.contains('3/4')) return '3/4';
    if (low.contains('furg') || low.contains('van')) return 'Furgón';
    if (low.contains('camioneta') || low.contains('escolta')) return 'Camioneta';
    if (low.contains('pasajero') || low.contains('bus')) return 'Pasajeros';
    return clean.split(' / ').first;
  }

  /// Normaliza subtipos legacy de rampla ('Plana' -> 'Plana / Abierta', etc.)
  static String normalizeRamplaSubtype(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return subtiposRampla.first;
    if (subtiposRampla.contains(s)) return s;
    final low = s.toLowerCase();
    if (low.contains('plana')) return 'Plana / Abierta';
    if (low.contains('furg')) return subtipoRamplaFurgon;
    if (low.contains('frigo') || low.contains('reefer')) return 'Frigorífico / Reefer';
    if (low.contains('tolva') || low.contains('batea')) return 'Tolva / Batea';
    if (low.contains('estanque') || low.contains('cisterna')) return 'Estanque / Cisterna';
    if (low.contains('cama') || low.contains('lowboy')) return 'Cama Baja / Lowboy';
    if (low.contains('forestal') || low.contains('atril')) return 'Forestal / Atrilera';
    return subtiposRampla.first;
  }

  /// Extrae configuraciones de contenedor desde `configuracionesContenedor` o `capacidadesContenedor` (retrocompatible).
  static List<String> getContainerConfigs(Map<String, dynamic> specs) {
    final raw = (specs['configuracionesContenedor'] as List?) ??
        (specs['capacidadesContenedor'] as List?) ??
        const [];
    return raw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
  }

  /// Sincroniza cantidad de ejes recomendada según tracción de motorizado.
  static int? axlesForTraction(String? traccion) {
    switch ((traccion ?? '').trim().toLowerCase()) {
      case '4x2':
        return 2;
      case '6x2':
      case '6x4':
        return 3;
      case '8x4':
        return 4;
      default:
        return null;
    }
  }

  /// Normaliza códigos MOP equivalentes (ej. `RS+2RD` -> `RSRDRD`, `2RSRD` -> `2RS+RD`).
  static String normalizeMopTrailerCode(String? raw) {
    final clean = (raw ?? '').trim().toUpperCase().replaceAll(' ', '');
    return switch (clean) {
      'RS+2RD' || 'RS_2RD' || 'RSRDRD' => 'RSRDRD',
      '2RS+RD' || '2RS_RD' || '2RSRD' => '2RS+RD',
      _ => clean,
    };
  }

  /// Sincroniza cantidad de ejes recomendada según código MOP de semirremolque.
  static int? axlesForMopTrailer(String? mopCode) {
    switch (normalizeMopTrailerCode(mopCode)) {
      case '3RD':
      case 'RSRDRD':
      case '2RS+RD':
      case '3RS':
      case 'RD_2RD':
        return 3;
      case '2RD':
      case '2RS':
      case 'RD_RD':
        return 2;
      case 'RD':
      case 'RS':
        return 1;
      default:
        return null;
    }
  }

  /// Genera TODOS los chips técnicos reales de un semirremolque (sin tope de 5) para la ficha de Despacho.
  static List<String> buildAllTrailerDetailChips(VehicleModel trailer) {
    final specs = trailer.especificacionesTecnicas;
    final chips = <String>[];

    void addChip(String? text) {
      final clean = (text ?? '').trim();
      if (clean.isNotEmpty && !chips.contains(clean)) {
        chips.add(clean);
      }
    }

    final sub = normalizeRamplaSubtype(trailer.subtipoRampla);
    addChip(sub.split(' / ').first);

    final mopEjesKey = specs['configuracionEjesMop']?.toString();
    if (mopEjesKey != null && configuracionesEjesMopShort.containsKey(mopEjesKey)) {
      addChip(configuracionesEjesMopShort[mopEjesKey]);
    } else if (trailer.cantidadEjes != null) {
      addChip('${trailer.cantidadEjes} ejes');
    }

    final contConfigs = getContainerConfigs(specs);
    for (final c in contConfigs) {
      addChip(c);
    }

    if (sub == 'Portacontenedor') {
      if (specs['soporteReeferGenset'] == true) addChip('Genset');
      if (specs['extensible'] == true) addChip('Extensible');
      if (specs['tipoEnganche'] != null) addChip(specs['tipoEnganche'].toString());
    } else if (sub == 'Plana / Abierta') {
      if (specs['pinasTwistLocks'] == true) addChip('Piñas / Twist-locks');
      if (specs['tipoPiso'] != null) addChip('Piso ${specs['tipoPiso']}');
      if (specs['barandas'] != null) addChip(specs['barandas'].toString());
      if ((specs['largoM'] as num?) != null) addChip('${specs['largoM']} m');
      for (final c in ((specs['cargasPermitidas'] as List?) ?? const [])) {
        addChip(c.toString());
      }
    } else if (sub == subtipoRamplaFurgon) {
      if (specs['capacidadPallets'] != null) addChip('${specs['capacidadPallets']} pallets');
      if (specs['capacidadM3'] != null) addChip('${specs['capacidadM3']} m³');
      if (specs['tipoPuerta'] != null) addChip(specs['tipoPuerta'].toString());
      if (specs['rampaHidraulica'] == true) addChip('Rampa Hidr.');
    } else if (sub == 'Frigorífico / Reefer') {
      if (specs['tempMinC'] != null || specs['tempMaxC'] != null) {
        addChip('${specs['tempMinC'] ?? ''}°/${specs['tempMaxC'] ?? ''}°C');
      }
      if (specs['biTemperatura'] == true) addChip('Bi-Temp');
      if (specs['capacidadPallets'] != null) addChip('${specs['capacidadPallets']} pallets');
    } else if (sub == 'Tolva / Batea') {
      if (specs['capacidadM3'] != null) addChip('${specs['capacidadM3']} m³');
      if (specs['tipoDescarga'] != null) addChip(specs['tipoDescarga'].toString());
      if (specs['material'] != null) addChip(specs['material'].toString());
    } else if (sub == 'Estanque / Cisterna') {
      if (specs['capacidadLitros'] != null) addChip('${specs['capacidadLitros']} L');
      if (specs['tipoCarga'] != null) addChip(specs['tipoCarga'].toString());
      if (specs['sistemaDescarga'] != null) addChip(specs['sistemaDescarga'].toString());
    } else if (sub == 'Cama Baja / Lowboy') {
      if (specs['configuracionCamaBaja'] != null) addChip(specs['configuracionCamaBaja'].toString());
      if (specs['largoCamaM'] != null) addChip('${specs['largoCamaM']} m');
      if (specs['ejeDireccionable'] == true) addChip('Eje Direcc.');
    } else if (sub == 'Forestal / Atrilera') {
      if (specs['cantidadAtriles'] != null) addChip('${specs['cantidadAtriles']} atriles');
      if (specs['largoTroza'] != null) addChip(specs['largoTroza'].toString());
      if (specs['gruaAutocargable'] == true) addChip('Grúa');
    }

    if (trailer.capacidadCargaTon != null) {
      addChip('${trailer.capacidadCargaTon!.toStringAsFixed(trailer.capacidadCargaTon! % 1 == 0 ? 0 : 1)} t');
    }
    if (trailer.tipoSuspension != null && trailer.tipoSuspension!.isNotEmpty) {
      addChip(trailer.tipoSuspension);
    }
    if (trailer.habilitadoCargasPeligrosas) {
      addChip(trailer.claseCargaPeligrosa ?? 'Cargas Peligrosas');
    }

    return chips;
  }

  /// Genera entre 2 y 5 chips cortos y legibles con los datos técnicos configurados.
  static List<String> buildVehicleSpecBadges(VehicleModel vehicle) {
    final specs = vehicle.especificacionesTecnicas;
    final badges = <String>[];

    void addChip(String? text) {
      final clean = (text ?? '').trim();
      if (clean.isNotEmpty && !badges.contains(clean) && badges.length < 5) {
        badges.add(clean);
      }
    }

    if (vehicle.isSemirremolque) {
      final sub = normalizeRamplaSubtype(vehicle.subtipoRampla);
      addChip(sub.split(' / ').first);
      final mopEjesKey = specs['configuracionEjesMop']?.toString();
      if (mopEjesKey != null && configuracionesEjesMopShort.containsKey(mopEjesKey)) {
        addChip(configuracionesEjesMopShort[mopEjesKey]);
      }

      if (sub == 'Portacontenedor') {
        final caps = getContainerConfigs(specs);
        if (caps.isNotEmpty) addChip(caps.take(2).join(' · '));
        if (specs['soporteReeferGenset'] == true) addChip('Genset');
        if (specs['extensible'] == true) addChip('Extensible');
      } else if (sub == 'Plana / Abierta') {
        final caps = getContainerConfigs(specs);
        if (specs['pinasTwistLocks'] == true) addChip('Twist-locks');
        if (caps.isNotEmpty) addChip(caps.take(2).join(' · '));
        if ((specs['largoM'] as num?) != null) addChip('${specs['largoM']} m');
        if (specs['barandas'] != null) addChip(specs['barandas'].toString());
      } else if (sub == subtipoRamplaFurgon) {
        if (specs['capacidadPallets'] != null) addChip('${specs['capacidadPallets']} pallets');
        if (specs['capacidadM3'] != null) addChip('${specs['capacidadM3']} m³');
        if (specs['rampaHidraulica'] == true) addChip('Rampa Hidr.');
      } else if (sub == 'Frigorífico / Reefer') {
        if (specs['tempMinC'] != null || specs['tempMaxC'] != null) {
          addChip('${specs['tempMinC'] ?? ''}°/${specs['tempMaxC'] ?? ''}°C');
        }
        if (specs['biTemperatura'] == true) addChip('Bi-Temp');
        if (specs['capacidadPallets'] != null) addChip('${specs['capacidadPallets']} pallets');
      } else if (sub == 'Tolva / Batea') {
        if (specs['capacidadM3'] != null) addChip('${specs['capacidadM3']} m³');
        if (specs['tipoDescarga'] != null) addChip(specs['tipoDescarga'].toString());
        final cargas = ((specs['cargasPermitidas'] as List?) ?? const []).map((e) => e.toString()).toList();
        if (cargas.isNotEmpty) addChip(cargas.first);
      } else if (sub == 'Estanque / Cisterna') {
        if (specs['capacidadLitros'] != null) addChip('${specs['capacidadLitros']} L');
        if (specs['tipoCarga'] != null) addChip(specs['tipoCarga'].toString());
        if (specs['sistemaDescarga'] != null) addChip(specs['sistemaDescarga'].toString());
      } else if (sub == 'Cama Baja / Lowboy') {
        if (specs['configuracionCamaBaja'] != null) addChip(specs['configuracionCamaBaja'].toString());
        if (specs['largoCamaM'] != null) addChip('${specs['largoCamaM']} m');
        if (specs['ejeDireccionable'] == true) addChip('Eje Direcc.');
      } else if (sub == 'Forestal / Atrilera') {
        if (specs['cantidadAtriles'] != null) addChip('${specs['cantidadAtriles']} atriles');
        if (specs['largoTroza'] != null) addChip(specs['largoTroza'].toString());
        if (specs['gruaAutocargable'] == true) addChip('Grúa');
      }
    } else {
      final sub = vehicle.subtipoVehiculo;
      if (sub != 'Tractocamión') addChip(sub.split(' / ').first);

      final rodadoApoyo = specs['rodadoEjeApoyo']?.toString() ?? '';
      final traccionLabel = (vehicle.configuracionTraccion == '6x2' && rodadoApoyo.isNotEmpty)
          ? (rodadoApoyo.contains('Simple') ? '6x2 Simple' : '6x2 Doble')
          : (vehicle.configuracionTraccion ?? '');
      final axisTraction = [
        if (vehicle.cantidadEjes != null) '${vehicle.cantidadEjes} ejes',
        if (traccionLabel.isNotEmpty) traccionLabel,
      ].join(' · ');
      if (axisTraction.isNotEmpty) addChip(axisTraction);

      if (sub == 'Tractocamión') {
        if (specs['tipoEnganche'] != null) addChip(specs['tipoEnganche'].toString());
        if (specs['kitHidraulico'] == true) addChip('Kit Hidráulico');
        if (specs['tomaFuerzaPto'] == true) addChip('PTO');
      } else if (sub == 'Camión Rígido' || sub == 'Camión 3/4') {
        if (specs['carroceria'] != null) addChip(specs['carroceria'].toString());
        if (specs['rampaHidraulica'] == true) addChip('Rampa Hidr.');
      } else if (sub == 'Furgón / Van Carga') {
        if (specs['usoVan'] != null) addChip(specs['usoVan'].toString());
        if (specs['capacidadM3'] != null) addChip('${specs['capacidadM3']} m³');
      } else if (sub == 'Transporte de Pasajeros') {
        if (specs['cantidadAsientos'] != null) addChip('${specs['cantidadAsientos']} asientos');
        if (specs['estandarMinero'] == true) addChip('Estándar minero');
      } else if (sub == 'Camioneta / Escolta') {
        if (specs['traccion4x4'] == true) addChip('4x4');
        if (specs['habilitadaEscolta'] == true) addChip('Escolta');
        if (specs['estandarMinero'] == true) addChip('Estándar minero');
      }
    }

    if (vehicle.capacidadCargaTon != null && badges.length < 5) {
      addChip('${vehicle.capacidadCargaTon!.toStringAsFixed(vehicle.capacidadCargaTon! % 1 == 0 ? 0 : 1)} t');
    }
    if (vehicle.habilitadoCargasPeligrosas && badges.length < 5) {
      addChip('Cargas Peligrosas');
    }

    return badges;
  }

  /// Evalúa compatibilidad preventiva (NO bloqueante) entre la operación y el semirremolque elegido.
  static String? evaluateTrailerCompatibilityWarning({
    required String tipoOperacion,
    required VehicleModel? trailer,
    String? containerSizeHint,
  }) {
    if (trailer == null) return null;
    final op = tipoOperacion.trim().toLowerCase();
    final isContainerOp = op == 'importacion' || op == 'exportacion';
    if (!isContainerOp) return null;

    final sub = normalizeRamplaSubtype(trailer.subtipoRampla);
    final specs = trailer.especificacionesTecnicas;

    if (sub == 'Tolva / Batea' ||
        sub == 'Estanque / Cisterna' ||
        sub == 'Forestal / Atrilera' ||
        sub == subtipoRamplaFurgon ||
        sub == 'Frigorífico / Reefer') {
      return 'Advertencia: La rampla ${trailer.patente} ($sub) no es habitual para operación de contenedores ($tipoOperacion).';
    }

    if (sub == 'Plana / Abierta') {
      final hasTwistLocks = specs['pinasTwistLocks'] == true;
      final caps = getContainerConfigs(specs);
      if (!hasTwistLocks) {
        return 'Advertencia: La rampla plana ${trailer.patente} no tiene registrados Piñas / Twist-locks para contenedores.';
      }
      final sizeHint = (containerSizeHint ?? '').trim().toUpperCase();
      if (caps.isNotEmpty && sizeHint.isNotEmpty) {
        if ((sizeHint.contains('2×20') || sizeHint.contains('2X20')) &&
            !caps.any((c) => c.toUpperCase().contains('2×20') || c.toUpperCase().contains('2X20'))) {
          return 'Advertencia: La plana ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 2×20\'.';
        }
        if (sizeHint.contains('45') && !caps.any((c) => c.contains('45'))) {
          return 'Advertencia: La plana ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 45\'.';
        }
        if (sizeHint.contains('40') && !caps.any((c) => c.contains('40') || c.contains('45'))) {
          return 'Advertencia: La plana ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 40\'.';
        }
        if (sizeHint.contains('20') && !caps.any((c) => c.contains('20'))) {
          return 'Advertencia: La plana ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 20\'.';
        }
      }
      if ((sizeHint.contains('REEFER') || sizeHint.contains('FRIGO')) &&
          !trailer.tieneEquipoAuxiliar &&
          specs['soporteReeferGenset'] != true) {
        return 'Advertencia: La plana ${trailer.patente} no declara soporte Reefer / Genset en su ficha.';
      }
      return null;
    }

    if (sub == 'Portacontenedor') {
      final caps = getContainerConfigs(specs);
      final sizeHint = (containerSizeHint ?? '').trim().toUpperCase();
      if (caps.isNotEmpty && sizeHint.isNotEmpty) {
        if ((sizeHint.contains('2×20') || sizeHint.contains('2X20')) &&
            !caps.any((c) => c.toUpperCase().contains('2×20') || c.toUpperCase().contains('2X20'))) {
          return 'Advertencia: ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 2×20\'.';
        }
        if (sizeHint.contains('45') && !caps.any((c) => c.contains('45'))) {
          return 'Advertencia: ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 45\'.';
        }
        if (sizeHint.contains('40') && !caps.any((c) => c.contains('40') || c.contains('45'))) {
          return 'Advertencia: ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 40\'.';
        }
        if (sizeHint.contains('20') && !caps.any((c) => c.contains('20'))) {
          return 'Advertencia: ${trailer.patente} solo declara capacidad (${caps.join(', ')}) y no 20\'.';
        }
      }
      if ((sizeHint.contains('REEFER') || sizeHint.contains('FRIGO')) &&
          !trailer.tieneEquipoAuxiliar &&
          specs['soporteReeferGenset'] != true) {
        return 'Advertencia: ${trailer.patente} no declara soporte Reefer / Genset en su ficha.';
      }
    }

    return null;
  }
}

