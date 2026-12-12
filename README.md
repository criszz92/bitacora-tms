# HEIRLOG TMS

Sistema integral de gestión de transporte de carga y flotas (**Transportation Management System**) desarrollado en **Flutter** para operación web administrativa y aplicación móvil Android en cabina.

## Stack Tecnológico

- **Frontend / Cliente:** Flutter (Web + Android), Dart SDK `^3.10.4`
- **Gestión de estado y ruteo:** Riverpod (`flutter_riverpod`) y `go_router`
- **Backend y datos:** Firebase (Authentication, Cloud Firestore, Cloud Storage, Firebase Hosting, Cloud Messaging)
- **Telemetría y mapas:** `flutter_map`, `maplibre_gl`, `geolocator`, integración por tenant con ModoGPS/Wialon
- **Reportes y conciliación:** `pdf`, `printing`, `spreadsheet_decoder`, `csv`, `syncfusion_flutter_pdf`

## Estructura del Proyecto

- `lib/core/` — Configuración base, ruteador (`app_router.dart`), tema (`app_theme.dart`), servicios transversales y utilidades financieras/operativas.
- `lib/features/admin/` — Panel Web administrativo (Dashboard KPI/F29, Despacho Central, Torre de Control, Clientes y Tarifario, Cotizador, Conciliación, Viáticos, Flota, Conductores, Mantenimiento, Liquidaciones, Remuneraciones, Rendimiento & Diésel, Analítica e Informes Mensuales).
- `lib/features/driver/` — Aplicación de cabina para conductores (jornadas, viajes programados/en ruta, navegador de cabina, cierre de viaje, viáticos y resumen mensual).
- `lib/features/trips/` — Modelos, repositorios, servicios de rutas/MOP/distancias y formularios de viajes y gastos.
- `lib/features/auth/` — Autenticación, perfiles de usuario e invitaciones multi-empresa.
- `lib/features/chat/` — Radio PTT de flota y avisos masivos.
- `test/` — Pruebas unitarias y de lógica de dominio.
- `docs/auditoria_v2/` — Auditoría integral v2 y hoja de ruta vigente.

## Requisitos Locales

- **Flutter SDK** compatible con Dart `^3.10.4`
- **Android SDK / JDK** (para compilar la APK de cabina)
- **Firebase CLI** y **Node.js** (solo si se requiere trabajar con reglas, hosting o `functions/`)

## Comandos Principales

```bash
# Instalar dependencias
flutter pub get

# Análisis estático
flutter analyze --no-pub

# Ejecutar suite de pruebas
flutter test --no-pub

# Compilar panel administrativo Web
flutter build web --release

# Compilar aplicación móvil Android (APK)
flutter build apk --release
```

## Seguridad e Higiene del Repositorio

> **Advertencia:** Este repositorio NO debe contener credenciales ni datos reales de clientes o producción.

- **Nunca commitear** tokens de API o integración (ModoGPS/Wialon, Groq, GitHub OAuth), archivos `.env`, `key.properties`, `*.jks` ni `*.keystore`.
- **Nunca commitear** planillas comerciales o de facturación real (`*.xlsx`, `*.csv`), exportaciones GPS (`*.wlp`), dumps de Firestore (`backups/`) ni scripts desechables (`scratch/`).
- Las credenciales de integraciones por empresa deben configurarse únicamente en Firestore / variables seguras de entorno, nunca hardcodeadas en el código fuente cliente.

## Plan Maestro y Documentación

La hoja de ruta oficial de remediación, seguridad y evolución del producto se encuentra en:

- [Plan Maestro de Remediación (`docs/auditoria_v2/05_plan_maestro_remediacion.md`)](docs/auditoria_v2/05_plan_maestro_remediacion.md)
