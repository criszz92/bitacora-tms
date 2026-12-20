/// Fuente única de verdad de marca, paquete e infraestructura OTA para HEIRLOG TMS (`B09A`).
///
/// Centraliza nombres comerciales y reglas del canal OTA sin hardcodear
/// referencias a clientes mandantes (Medlog/Ziyu) ni marcas legacy (`Bitácora`).
class AppBranding {
  AppBranding._();

  static const String appName = 'HEIRLOG TMS';
  static const String appShortName = 'HEIRLOG';
  static const String appTagline =
      'Plataforma SaaS de Gestión de Transporte y Flota';
  static const String driverAppBarTitle = 'HEIRLOG TMS · Cabina';
  static const String driverKeepAliveTitle = 'HEIRLOG TMS - Jornada Activa';
  static const String adminFooterSubtitle = 'Gestión de Transporte y Flota';
  static const String pdfBrandFooter = 'Generado con HEIRLOG TMS';

  static const String androidPackageId = 'cl.heirlog.tms';
  static const String otaApkFilename = 'heirlog-tms.apk';
  static const String iconAsset = 'assets/branding/heirlog_icon_1024.png';
  static const String logoHorizontalAsset =
      'assets/branding/heirlog_logo_horizontal.png';

  /// Hosts HTTPS oficiales permitidos para descarga de APKs OTA (`SEC-013`).
  static const Set<String> otaAllowedHosts = <String>{
    'firebasestorage.googleapis.com',
    'storage.googleapis.com',
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  /// Prefijos de ruta válidos en GitHub Releases para el repositorio oficial.
  static const List<String> otaAllowedGithubPathPrefixes = <String>[
    '/criszz92/bitacora-tms/releases/',
    '/criszz92/heirlog-tms/releases/',
  ];

  /// Prefijos de bucket Firebase/GCS oficiales del proyecto.
  static const List<String> otaAllowedStorageBucketPrefixes = <String>[
    'bitacora-tms.',
    'heirlog-tms.',
  ];
}

