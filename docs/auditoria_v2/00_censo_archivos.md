# Censo Maestro de Archivos — Auditoría Total v2

- **Fecha:** 2026-12-10 21:26
- **Rama Git:** `main`
- **Commit:** `f18617c`
- **Exclusiones aplicadas:** `.git`, `.dart_tool`, `build`, `node_modules`, `.firebase`, `android/.gradle`, `android/app/build`, `ios/Pods`, `windows/flutter/ephemeral`, `linux/flutter/ephemeral`, `macos/Flutter/ephemeral`, `docs/auditoria_v2`.
- **Avance real F1-Seg:** `118 / 118` archivos en `lib/` (**100%**) · `161 / 332` archivos de texto del repositorio (**48.5%**) + `46` binarios `[BIN]` (`207 / 378` = **54.8%**; pendientes `[ ]` corresponden a boilerplate de plataformas `ios/`, `macos/`, `windows/`, `linux/`, `.idea/`, `backups/`, `docs/`, lockfiles y `test/`).
- **Avance real F2-Cont:** `118 / 118` archivos en `lib/` (**100%**: `89 [x]` + `29 [N/A]`) · `1 / 1` `functions/index.js` (`1 [x]`) · `12 / 12` archivos en `test/` (**100%**: `8 [x]` + `4 [N/A]`) · Total revisado en Fase 2: **`131`** archivos (`98 [x]` + `33 [N/A]`).
- **Avance real F3-Perf:** `118 / 118` archivos en `lib/` (**100%**: `91 [x]` + `27 [N/A]`) · `8 / 8` archivos de config/reglas/índices/backend (`8 [x]`: `firestore.rules`, `storage.rules`, `firestore.indexes.json`, `functions/index.js`, `AndroidManifest.xml`, `build.gradle.kts`, `web/index.html`, `pubspec.yaml`) · Total revisado en Fase 3: **`126`** archivos (`99 [x]` + `27 [N/A]`).
- **Avance real F4-Lóg:** `378 / 378` filas (**100%**, **0** pendientes `[ ]`) · `139 [x]` (`118` `lib/` + `12` `test/` + `2` `functions/` + `1` `scripts/` + `2` `web/` + `4` configs raíz/Android) · `79 [INV]` (`42` `scratch/` + `15` `backups/` + `5` `docs/` antiguos + `14` raíz/Firebase + `3` `assets/`) · `95 [N/A-PLAT]` (boilerplate `ios/`, `macos/`, `windows/`, `linux/`, `android/`) · `19 [N/A]` (`.idea/`, `.vscode/`, metadatos y lockfiles) · `46 [BIN]`.

## Resumen Numérico por Carpeta Principal

| Carpeta Principal | Archivos | Líneas de Texto |
|---|---:|---:|
| `(raíz)` | 21 | 8152 |
| `.idea` | 12 | 2000 |
| `.vscode` | 1 | 3 |
| `android` | 31 | 715 |
| `assets` | 5 | 3758 |
| `backups` | 15 | 30794 |
| `docs` | 5 | 2244 |
| `functions` | 3 | 7330 |
| `ios` | 49 | 1248 |
| `lib` | 118 | 57690 |
| `linux` | 10 | 398 |
| `macos` | 28 | 1381 |
| `scratch` | 42 | 4708 |
| `scripts` | 1 | 235 |
| `test` | 12 | 1640 |
| `web` | 7 | 215 |
| `windows` | 18 | 933 |
| **TOTAL** | **378** | **123444** |

## Tabla Maestra del Repositorio (100%)

| # | Archivo | Carpeta/Módulo | Líneas | F1-Seg | F2-Cont | F3-Perf | F4-Lóg |
|---:|---|---|---:|:---:|:---:|:---:|:---:|
| 1 | `.firebaserc` | (raíz) | 5 | [x] | [ ] | [ ] | [INV] |
| 2 | `.flutter-plugins-dependencies` | (raíz) | 1 | [ ] | [ ] | [ ] | [N/A] |
| 3 | `.gitignore` | (raíz) | 56 | [x] | [ ] | [ ] | [INV] |
| 4 | `.idea/.gitignore` | .idea | 3 | [ ] | [ ] | [ ] | [N/A] |
| 5 | `.idea/bitacora.iml` | .idea | 14 | [ ] | [ ] | [ ] | [N/A] |
| 6 | `.idea/caches/deviceStreaming.xml` | .idea | 1785 | [ ] | [ ] | [ ] | [N/A] |
| 7 | `.idea/deviceManager.xml` | .idea | 13 | [ ] | [ ] | [ ] | [N/A] |
| 8 | `.idea/libraries/Dart_SDK.xml` | .idea | 19 | [ ] | [ ] | [ ] | [N/A] |
| 9 | `.idea/libraries/Flutter_Plugins.xml` | .idea | 52 | [ ] | [ ] | [ ] | [N/A] |
| 10 | `.idea/libraries/KotlinJavaRuntime.xml` | .idea | 15 | [ ] | [ ] | [ ] | [N/A] |
| 11 | `.idea/misc.xml` | .idea | 5 | [ ] | [ ] | [ ] | [N/A] |
| 12 | `.idea/modules.xml` | .idea | 8 | [ ] | [ ] | [ ] | [N/A] |
| 13 | `.idea/runConfigurations/main_dart.xml` | .idea | 6 | [ ] | [ ] | [ ] | [N/A] |
| 14 | `.idea/vcs.xml` | .idea | 6 | [ ] | [ ] | [ ] | [N/A] |
| 15 | `.idea/workspace.xml` | .idea | 74 | [ ] | [ ] | [ ] | [N/A] |
| 16 | `.metadata` | (raíz) | 40 | [ ] | [ ] | [ ] | [N/A] |
| 17 | `.vscode/settings.json` | .vscode | 3 | [ ] | [ ] | [ ] | [N/A] |
| 18 | `analysis_options.yaml` | (raíz) | 25 | [ ] | [ ] | [ ] | [x] |
| 19 | `android/.gitignore` | android | 13 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 20 | `android/app/build.gradle.kts` | android | 53 | [x] | [ ] | [x] | [x] |
| 21 | `android/app/google-services.json` | android | 29 | [x] | [ ] | [ ] | [N/A-PLAT] |
| 22 | `android/app/proguard-rules.pro` | android | 27 | [x] | [ ] | [ ] | [N/A-PLAT] |
| 23 | `android/app/src/debug/AndroidManifest.xml` | android | 7 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 24 | `android/app/src/main/AndroidManifest.xml` | android | 81 | [x] | [ ] | [x] | [x] |
| 25 | `android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java` | android | 126 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 26 | `android/app/src/main/kotlin/cl/medlog/bitacora/bitacora/MainActivity.kt` | android | 3 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 27 | `android/app/src/main/res/drawable/launch_background.xml` | android | 11 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 28 | `android/app/src/main/res/drawable-v21/launch_background.xml` | android | 11 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 29 | `android/app/src/main/res/mipmap-hdpi/ic_launcher.png` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 30 | `android/app/src/main/res/mipmap-mdpi/ic_launcher.png` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 31 | `android/app/src/main/res/mipmap-xhdpi/ic_launcher.png` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 32 | `android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 33 | `android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 34 | `android/app/src/main/res/raw/bitacora_alert.wav` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 35 | `android/app/src/main/res/raw/keep.xml` | android | 3 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 36 | `android/app/src/main/res/values/keep.xml` | android | 3 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 37 | `android/app/src/main/res/values/styles.xml` | android | 17 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 38 | `android/app/src/main/res/values-night/styles.xml` | android | 17 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 39 | `android/app/src/main/res/xml/filepaths.xml` | android | 4 | [x] | [ ] | [ ] | [N/A-PLAT] |
| 40 | `android/app/src/profile/AndroidManifest.xml` | android | 7 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 41 | `android/bitacora_android.iml` | android | 29 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 42 | `android/build.gradle.kts` | android | 21 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 43 | `android/gradle.properties` | android | 11 | [x] | [ ] | [ ] | [N/A-PLAT] |
| 44 | `android/gradle/wrapper/gradle-wrapper.jar` | android | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 45 | `android/gradle/wrapper/gradle-wrapper.properties` | android | 5 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 46 | `android/gradlew.bat` | android | 66 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 47 | `android/gradlew` | android | 141 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 48 | `android/local.properties` | android | 5 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 49 | `android/settings.gradle.kts` | android | 25 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 50 | `assets/clientes_limpio_mayusculas.txt` | assets | 3646 | [x] | [ ] | [ ] | [INV] |
| 51 | `assets/data/clientes_geocercas.csv` | assets | 111 | [x] | [ ] | [ ] | [INV] |
| 52 | `assets/distancias_clientes.json` | assets | 1 | [ ] | [ ] | [ ] | [INV] |
| 53 | `assets/logo.png` | assets | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 54 | `assets/sounds/bitacora_alert.wav` | assets | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 55 | `backups/firestore_2026-11-25/app_version.json` | backups | 27 | [ ] | [ ] | [ ] | [INV] |
| 56 | `backups/firestore_2026-11-25/config_empresas.json` | backups | 1 | [ ] | [ ] | [ ] | [INV] |
| 57 | `backups/firestore_2026-11-25/configuraciones_empresa.json` | backups | 210 | [ ] | [ ] | [ ] | [INV] |
| 58 | `backups/firestore_2026-11-25/cotizaciones.json` | backups | 1581 | [ ] | [ ] | [ ] | [INV] |
| 59 | `backups/firestore_2026-11-25/empresas.json` | backups | 18 | [ ] | [ ] | [ ] | [INV] |
| 60 | `backups/firestore_2026-11-25/gastos.json` | backups | 5127 | [ ] | [ ] | [ ] | [INV] |
| 61 | `backups/firestore_2026-11-25/incidencias.json` | backups | 410 | [ ] | [ ] | [ ] | [INV] |
| 62 | `backups/firestore_2026-11-25/infraestructura_vial.json` | backups | 3637 | [ ] | [ ] | [ ] | [INV] |
| 63 | `backups/firestore_2026-11-25/jornadas.json` | backups | 3475 | [ ] | [ ] | [ ] | [INV] |
| 64 | `backups/firestore_2026-11-25/liquidaciones.json` | backups | 4531 | [ ] | [ ] | [ ] | [INV] |
| 65 | `backups/firestore_2026-11-25/service_requests.json` | backups | 204 | [ ] | [ ] | [ ] | [INV] |
| 66 | `backups/firestore_2026-11-25/usuarios.json` | backups | 112 | [ ] | [ ] | [ ] | [INV] |
| 67 | `backups/firestore_2026-11-25/vehiculos.json` | backups | 102 | [ ] | [ ] | [ ] | [INV] |
| 68 | `backups/firestore_2026-11-25/viajes.json` | backups | 11109 | [ ] | [ ] | [ ] | [INV] |
| 69 | `backups/firestore_2026-11-25/viaticos.json` | backups | 250 | [ ] | [ ] | [ ] | [INV] |
| 70 | `bitacora.iml` | (raíz) | 17 | [ ] | [ ] | [ ] | [N/A] |
| 71 | `clientes_limpio_mayusculas.txt` | (raíz) | 3646 | [ ] | [ ] | [ ] | [INV] |
| 72 | `devtools_options.yaml` | (raíz) | 3 | [ ] | [ ] | [ ] | [N/A] |
| 73 | `distancias_clientes_puertos.xlsx` | (raíz) | 1734 | [ ] | [ ] | [ ] | [INV] |
| 74 | `docs/audit_raw_blocks.json` | docs | 1350 | [ ] | [ ] | [ ] | [INV] |
| 75 | `docs/AUDITORIA_COMPLETA_34_BLOQUES.md` | docs | 455 | [ ] | [ ] | [ ] | [INV] |
| 76 | `docs/AUDITORIA_SISTEMA_ACTUAL.md` | docs | 93 | [ ] | [ ] | [ ] | [INV] |
| 77 | `docs/MAPA_MAESTRO_FUNCIONES.md` | docs | 261 | [ ] | [ ] | [ ] | [INV] |
| 78 | `docs/PLAN_MAESTRO_TRABAJO.md` | docs | 85 | [ ] | [ ] | [ ] | [INV] |
| 79 | `firebase.json` | (raíz) | 35 | [x] | [ ] | [ ] | [INV] |
| 80 | `firestore.indexes.json` | (raíz) | 381 | [ ] | [ ] | [x] | [INV] |
| 81 | `firestore.rules` | (raíz) | 296 | [x] | [ ] | [x] | [INV] |
| 82 | `functions/index.js` | functions | 327 | [x] | [x] | [x] | [x] |
| 83 | `functions/package.json` | functions | 24 | [x] | [ ] | [ ] | [x] |
| 84 | `functions/package-lock.json` | functions | 6979 | [ ] | [ ] | [ ] | [N/A] |
| 85 | `install_n8n_d.ps1` | (raíz) | 20 | [x] | [ ] | [ ] | [INV] |
| 86 | `ios/.gitignore` | ios | 33 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 87 | `ios/Flutter/AppFrameworkInfo.plist` | ios | 26 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 88 | `ios/Flutter/Debug.xcconfig` | ios | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 89 | `ios/Flutter/flutter_export_environment.sh` | ios | 13 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 90 | `ios/Flutter/Generated.xcconfig` | ios | 14 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 91 | `ios/Flutter/Release.xcconfig` | ios | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 92 | `ios/Runner.xcodeproj/project.pbxproj` | ios | 601 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 93 | `ios/Runner.xcodeproj/project.xcworkspace/contents.xcworkspacedata` | ios | 7 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 94 | `ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist` | ios | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 95 | `ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/WorkspaceSettings.xcsettings` | ios | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 96 | `ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme` | ios | 101 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 97 | `ios/Runner.xcworkspace/contents.xcworkspacedata` | ios | 7 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 98 | `ios/Runner.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist` | ios | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 99 | `ios/Runner.xcworkspace/xcshareddata/WorkspaceSettings.xcsettings` | ios | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 100 | `ios/Runner/AppDelegate.swift` | ios | 12 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 101 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json` | ios | 122 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 102 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 103 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 104 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 105 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@3x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 106 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 107 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 108 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@3x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 109 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 110 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 111 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@3x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 112 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-50x50@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 113 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-50x50@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 114 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-57x57@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 115 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-57x57@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 116 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 117 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@3x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 118 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-72x72@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 119 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-72x72@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 120 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-76x76@1x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 121 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-76x76@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 122 | `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-83.5x83.5@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 123 | `ios/Runner/Assets.xcassets/LaunchImage.imageset/Contents.json` | ios | 23 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 124 | `ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 125 | `ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@2x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 126 | `ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png` | ios | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 127 | `ios/Runner/Assets.xcassets/LaunchImage.imageset/README.md` | ios | 3 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 128 | `ios/Runner/Base.lproj/LaunchScreen.storyboard` | ios | 37 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 129 | `ios/Runner/Base.lproj/Main.storyboard` | ios | 26 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 130 | `ios/Runner/GeneratedPluginRegistrant.h` | ios | 13 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 131 | `ios/Runner/GeneratedPluginRegistrant.m` | ios | 117 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 132 | `ios/Runner/Info.plist` | ios | 49 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 133 | `ios/Runner/Runner-Bridging-Header.h` | ios | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 134 | `ios/RunnerTests/RunnerTests.swift` | ios | 9 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 135 | `JH-BZ-64.wlp` | (raíz) | 1 | [ ] | [ ] | [ ] | [INV] |
| 136 | `lib/core/models/audit_log_model.dart` | lib/core | 36 | [x] | [N/A] | [N/A] | [x] |
| 137 | `lib/core/router/app_router.dart` | lib/core | 133 | [x] | [N/A] | [x] | [x] |
| 138 | `lib/core/services/app_update_service.dart` | lib/core | 127 | [x] | [N/A] | [x] | [x] |
| 139 | `lib/core/services/location_service.dart` | lib/core | 414 | [x] | [x] | [x] | [x] |
| 140 | `lib/core/services/push_notification_service.dart` | lib/core | 328 | [x] | [N/A] | [x] | [x] |
| 141 | `lib/core/services/silent_navigator_service.dart` | lib/core | 197 | [x] | [N/A] | [x] | [x] |
| 142 | `lib/core/theme/app_theme.dart` | lib/core | 450 | [x] | [N/A] | [x] | [x] |
| 143 | `lib/core/utils/chilean_financial_calculator.dart` | lib/core | 661 | [x] | [x] | [x] | [x] |
| 144 | `lib/core/utils/chilean_holidays.dart` | lib/core | 94 | [x] | [x] | [N/A] | [x] |
| 145 | `lib/core/utils/file_downloader.dart` | lib/core | 18 | [x] | [x] | [N/A] | [x] |
| 146 | `lib/core/utils/number_utils.dart` | lib/core | 45 | [x] | [x] | [x] | [x] |
| 147 | `lib/core/utils/pdf_generator.dart` | lib/core | 364 | [x] | [x] | [x] | [x] |
| 148 | `lib/core/utils/road_infrastructure_detector.dart` | lib/core | 189 | [x] | [x] | [x] | [x] |
| 149 | `lib/core/utils/route_live_monitor.dart` | lib/core | 212 | [x] | [x] | [x] | [x] |
| 150 | `lib/core/utils/security_utils.dart` | lib/core | 14 | [x] | [N/A] | [x] | [x] |
| 151 | `lib/core/utils/tms_backbone.dart` | lib/core | 413 | [x] | [x] | [x] | [x] |
| 152 | `lib/core/widgets/app_update_dialog.dart` | lib/core | 266 | [x] | [N/A] | [x] | [x] |
| 153 | `lib/core/widgets/glass_container.dart` | lib/core | 144 | [x] | [N/A] | [x] | [x] |
| 154 | `lib/features/admin/data/repositories/admin_repository.dart` | lib/features/admin | 622 | [x] | [x] | [x] | [x] |
| 155 | `lib/features/admin/data/repositories/infraestructura_repository.dart` | lib/features/admin | 74 | [x] | [N/A] | [x] | [x] |
| 156 | `lib/features/admin/domain/models/analytics_models.dart` | lib/features/admin | 53 | [x] | [x] | [N/A] | [x] |
| 157 | `lib/features/admin/domain/models/client_tariff_model.dart` | lib/features/admin | 200 | [x] | [x] | [N/A] | [x] |
| 158 | `lib/features/admin/domain/models/company_config_model.dart` | lib/features/admin | 241 | [x] | [x] | [x] | [x] |
| 159 | `lib/features/admin/domain/models/cotizacion_model.dart` | lib/features/admin | 271 | [x] | [x] | [N/A] | [x] |
| 160 | `lib/features/admin/domain/models/incidencia_model.dart` | lib/features/admin | 107 | [x] | [x] | [N/A] | [x] |
| 161 | `lib/features/admin/domain/models/infraestructura_vial_model.dart` | lib/features/admin | 249 | [x] | [x] | [N/A] | [x] |
| 162 | `lib/features/admin/domain/models/liquidacion_model.dart` | lib/features/admin | 65 | [x] | [x] | [x] | [x] |
| 163 | `lib/features/admin/domain/models/recurring_expense_model.dart` | lib/features/admin | 56 | [x] | [x] | [N/A] | [x] |
| 164 | `lib/features/admin/domain/models/service_request_model.dart` | lib/features/admin | 77 | [x] | [x] | [N/A] | [x] |
| 165 | `lib/features/admin/domain/models/ziyu_models.dart` | lib/features/admin | 91 | [x] | [x] | [x] | [x] |
| 166 | `lib/features/admin/domain/services/ai_analytic_service.dart` | lib/features/admin | 163 | [x] | [x] | [x] | [x] |
| 167 | `lib/features/admin/domain/services/cierre_mensual_service.dart` | lib/features/admin | 624 | [x] | [x] | [x] | [x] |
| 168 | `lib/features/admin/domain/services/cotizacion_pdf_service.dart` | lib/features/admin | 192 | [x] | [x] | [x] | [x] |
| 169 | `lib/features/admin/domain/services/dispatch_availability_service.dart` | lib/features/admin | 288 | [x] | [x] | [x] | [x] |
| 170 | `lib/features/admin/domain/services/fuel_performance_service.dart` | lib/features/admin | 305 | [x] | [x] | [x] | [x] |
| 171 | `lib/features/admin/domain/services/gps_harvest_service.dart` | lib/features/admin | 378 | [x] | [x] | [x] | [x] |
| 172 | `lib/features/admin/domain/services/modogps_service.dart` | lib/features/admin | 1097 | [x] | [x] | [x] | [x] |
| 173 | `lib/features/admin/domain/services/tax_indicator_service.dart` | lib/features/admin | 33 | [x] | [x] | [x] | [x] |
| 174 | `lib/features/admin/domain/services/wialon_caller.dart` | lib/features/admin | 2 | [x] | [N/A] | [N/A] | [x] |
| 175 | `lib/features/admin/domain/services/wialon_caller_stub.dart` | lib/features/admin | 12 | [x] | [N/A] | [x] | [x] |
| 176 | `lib/features/admin/domain/services/wialon_caller_web.dart` | lib/features/admin | 13 | [x] | [N/A] | [x] | [x] |
| 177 | `lib/features/admin/domain/services/ziyu_service.dart` | lib/features/admin | 459 | [x] | [x] | [x] | [x] |
| 178 | `lib/features/admin/presentation/providers/admin_provider.dart` | lib/features/admin | 567 | [x] | [x] | [x] | [x] |
| 179 | `lib/features/admin/presentation/providers/cotizador_provider.dart` | lib/features/admin | 191 | [x] | [x] | [x] | [x] |
| 180 | `lib/features/admin/presentation/providers/dispatch_draft_provider.dart` | lib/features/admin | 331 | [x] | [N/A] | [x] | [x] |
| 181 | `lib/features/admin/presentation/screens/admin_dashboard_screen.dart` | lib/features/admin | 612 | [x] | [x] | [x] | [x] |
| 182 | `lib/features/admin/presentation/screens/cotizador_screen.dart` | lib/features/admin | 1026 | [x] | [x] | [x] | [x] |
| 183 | `lib/features/admin/presentation/views/dispatch_central_view.dart` | lib/features/admin | 4176 | [x] | [x] | [x] | [x] |
| 184 | `lib/features/admin/presentation/widgets/admin_responsive_header.dart` | lib/features/admin | 126 | [x] | [N/A] | [N/A] | [x] |
| 185 | `lib/features/admin/presentation/widgets/analytics_view.dart` | lib/features/admin | 670 | [x] | [x] | [x] | [x] |
| 186 | `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart` | lib/features/admin | 1114 | [x] | [x] | [x] | [x] |
| 187 | `lib/features/admin/presentation/widgets/commission_rule_banner.dart` | lib/features/admin | 84 | [x] | [x] | [N/A] | [x] |
| 188 | `lib/features/admin/presentation/widgets/conductores_view.dart` | lib/features/admin | 994 | [x] | [x] | [x] | [x] |
| 189 | `lib/features/admin/presentation/widgets/config_admin_view.dart` | lib/features/admin | 1144 | [x] | [x] | [x] | [x] |
| 190 | `lib/features/admin/presentation/widgets/control_tower_view.dart` | lib/features/admin | 3351 | [x] | [x] | [x] | [x] |
| 191 | `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart` | lib/features/admin | 352 | [x] | [x] | [x] | [x] |
| 192 | `lib/features/admin/presentation/widgets/csv_importer_dialog.dart` | lib/features/admin | 698 | [x] | [x] | [x] | [x] |
| 193 | `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart` | lib/features/admin | 558 | [x] | [x] | [x] | [x] |
| 194 | `lib/features/admin/presentation/widgets/fleet_announcements_admin_view.dart` | lib/features/admin | 290 | [x] | [N/A] | [x] | [x] |
| 195 | `lib/features/admin/presentation/widgets/flota_admin_view.dart` | lib/features/admin | 2249 | [x] | [x] | [x] | [x] |
| 196 | `lib/features/admin/presentation/widgets/fuel_performance_view.dart` | lib/features/admin | 1176 | [x] | [x] | [x] | [x] |
| 197 | `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart` | lib/features/admin | 2157 | [x] | [x] | [x] | [x] |
| 198 | `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart` | lib/features/admin | 473 | [x] | [x] | [x] | [x] |
| 199 | `lib/features/admin/presentation/widgets/mantenimiento_admin_view.dart` | lib/features/admin | 811 | [x] | [x] | [x] | [x] |
| 200 | `lib/features/admin/presentation/widgets/monthly_report_exporter.dart` | lib/features/admin | 374 | [x] | [x] | [x] | [x] |
| 201 | `lib/features/admin/presentation/widgets/monthly_reports_view.dart` | lib/features/admin | 913 | [x] | [x] | [x] | [x] |
| 202 | `lib/features/admin/presentation/widgets/remuneraciones_view.dart` | lib/features/admin | 238 | [x] | [x] | [x] | [x] |
| 203 | `lib/features/admin/presentation/widgets/route_comparator_widget.dart` | lib/features/admin | 325 | [x] | [x] | [N/A] | [x] |
| 204 | `lib/features/admin/presentation/widgets/route_elevation_profile_widget.dart` | lib/features/admin | 407 | [x] | [N/A] | [x] | [x] |
| 205 | `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart` | lib/features/admin | 348 | [x] | [x] | [x] | [x] |
| 206 | `lib/features/admin/presentation/widgets/viaticos_admin_view.dart` | lib/features/admin | 480 | [x] | [x] | [x] | [x] |
| 207 | `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart` | lib/features/admin | 459 | [x] | [x] | [x] | [x] |
| 208 | `lib/features/auth/data/repositories/auth_repository.dart` | lib/features/auth | 145 | [x] | [x] | [x] | [x] |
| 209 | `lib/features/auth/domain/models/company_model.dart` | lib/features/auth | 28 | [x] | [x] | [N/A] | [x] |
| 210 | `lib/features/auth/domain/models/invitation_model.dart` | lib/features/auth | 36 | [x] | [N/A] | [N/A] | [x] |
| 211 | `lib/features/auth/domain/models/user_model.dart` | lib/features/auth | 216 | [x] | [x] | [x] | [x] |
| 212 | `lib/features/auth/presentation/providers/auth_provider.dart` | lib/features/auth | 54 | [x] | [N/A] | [x] | [x] |
| 213 | `lib/features/auth/presentation/screens/login_screen.dart` | lib/features/auth | 122 | [x] | [N/A] | [N/A] | [x] |
| 214 | `lib/features/auth/presentation/screens/register_profile_screen.dart` | lib/features/auth | 511 | [x] | [x] | [x] | [x] |
| 215 | `lib/features/chat/data/repositories/fleet_chat_repository.dart` | lib/features/chat | 108 | [x] | [N/A] | [x] | [x] |
| 216 | `lib/features/chat/domain/models/fleet_message_model.dart` | lib/features/chat | 87 | [x] | [N/A] | [N/A] | [x] |
| 217 | `lib/features/chat/domain/services/audio_voice_service.dart` | lib/features/chat | 120 | [x] | [N/A] | [x] | [x] |
| 218 | `lib/features/chat/presentation/screens/fleet_chat_screen.dart` | lib/features/chat | 601 | [x] | [N/A] | [x] | [x] |
| 219 | `lib/features/driver/domain/services/cabin_routing_service.dart` | lib/features/driver | 951 | [x] | [x] | [x] | [x] |
| 220 | `lib/features/driver/domain/services/cabin_voice_service.dart` | lib/features/driver | 58 | [x] | [N/A] | [x] | [x] |
| 221 | `lib/features/driver/domain/services/route_intelligence_service.dart` | lib/features/driver | 198 | [x] | [x] | [x] | [x] |
| 222 | `lib/features/driver/presentation/screens/cabin_navigator_screen.dart` | lib/features/driver | 1975 | [x] | [x] | [x] | [x] |
| 223 | `lib/features/driver/presentation/screens/driver_dashboard_screen.dart` | lib/features/driver | 4005 | [x] | [x] | [x] | [x] |
| 224 | `lib/features/driver/presentation/screens/driver_profile_screen.dart` | lib/features/driver | 604 | [x] | [x] | [x] | [x] |
| 225 | `lib/features/driver/presentation/screens/monthly_summary_screen.dart` | lib/features/driver | 1101 | [x] | [x] | [x] | [x] |
| 226 | `lib/features/driver/presentation/screens/viaticos_request_screen.dart` | lib/features/driver | 426 | [x] | [x] | [x] | [x] |
| 227 | `lib/features/driver/presentation/widgets/end_shift_dialog.dart` | lib/features/driver | 405 | [x] | [x] | [x] | [x] |
| 228 | `lib/features/driver/presentation/widgets/end_trip_dialog.dart` | lib/features/driver | 980 | [x] | [x] | [x] | [x] |
| 229 | `lib/features/driver/presentation/widgets/smart_unit_selector.dart` | lib/features/driver | 456 | [x] | [x] | [N/A] | [x] |
| 230 | `lib/features/driver/presentation/widgets/viaticos_calendar_picker_modal.dart` | lib/features/driver | 425 | [x] | [x] | [N/A] | [x] |
| 231 | `lib/features/trips/data/repositories/trip_repository.dart` | lib/features/trips | 971 | [x] | [x] | [x] | [x] |
| 232 | `lib/features/trips/domain/models/expense_model.dart` | lib/features/trips | 161 | [x] | [x] | [N/A] | [x] |
| 233 | `lib/features/trips/domain/models/shift_model.dart` | lib/features/trips | 71 | [x] | [x] | [N/A] | [x] |
| 234 | `lib/features/trips/domain/models/trip_model.dart` | lib/features/trips | 370 | [x] | [x] | [x] | [x] |
| 235 | `lib/features/trips/domain/models/vehicle_model.dart` | lib/features/trips | 342 | [x] | [x] | [N/A] | [x] |
| 236 | `lib/features/trips/domain/models/vehicle_spec_catalog.dart` | lib/features/trips | 391 | [x] | [x] | [N/A] | [x] |
| 237 | `lib/features/trips/domain/models/viatico_model.dart` | lib/features/trips | 52 | [x] | [x] | [N/A] | [x] |
| 238 | `lib/features/trips/domain/services/container_validator.dart` | lib/features/trips | 82 | [x] | [x] | [x] | [x] |
| 239 | `lib/features/trips/domain/services/distance_service.dart` | lib/features/trips | 79 | [x] | [x] | [x] | [x] |
| 240 | `lib/features/trips/domain/services/fuzzy_search_service.dart` | lib/features/trips | 72 | [x] | [N/A] | [x] | [x] |
| 241 | `lib/features/trips/domain/services/mop_compliance_service.dart` | lib/features/trips | 249 | [x] | [x] | [N/A] | [x] |
| 242 | `lib/features/trips/domain/services/pdf_service.dart` | lib/features/trips | 206 | [x] | [x] | [x] | [x] |
| 243 | `lib/features/trips/domain/services/route_mission_service.dart` | lib/features/trips | 585 | [x] | [x] | [x] | [x] |
| 244 | `lib/features/trips/domain/services/route_tariff_baseline_service.dart` | lib/features/trips | 328 | [x] | [x] | [x] | [x] |
| 245 | `lib/features/trips/presentation/providers/trip_draft_provider.dart` | lib/features/trips | 80 | [x] | [N/A] | [x] | [x] |
| 246 | `lib/features/trips/presentation/providers/trip_provider.dart` | lib/features/trips | 166 | [x] | [x] | [x] | [x] |
| 247 | `lib/features/trips/presentation/screens/expense_form_screen.dart` | lib/features/trips | 831 | [x] | [x] | [x] | [x] |
| 248 | `lib/features/trips/presentation/screens/retro_trip_form_screen.dart` | lib/features/trips | 558 | [x] | [x] | [x] | [x] |
| 249 | `lib/features/trips/presentation/screens/shift_start_screen.dart` | lib/features/trips | 311 | [x] | [x] | [x] | [x] |
| 250 | `lib/features/trips/presentation/screens/trip_form_screen.dart` | lib/features/trips | 1153 | [x] | [x] | [x] | [x] |
| 251 | `lib/features/trips/presentation/widgets/axle_schematic_widget.dart` | lib/features/trips | 412 | [x] | [x] | [x] | [x] |
| 252 | `lib/firebase_options.dart` | lib | 71 | [x] | [N/A] | [N/A] | [x] |
| 253 | `lib/main.dart` | lib | 66 | [x] | [N/A] | [x] | [x] |
| 254 | `linux/.gitignore` | linux | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 255 | `linux/CMakeLists.txt` | linux | 104 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 256 | `linux/flutter/CMakeLists.txt` | linux | 79 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 257 | `linux/flutter/generated_plugin_registrant.cc` | linux | 19 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 258 | `linux/flutter/generated_plugin_registrant.h` | linux | 10 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 259 | `linux/flutter/generated_plugins.cmake` | linux | 22 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 260 | `linux/runner/CMakeLists.txt` | linux | 21 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 261 | `linux/runner/main.cc` | linux | 5 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 262 | `linux/runner/my_application.cc` | linux | 120 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 263 | `linux/runner/my_application.h` | linux | 17 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 264 | `Listado OS factura 14137.xlsx` | (raíz) | 50 | [ ] | [ ] | [ ] | [INV] |
| 265 | `macos/.gitignore` | macos | 6 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 266 | `macos/Flutter/Flutter-Debug.xcconfig` | macos | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 267 | `macos/Flutter/Flutter-Release.xcconfig` | macos | 1 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 268 | `macos/Flutter/GeneratedPluginRegistrant.swift` | macos | 39 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 269 | `macos/Runner.xcodeproj/project.pbxproj` | macos | 689 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 270 | `macos/Runner.xcodeproj/project.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist` | macos | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 271 | `macos/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme` | macos | 99 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 272 | `macos/Runner.xcworkspace/contents.xcworkspacedata` | macos | 7 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 273 | `macos/Runner.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist` | macos | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 274 | `macos/Runner/AppDelegate.swift` | macos | 11 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 275 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 276 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 277 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_16.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 278 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 279 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_32.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 280 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 281 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_64.png` | macos | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 282 | `macos/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json` | macos | 68 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 283 | `macos/Runner/Base.lproj/MainMenu.xib` | macos | 343 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 284 | `macos/Runner/Configs/AppInfo.xcconfig` | macos | 11 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 285 | `macos/Runner/Configs/Debug.xcconfig` | macos | 2 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 286 | `macos/Runner/Configs/Release.xcconfig` | macos | 2 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 287 | `macos/Runner/Configs/Warnings.xcconfig` | macos | 13 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 288 | `macos/Runner/DebugProfile.entitlements` | macos | 12 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 289 | `macos/Runner/Info.plist` | macos | 32 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 290 | `macos/Runner/MainFlutterWindow.swift` | macos | 12 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 291 | `macos/Runner/Release.entitlements` | macos | 8 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 292 | `macos/RunnerTests/RunnerTests.swift` | macos | 9 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 293 | `PLAN_MAESTRO_BITACORA_TMS.md` | (raíz) | 57 | [ ] | [ ] | [ ] | [INV] |
| 294 | `pubspec.lock` | (raíz) | 1626 | [ ] | [ ] | [ ] | [N/A] |
| 295 | `pubspec.yaml` | (raíz) | 127 | [x] | [ ] | [x] | [x] |
| 296 | `README.md` | (raíz) | 10 | [ ] | [ ] | [ ] | [INV] |
| 297 | `scratch/add_fleet_notification.js` | scratch | 61 | [ ] | [ ] | [ ] | [INV] |
| 298 | `scratch/apply_fixes_v2.js` | scratch | 178 | [ ] | [ ] | [ ] | [INV] |
| 299 | `scratch/check_wialon_geofences.py` | scratch | 25 | [x] | [ ] | [ ] | [INV] |
| 300 | `scratch/fix_chat_errors.js` | scratch | 17 | [ ] | [ ] | [ ] | [INV] |
| 301 | `scratch/fix_dead_code.js` | scratch | 13 | [ ] | [ ] | [ ] | [INV] |
| 302 | `scratch/fix_deprecations.js` | scratch | 13 | [ ] | [ ] | [ ] | [INV] |
| 303 | `scratch/fix_firestore_v1_1_3.js` | scratch | 64 | [ ] | [ ] | [ ] | [INV] |
| 304 | `scratch/fix_kIsWeb.js` | scratch | 67 | [ ] | [ ] | [ ] | [INV] |
| 305 | `scratch/patch_auth.js` | scratch | 27 | [ ] | [ ] | [ ] | [INV] |
| 306 | `scratch/patch_drawer_test.js` | scratch | 62 | [ ] | [ ] | [ ] | [INV] |
| 307 | `scratch/patch_expense_screen.js` | scratch | 91 | [ ] | [ ] | [ ] | [INV] |
| 308 | `scratch/patch_functions.js` | scratch | 106 | [ ] | [ ] | [ ] | [INV] |
| 309 | `scratch/patch_monthly_screen.js` | scratch | 26 | [ ] | [ ] | [ ] | [INV] |
| 310 | `scratch/patch_retro_trip_screen.js` | scratch | 97 | [ ] | [ ] | [ ] | [INV] |
| 311 | `scratch/patch_summary.js` | scratch | 14 | [ ] | [ ] | [ ] | [INV] |
| 312 | `scratch/patch_trip_form_screen.js` | scratch | 119 | [ ] | [ ] | [ ] | [INV] |
| 313 | `scratch/patch_viaticos_screen.js` | scratch | 123 | [ ] | [ ] | [ ] | [INV] |
| 314 | `scratch/publish_github_ota.js` | scratch | 180 | [x] | [ ] | [ ] | [INV] |
| 315 | `scratch/publish_ota.js` | scratch | 108 | [x] | [ ] | [ ] | [INV] |
| 316 | `scratch/publish_v1_0_2.js` | scratch | 169 | [x] | [ ] | [ ] | [INV] |
| 317 | `scratch/publish_v1_0_3.js` | scratch | 181 | [x] | [ ] | [ ] | [INV] |
| 318 | `scratch/publish_v1_0_4.js` | scratch | 181 | [x] | [ ] | [ ] | [INV] |
| 319 | `scratch/publish_v1_0_5.js` | scratch | 181 | [x] | [ ] | [ ] | [INV] |
| 320 | `scratch/publish_v1_0_6.js` | scratch | 172 | [x] | [ ] | [ ] | [INV] |
| 321 | `scratch/publish_v1_0_7.js` | scratch | 172 | [x] | [ ] | [ ] | [INV] |
| 322 | `scratch/publish_v1_0_8.js` | scratch | 167 | [x] | [ ] | [ ] | [INV] |
| 323 | `scratch/publish_v1_0_9.js` | scratch | 169 | [x] | [ ] | [ ] | [INV] |
| 324 | `scratch/publish_v1_1_10.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 325 | `scratch/publish_v1_1_11.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 326 | `scratch/publish_v1_1_2.js` | scratch | 167 | [x] | [ ] | [ ] | [INV] |
| 327 | `scratch/publish_v1_1_3.js` | scratch | 167 | [x] | [ ] | [ ] | [INV] |
| 328 | `scratch/publish_v1_1_4.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 329 | `scratch/publish_v1_1_5.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 330 | `scratch/publish_v1_1_6.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 331 | `scratch/publish_v1_1_7.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 332 | `scratch/publish_v1_1_8.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 333 | `scratch/publish_v1_1_9.js` | scratch | 174 | [x] | [ ] | [ ] | [INV] |
| 334 | `scratch/test_fcm.js` | scratch | 60 | [x] | [ ] | [ ] | [INV] |
| 335 | `scratch/update_admin_dashboard.js` | scratch | 34 | [ ] | [ ] | [ ] | [INV] |
| 336 | `scratch/update_drawer.js` | scratch | 25 | [ ] | [ ] | [ ] | [INV] |
| 337 | `scratch/update_firestore_v1_0_2.js` | scratch | 53 | [ ] | [ ] | [ ] | [INV] |
| 338 | `scratch/update_router.js` | scratch | 27 | [ ] | [ ] | [ ] | [INV] |
| 339 | `scripts/publicar_ota.js` | scripts | 235 | [x] | [ ] | [ ] | [x] |
| 340 | `storage.rules` | (raíz) | 9 | [x] | [ ] | [x] | [INV] |
| 341 | `test/analyze_excel.dart` | test | 2 | [ ] | [N/A] | [ ] | [x] |
| 342 | `test/bloque_4a_test.dart` | test | 249 | [ ] | [x] | [ ] | [x] |
| 343 | `test/bloque_4b_test.dart` | test | 122 | [ ] | [x] | [ ] | [x] |
| 344 | `test/bloque_5a_test.dart` | test | 82 | [ ] | [N/A] | [ ] | [x] |
| 345 | `test/cierre_mensual_service_test.dart` | test | 340 | [ ] | [x] | [ ] | [x] |
| 346 | `test/dispatch_draft_provider_test.dart` | test | 108 | [ ] | [N/A] | [ ] | [x] |
| 347 | `test/fix_6b_mission_segments_test.dart` | test | 84 | [ ] | [N/A] | [ ] | [x] |
| 348 | `test/mop_compliance_service_test.dart` | test | 127 | [ ] | [x] | [ ] | [x] |
| 349 | `test/road_master_score_test.dart` | test | 187 | [ ] | [x] | [ ] | [x] |
| 350 | `test/smart_unit_selector_test.dart` | test | 125 | [ ] | [x] | [ ] | [x] |
| 351 | `test/vehicle_spec_catalog_test.dart` | test | 167 | [ ] | [x] | [ ] | [x] |
| 352 | `test/widget_test.dart` | test | 47 | [ ] | [x] | [ ] | [x] |
| 353 | `web/favicon.png` | web | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 354 | `web/icons/Icon-192.png` | web | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 355 | `web/icons/Icon-512.png` | web | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 356 | `web/icons/Icon-maskable-192.png` | web | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 357 | `web/icons/Icon-maskable-512.png` | web | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 358 | `web/index.html` | web | 180 | [x] | [ ] | [x] | [x] |
| 359 | `web/manifest.json` | web | 35 | [x] | [ ] | [ ] | [x] |
| 360 | `windows/.gitignore` | windows | 14 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 361 | `windows/CMakeLists.txt` | windows | 89 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 362 | `windows/flutter/CMakeLists.txt` | windows | 98 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 363 | `windows/flutter/generated_plugin_registrant.cc` | windows | 34 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 364 | `windows/flutter/generated_plugin_registrant.h` | windows | 10 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 365 | `windows/flutter/generated_plugins.cmake` | windows | 29 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 366 | `windows/runner/CMakeLists.txt` | windows | 34 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 367 | `windows/runner/flutter_window.cpp` | windows | 56 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 368 | `windows/runner/flutter_window.h` | windows | 25 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 369 | `windows/runner/main.cpp` | windows | 34 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 370 | `windows/runner/resource.h` | windows | 15 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 371 | `windows/runner/resources/app_icon.ico` | windows | BIN | [BIN] | [BIN] | [BIN] | [BIN] |
| 372 | `windows/runner/runner.exe.manifest` | windows | 14 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 373 | `windows/runner/Runner.rc` | windows | 98 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 374 | `windows/runner/utils.cpp` | windows | 56 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 375 | `windows/runner/utils.h` | windows | 14 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 376 | `windows/runner/win32_window.cpp` | windows | 234 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 377 | `windows/runner/win32_window.h` | windows | 79 | [ ] | [ ] | [ ] | [N/A-PLAT] |
| 378 | `ziyu_converted.csv` | (raíz) | 13 | [x] | [ ] | [ ] | [INV] |
