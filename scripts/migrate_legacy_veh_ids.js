/* eslint-disable no-console */
/**
 * Gate 0C-2 — Respaldo JSON local (gitignored) + Auditoría y Migración `VEH-*` -> `${idEmpresa}_${PATENTE}`.
 *
 * Uso:
 *   node scripts/migrate_legacy_veh_ids.js             # DRY-RUN (solo lectura + respaldo JSON en backups/)
 *   node scripts/migrate_legacy_veh_ids.js --apply     # Genera respaldo JSON y ejecuta migración + verificación final
 *
 * Autenticación:
 *   Reutiliza la sesión OAuth vigente de Firebase CLI (~/.config/configstore/firebase-tools.json).
 *   Nunca imprime tokens ni guarda secretos en Git.
 */

'use strict';

const fs = require('fs');
const path = require('path');
const os = require('os');
const https = require('https');
const { execSync } = require('child_process');

const PROJECT_ID = 'bitacora-tms';
const TARGET_TENANT = 'transportes_inostroza_WLWS';
const REPO_ROOT = path.resolve(__dirname, '..');
const BACKUPS_DIR = path.join(REPO_ROOT, 'backups');
const FIREBASE_CONFIG_PATH = path.join(os.homedir(), '.config', 'configstore', 'firebase-tools.json');

const SEMIRREMOLQUE_TIPOS = new Set(['semirremolque', 'rampla', 'remolque']);
const INACTIVE_OP_STATES = new Set(['fuera_servicio', 'inactivo', 'baja']);

function refreshFirebaseCliAuth() {
  try {
    execSync('firebase projects:list', {
      cwd: REPO_ROOT,
      stdio: ['ignore', 'ignore', 'ignore'],
      timeout: 20000,
    });
    return true;
  } catch (_) {
    return false;
  }
}

function readFirebaseAccessToken() {
  if (!fs.existsSync(FIREBASE_CONFIG_PATH)) {
    throw new Error(`No se encontró ${FIREBASE_CONFIG_PATH}. Ejecuta 'firebase login' primero.`);
  }
  const config = JSON.parse(fs.readFileSync(FIREBASE_CONFIG_PATH, 'utf8'));
  const token = config?.tokens?.access_token;
  if (!token) {
    throw new Error("Falta tokens.access_token en firebase-tools.json. Ejecuta 'firebase login --reauth'.");
  }
  return token;
}

function firestoreRequest(method, apiPath, bodyObj, accessToken) {
  return new Promise((resolve, reject) => {
    const bodyStr = bodyObj !== undefined ? JSON.stringify(bodyObj) : null;
    const req = https.request(
      `https://firestore.googleapis.com/v1/projects/${PROJECT_ID}/databases/(default)/documents${apiPath}`,
      {
        method,
        headers: {
          Authorization: `Bearer ${accessToken}`,
          'Content-Type': 'application/json',
          ...(bodyStr ? { 'Content-Length': Buffer.byteLength(bodyStr) } : {}),
        },
      },
      (res) => {
        let data = '';
        res.on('data', (chunk) => {
          data += chunk;
        });
        res.on('end', () => {
          let parsed = {};
          try {
            parsed = data ? JSON.parse(data) : {};
          } catch (_) {
            parsed = { raw: data };
          }
          if (res.statusCode >= 200 && res.statusCode < 300) {
            resolve(parsed);
          } else {
            const err = new Error(`Firestore HTTP ${res.statusCode} (${method} ${apiPath}): ${data.slice(0, 400)}`);
            err.statusCode = res.statusCode;
            reject(err);
          }
        });
      }
    );
    req.on('error', reject);
    if (bodyStr) req.write(bodyStr);
    req.end();
  });
}

function decodeValue(val) {
  if (!val || typeof val !== 'object') return null;
  if ('nullValue' in val) return null;
  if ('stringValue' in val) return val.stringValue;
  if ('booleanValue' in val) return val.booleanValue;
  if ('integerValue' in val) return Number(val.integerValue);
  if ('doubleValue' in val) return Number(val.doubleValue);
  if ('timestampValue' in val) return val.timestampValue;
  if ('arrayValue' in val) {
    return (val.arrayValue.values || []).map(decodeValue);
  }
  if ('mapValue' in val) {
    const out = {};
    for (const [k, v] of Object.entries(val.mapValue.fields || {})) {
      out[k] = decodeValue(v);
    }
    return out;
  }
  return null;
}

function decodeDoc(rawDoc) {
  const parts = String(rawDoc.name || '').split('/');
  const id = parts[parts.length - 1];
  const data = {};
  for (const [k, v] of Object.entries(rawDoc.fields || {})) {
    data[k] = decodeValue(v);
  }
  return { id, name: rawDoc.name, fields: rawDoc.fields || {}, data };
}

async function listAllDocuments(collectionId, token) {
  const docs = [];
  let pageToken = null;
  while (true) {
    const qs = `?pageSize=300${pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : ''}`;
    const res = await firestoreRequest('GET', `/${collectionId}${qs}`, undefined, token);
    for (const raw of res.documents || []) {
      docs.push(decodeDoc(raw));
    }
    if (!res.nextPageToken) break;
    pageToken = res.nextPageToken;
  }
  return docs;
}

async function runStructuredQuery(structuredQuery, token) {
  const res = await firestoreRequest('POST', ':runQuery', { structuredQuery }, token);
  const docs = [];
  for (const row of Array.isArray(res) ? res : []) {
    if (row && row.document) {
      docs.push(decodeDoc(row.document));
    }
  }
  return docs;
}

function normalizePlate(raw) {
  return String(raw || '')
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '');
}

function isSemirremolqueTipo(rawTipo) {
  return SEMIRREMOLQUE_TIPOS.has(String(rawTipo || 'tractocamion').trim().toLowerCase());
}

function isVehicleActiveOperational(data) {
  const op = String(data.estadoOperativo || 'disponible').trim().toLowerCase();
  if (INACTIVE_OP_STATES.has(op)) return false;
  const ciclo = String(data.estadoCicloVida || '').trim().toUpperCase();
  if (ciclo && ciclo !== 'ACTIVO') return false;
  return true;
}

function countsTowardMotorizedQuota(data, now) {
  if (isSemirremolqueTipo(data.tipoUnidad)) return false;
  if (isVehicleActiveOperational(data)) return true;
  if (data.cupoBloqueadoHasta) {
    const dt = new Date(data.cupoBloqueadoHasta);
    if (!Number.isNaN(dt.getTime()) && now.getTime() < dt.getTime()) return true;
  }
  return false;
}

function countsTowardSemirremolqueQuota(data) {
  return isSemirremolqueTipo(data.tipoUnidad) && isVehicleActiveOperational(data);
}

function computeExactCounters(vehicles, users, idEmpresa, now = new Date()) {
  const empVehs = vehicles.filter((v) => String(v.data.idEmpresa || '').trim() === idEmpresa);
  const empUsers = users.filter((u) => String(u.data.idEmpresa || '').trim() === idEmpresa);

  let camionesActivosCount = 0;
  let semirremolquesActivosCount = 0;
  for (const v of empVehs) {
    if (countsTowardMotorizedQuota(v.data, now)) camionesActivosCount++;
    if (countsTowardSemirremolqueQuota(v.data)) semirremolquesActivosCount++;
  }

  let choferesActivosCount = 0;
  let adminsActivosCount = 0;
  for (const u of empUsers) {
    const activo = u.data.activo === undefined || u.data.activo === null ? true : Boolean(u.data.activo);
    const estadoLab = String(u.data.estadoLaboral || 'activo').trim().toLowerCase();
    if (!activo || estadoLab === 'desvinculado') continue;
    const rol = String(u.data.rol || '').trim().toUpperCase();
    if (rol === 'CHOFER') choferesActivosCount++;
    else if (rol === 'ADMIN') adminsActivosCount++;
  }

  return {
    totalVehicles: empVehs.length,
    totalUsers: empUsers.length,
    camionesActivosCount,
    semirremolquesActivosCount,
    choferesActivosCount,
    adminsActivosCount,
  };
}

function mergeRawFields(existingFields, legacyFields) {
  // Mantiene existingFields como base y completa campos faltantes desde legacyFields.
  // Para tieneHistorialOperativo preserva true si alguno es true; para currentOdometer toma el mayor.
  const merged = { ...legacyFields, ...existingFields };

  const legHist = legacyFields.tieneHistorialOperativo?.booleanValue === true;
  const exHist = existingFields.tieneHistorialOperativo?.booleanValue === true;
  if (legHist || exHist) {
    merged.tieneHistorialOperativo = { booleanValue: true };
  }

  const legOdo = decodeValue(legacyFields.currentOdometer);
  const exOdo = decodeValue(existingFields.currentOdometer);
  if (typeof legOdo === 'number' && typeof exOdo === 'number' && legOdo > exOdo) {
    merged.currentOdometer = legacyFields.currentOdometer;
  }

  return merged;
}

function formatBackupStamp(d) {
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}_${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

async function fetchActiveViajes(token) {
  const activeStatuses = ['En Ruta', 'Programado', 'Borrador'];
  const map = new Map();
  for (const status of activeStatuses) {
    const rows = await runStructuredQuery(
      {
        from: [{ collectionId: 'viajes' }],
        where: {
          fieldFilter: {
            field: { fieldPath: 'status' },
            op: 'EQUAL',
            value: { stringValue: status },
          },
        },
        limit: 300,
      },
      token
    );
    for (const r of rows) map.set(r.id, r);
  }
  return Array.from(map.values());
}

async function fetchActiveJornadas(token) {
  const activeStatuses = ['En Curso', 'Abierta', 'ACTIVA', 'en_curso', 'abierta'];
  const map = new Map();
  for (const status of activeStatuses) {
    const rows = await runStructuredQuery(
      {
        from: [{ collectionId: 'jornadas' }],
        where: {
          fieldFilter: {
            field: { fieldPath: 'status' },
            op: 'EQUAL',
            value: { stringValue: status },
          },
        },
        limit: 300,
      },
      token
    );
    for (const r of rows) map.set(r.id, r);
  }
  return Array.from(map.values());
}

function findVehReferencesInDocs(docs) {
  const hits = [];
  for (const doc of docs) {
    const d = doc.data;
    const refs = {};
    for (const key of ['vehicleDocId', 'vehicleId', 'patenteCamion', 'ramplaDocId', 'trailerId', 'idCamion']) {
      const val = String(d[key] || '');
      if (val.toUpperCase().startsWith('VEH-')) {
        refs[key] = val;
      }
    }
    if (Object.keys(refs).length > 0) {
      hits.push({
        id: doc.id,
        idEmpresa: d.idEmpresa || '',
        status: d.status || '',
        refs,
      });
    }
  }
  return hits;
}

async function main() {
  const applyMode = process.argv.includes('--apply');
  console.log('==================================================================');
  console.log('HEIRLOG TMS — Gate 0C-2: Respaldo + Migración VEH-* + Auditoría');
  console.log(`Modo: ${applyMode ? 'APPLY (escritura controlada tras respaldo)' : 'DRY-RUN (solo lectura + respaldo JSON)'}`);
  console.log('==================================================================');

  refreshFirebaseCliAuth();
  const token = readFirebaseAccessToken();

  console.log('1. Leyendo colecciones acotadas desde bitacora-tms...');
  const [empresas, vehiculos, usuarios, activeViajes, activeJornadas] = await Promise.all([
    listAllDocuments('empresas', token),
    listAllDocuments('vehiculos', token),
    listAllDocuments('usuarios', token),
    fetchActiveViajes(token),
    fetchActiveJornadas(token),
  ]);

  console.log(`   - empresas: ${empresas.length}`);
  console.log(`   - vehiculos: ${vehiculos.length}`);
  console.log(`   - usuarios: ${usuarios.length}`);
  console.log(`   - viajes activos (En Ruta/Programado/Borrador): ${activeViajes.length}`);
  console.log(`   - jornadas activas: ${activeJornadas.length}`);

  // 2. Respaldo JSON local (gitignored en backups/)
  fs.mkdirSync(BACKUPS_DIR, { recursive: true });
  const backupFile = path.join(BACKUPS_DIR, `gate_0c2_backup_${formatBackupStamp(new Date())}.json`);
  const backupPayload = {
    createdAt: new Date().toISOString(),
    projectId: PROJECT_ID,
    mode: applyMode ? 'pre-apply' : 'dry-run',
    counts: {
      empresas: empresas.length,
      vehiculos: vehiculos.length,
      usuarios: usuarios.length,
      activeViajes: activeViajes.length,
      activeJornadas: activeJornadas.length,
    },
    empresas: empresas.map((d) => ({ id: d.id, fields: d.fields })),
    vehiculos: vehiculos.map((d) => ({ id: d.id, fields: d.fields })),
    usuarios: usuarios.map((d) => ({ id: d.id, fields: d.fields })),
    activeViajes: activeViajes.map((d) => ({ id: d.id, fields: d.fields })),
    activeJornadas: activeJornadas.map((d) => ({ id: d.id, fields: d.fields })),
  };
  fs.writeFileSync(backupFile, JSON.stringify(backupPayload, null, 2), 'utf8');
  console.log(`2. Respaldo JSON local guardado (gitignored): ${path.relative(REPO_ROOT, backupFile)}`);

  // 3. Diagnóstico de VEH-*, GDS12, referencias activas y contadores
  const vehById = new Map(vehiculos.map((v) => [v.id, v]));
  const legacyVehDocs = vehiculos.filter((v) => v.id.toUpperCase().startsWith('VEH-'));
  const nonCanonicalVehDocs = vehiculos.filter((v) => {
    const emp = String(v.data.idEmpresa || '').trim();
    const plate = normalizePlate(v.data.patente);
    return !emp || !plate || v.id !== `${emp}_${plate}`;
  });
  const gds12Docs = vehiculos.filter(
    (v) => v.id.toUpperCase().includes('GDS12') || normalizePlate(v.data.patente) === 'GDS12'
  );
  const activeViajesWithVeh = findVehReferencesInDocs(activeViajes);
  const activeJornadasWithVeh = findVehReferencesInDocs(activeJornadas);

  console.log('\n3. Diagnóstico de producción:');
  console.log(`   - Documentos vehiculos con prefijo VEH-*: ${legacyVehDocs.length}`);
  for (const v of legacyVehDocs) {
    const emp = String(v.data.idEmpresa || '').trim();
    const plate = normalizePlate(v.data.patente);
    const targetId = `${emp}_${plate}`;
    const targetExists = vehById.has(targetId);
    console.log(
      `     * ${v.id} -> ${targetId} | tipo=${v.data.tipoUnidad || 'tractocamion'} | op=${v.data.estadoOperativo || 'disponible'} | ciclo=${v.data.estadoCicloVida || 'ACTIVO'} | destinoExiste=${targetExists}`
    );
  }

  const otherNonCanonical = nonCanonicalVehDocs.filter((v) => !v.id.toUpperCase().startsWith('VEH-'));
  console.log(`   - Otros vehiculos con ID no canónico (sin VEH-*): ${otherNonCanonical.length}`);
  for (const v of otherNonCanonical) {
    const emp = String(v.data.idEmpresa || '').trim();
    const plate = normalizePlate(v.data.patente);
    console.log(
      `     * ${v.id} (esperado: ${emp}_${plate}) | tipo=${v.data.tipoUnidad || 'tractocamion'} | op=${v.data.estadoOperativo || 'disponible'}`
    );
  }

  console.log(`   - Rampla de prueba GDS12 detectada: ${gds12Docs.length}`);
  for (const g of gds12Docs) {
    console.log(`     * ${g.id} (idEmpresa=${g.data.idEmpresa}, patente=${g.data.patente})`);
  }

  console.log(`   - Viajes activos apuntando a VEH-*: ${activeViajesWithVeh.length}`);
  for (const h of activeViajesWithVeh) {
    console.log(`     * viaje/${h.id} (${h.status}): ${JSON.stringify(h.refs)}`);
  }
  console.log(`   - Jornadas activas apuntando a VEH-*: ${activeJornadasWithVeh.length}`);
  for (const h of activeJornadasWithVeh) {
    console.log(`     * jornada/${h.id} (${h.status}): ${JSON.stringify(h.refs)}`);
  }

  // Auditoría contadores tenant principal
  const targetCompany = empresas.find((e) => e.id === TARGET_TENANT);
  const currentCounters = targetCompany
    ? {
        camionesActivosCount: targetCompany.data.camionesActivosCount ?? null,
        semirremolquesActivosCount: targetCompany.data.semirremolquesActivosCount ?? null,
        choferesActivosCount: targetCompany.data.choferesActivosCount ?? null,
        adminsActivosCount: targetCompany.data.adminsActivosCount ?? null,
      }
    : null;
  const computedBefore = computeExactCounters(vehiculos, usuarios, TARGET_TENANT);
  console.log(`\n4. Contadores de ${TARGET_TENANT} (antes de migrar):`);
  console.log(`   - Almacenados en empresas/${TARGET_TENANT}:`, JSON.stringify(currentCounters));
  console.log(`   - Calculados reales:`, JSON.stringify(computedBefore));

  if (!applyMode) {
    console.log('\nDRY-RUN finalizado. Revisa el diagnóstico arriba y ejecuta con --apply para migrar.');
    return;
  }

  // 5. APPLY: Migrar VEH-* -> ${idEmpresa}_${PATENTE}
  console.log('\n5. Ejecutando migración controlada de documentos VEH-*...');
  const migratedMap = new Map();

  for (const legacy of legacyVehDocs) {
    const emp = String(legacy.data.idEmpresa || '').trim();
    const plate = normalizePlate(legacy.data.patente);
    if (!emp || !plate) {
      throw new Error(`Documento legacy ${legacy.id} sin idEmpresa o patente válida; abortando sin borrar.`);
    }
    const targetId = `${emp}_${plate}`;
    const existingTarget = vehById.get(targetId);

    const nextFields = existingTarget
      ? mergeRawFields(existingTarget.fields, legacy.fields)
      : { ...legacy.fields };

    // Garantizar patente normalizada en el documento canónico
    nextFields.patente = { stringValue: plate };
    nextFields.idEmpresa = { stringValue: emp };

    console.log(`   -> Escribiendo vehiculos/${targetId} (${existingTarget ? 'merge con existente' : 'creación canónica'})...`);
    await firestoreRequest('PATCH', `/vehiculos/${encodeURIComponent(targetId)}`, { fields: nextFields }, token);

    migratedMap.set(legacy.id, targetId);
  }

  // Actualizar referencias vehicleDocId en viajes/jornadas activas si las hubiera
  for (const hit of activeViajesWithVeh) {
    const patchFields = {};
    const mask = [];
    if (hit.refs.vehicleDocId && migratedMap.has(hit.refs.vehicleDocId)) {
      patchFields.vehicleDocId = { stringValue: migratedMap.get(hit.refs.vehicleDocId) };
      mask.push('vehicleDocId');
    }
    if (mask.length > 0) {
      const qs = mask.map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
      console.log(`   -> Actualizando referencia en viajes/${hit.id} (${mask.join(', ')})...`);
      await firestoreRequest('PATCH', `/viajes/${encodeURIComponent(hit.id)}?${qs}`, { fields: patchFields }, token);
    }
  }

  for (const hit of activeJornadasWithVeh) {
    const patchFields = {};
    const mask = [];
    if (hit.refs.vehicleDocId && migratedMap.has(hit.refs.vehicleDocId)) {
      patchFields.vehicleDocId = { stringValue: migratedMap.get(hit.refs.vehicleDocId) };
      mask.push('vehicleDocId');
    }
    if (mask.length > 0) {
      const qs = mask.map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
      console.log(`   -> Actualizando referencia en jornadas/${hit.id} (${mask.join(', ')})...`);
      await firestoreRequest('PATCH', `/jornadas/${encodeURIComponent(hit.id)}?${qs}`, { fields: patchFields }, token);
    }
  }

  // Eliminar documentos legacy VEH-* ya migrados y verificados
  for (const [legacyId, targetId] of migratedMap.entries()) {
    // Verificación previa de existencia del destino antes de borrar origen
    await firestoreRequest('GET', `/vehiculos/${encodeURIComponent(targetId)}`, undefined, token);
    console.log(`   -> Eliminando documento legacy vehiculos/${legacyId} (reemplazado por ${targetId})...`);
    await firestoreRequest('DELETE', `/vehiculos/${encodeURIComponent(legacyId)}`, undefined, token);
  }

  // 6. Verificación final post-migración y sincronización exacta de contadores
  console.log('\n6. Verificación post-migración en producción...');
  const [vehAfter, empAfterList, activeViajesAfter, activeJornadasAfter] = await Promise.all([
    listAllDocuments('vehiculos', token),
    listAllDocuments('empresas', token),
    fetchActiveViajes(token),
    fetchActiveJornadas(token),
  ]);

  const remainingLegacy = vehAfter.filter((v) => v.id.toUpperCase().startsWith('VEH-'));
  const remainingGds12 = vehAfter.filter(
    (v) => v.id.toUpperCase().includes('GDS12') || normalizePlate(v.data.patente) === 'GDS12'
  );
  const remainingActiveViajesVeh = findVehReferencesInDocs(activeViajesAfter);
  const remainingActiveJornadasVeh = findVehReferencesInDocs(activeJornadasAfter);

  const exactAfter = computeExactCounters(vehAfter, usuarios, TARGET_TENANT);
  const targetEmpAfter = empAfterList.find((e) => e.id === TARGET_TENANT);

  if (targetEmpAfter) {
    const needsSync =
      targetEmpAfter.data.camionesActivosCount !== exactAfter.camionesActivosCount ||
      targetEmpAfter.data.semirremolquesActivosCount !== exactAfter.semirremolquesActivosCount ||
      targetEmpAfter.data.choferesActivosCount !== exactAfter.choferesActivosCount ||
      targetEmpAfter.data.adminsActivosCount !== exactAfter.adminsActivosCount;

    if (needsSync) {
      console.log(`   -> Sincronizando contadores exactos en empresas/${TARGET_TENANT}...`);
      const mask = [
        'camionesActivosCount',
        'semirremolquesActivosCount',
        'choferesActivosCount',
        'adminsActivosCount',
      ];
      const qs = mask.map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
      await firestoreRequest(
        'PATCH',
        `/empresas/${encodeURIComponent(TARGET_TENANT)}?${qs}`,
        {
          fields: {
            camionesActivosCount: { integerValue: String(exactAfter.camionesActivosCount) },
            semirremolquesActivosCount: { integerValue: String(exactAfter.semirremolquesActivosCount) },
            choferesActivosCount: { integerValue: String(exactAfter.choferesActivosCount) },
            adminsActivosCount: { integerValue: String(exactAfter.adminsActivosCount) },
          },
        },
        token
      );
    } else {
      console.log(`   ✓ Contadores de empresas/${TARGET_TENANT} ya coinciden exactamente.`);
    }
  }

  console.log('\n==================================================================');
  console.log('RESUMEN DE CIERRE POST-MIGRACIÓN (PRODUCCIÓN)');
  console.log(`- Documentos VEH-* restantes:        ${remainingLegacy.length}`);
  console.log(`- Rampla de prueba GDS12 restante:   ${remainingGds12.length}`);
  console.log(`- Viajes activos apuntando a VEH-*:  ${remainingActiveViajesVeh.length}`);
  console.log(`- Jornadas activas apuntando VEH-*:  ${remainingActiveJornadasVeh.length}`);
  console.log(`- Contadores exactos ${TARGET_TENANT}:`);
  console.log(`    camionesActivosCount:       ${exactAfter.camionesActivosCount}`);
  console.log(`    semirremolquesActivosCount: ${exactAfter.semirremolquesActivosCount}`);
  console.log(`    choferesActivosCount:       ${exactAfter.choferesActivosCount}`);
  console.log(`    adminsActivosCount:         ${exactAfter.adminsActivosCount}`);
  console.log(`- Respaldo JSON local:               ${path.relative(REPO_ROOT, backupFile)}`);
  console.log('==================================================================');

  if (
    remainingLegacy.length > 0 ||
    remainingGds12.length > 0 ||
    remainingActiveViajesVeh.length > 0 ||
    remainingActiveJornadasVeh.length > 0
  ) {
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error('Error en Gate 0C-2:', err.message || err);
  process.exit(1);
});

