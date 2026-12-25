/* eslint-disable no-console */
/**
 * Saneamiento post Gate 0C-2 — Auditoría (--dry-run) y Backfill seguro (--apply)
 * de referencias históricas a `VEH-1787795991810` / `VEH1787795991810`
 * en el tenant `transportes_inostroza_WLWS`.
 *
 * Uso:
 *   node scripts/backfill_legacy_veh_refs.js           # DRY-RUN (solo lectura)
 *   node scripts/backfill_legacy_veh_refs.js --apply   # Respaldo JSON en backups/ + backfill acotado + verificación final
 *
 * Seguridad:
 * - Jamás altera montos, fechas ni estados contables.
 * - Jamás modifica logs inmutables de `auditoria`.
 * - Reutiliza el token OAuth vigente de Firebase CLI sin imprimir secretos.
 */

'use strict';

const fs = require('fs');
const path = require('path');
const os = require('os');
const https = require('https');
const { execSync } = require('child_process');

const PROJECT_ID = 'bitacora-tms';
const TARGET_TENANT = 'transportes_inostroza_WLWS';
const LEGACY_ID = 'VEH-1787795991810';
const LEGACY_NORM = 'VEH1787795991810';
const CANONICAL_DOC_ID = 'transportes_inostroza_WLWS_JHBZ64';
const CANONICAL_PLATE = 'JHBZ64';

const REPO_ROOT = path.resolve(__dirname, '..');
const BACKUPS_DIR = path.join(REPO_ROOT, 'backups');
const FIREBASE_CONFIG_PATH = path.join(os.homedir(), '.config', 'configstore', 'firebase-tools.json');

const OPERATIONAL_COLLECTIONS = [
  'viajes',
  'jornadas',
  'gastos',
  'mantenimientos',
  'incidencias',
  'viaticos',
  'liquidaciones',
  'usuarios',
];

const BACKFILL_COLLECTIONS = [...OPERATIONAL_COLLECTIONS, 'cotizaciones'];

const EXTRA_AUDIT_ONLY_COLLECTIONS = [
  'vehiculos',
  'dte_emitidos',
  'cuentas_corrientes',
  'clientes',
  'tarifas_clientes',
  'tarifas',
  'remuneraciones',
  'antifraud_signals',
  'auditoria',
];

// Colecciones cuyo campo `vehicleId` almacena patente legible (consistente con
// Rentabilidad por Patente, Despacho, AntiFraud overlap y Liquidaciones detalleCruce).
const PLATE_IN_VEHICLE_ID_COLLECTIONS = new Set(['viajes', 'gastos', 'liquidaciones']);

// Colecciones donde además aseguramos `vehicleDocId = CANONICAL_DOC_ID`.
const ENSURE_VEHICLE_DOC_ID_COLLECTIONS = new Set(['viajes', 'gastos']);

const SPECIFIC_TRIP_IDS = [
  '998ecbe1-e37b-475a-91b7-2c521155eaaa',
  'VIAJE-1797973810896',
  'ccbdde4c-bd91-49d3-8d34-550f3efea460',
];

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

async function listTenantDocuments(collectionId, token) {
  // Query por idEmpresa == TARGET_TENANT para evitar leer otros tenants y mantener disciplina Spark.
  // Para colecciones sin índice o documentos legacy sin idEmpresa, caemos a list paginado y filtramos en memoria.
  try {
    const res = await firestoreRequest(
      'POST',
      ':runQuery',
      {
        structuredQuery: {
          from: [{ collectionId }],
          where: {
            fieldFilter: {
              field: { fieldPath: 'idEmpresa' },
              op: 'EQUAL',
              value: { stringValue: TARGET_TENANT },
            },
          },
        },
      },
      token
    );
    const docs = [];
    for (const row of Array.isArray(res) ? res : []) {
      if (row && row.document) {
        docs.push(decodeDoc(row.document));
      }
    }
    return docs;
  } catch (err) {
    console.warn(`   [warn] runQuery falló en ${collectionId} (${err.message}); usando listado paginado.`);
    const docs = [];
    let pageToken = null;
    while (true) {
      const qs = `?pageSize=300${pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : ''}`;
      const res = await firestoreRequest('GET', `/${collectionId}${qs}`, undefined, token);
      for (const raw of res.documents || []) {
        const d = decodeDoc(raw);
        if (!d.data.idEmpresa || String(d.data.idEmpresa).trim() === TARGET_TENANT) {
          docs.push(d);
        }
      }
      if (!res.nextPageToken) break;
      pageToken = res.nextPageToken;
    }
    return docs;
  }
}

function scanDecodedValue(value, currentPath, hits, otherVehHits) {
  if (value === null || value === undefined) return;
  if (typeof value === 'string') {
    const upper = value.toUpperCase();
    const norm = upper.replace(/[^A-Z0-9]/g, '');
    if (upper.includes(LEGACY_ID) || norm.includes(LEGACY_NORM)) {
      hits.push({ path: currentPath, value });
    } else if (upper.includes('VEH-') || /^VEH\d{8,}/.test(norm)) {
      otherVehHits.push({ path: currentPath, value });
    }
    return;
  }
  if (Array.isArray(value)) {
    for (let i = 0; i < value.length; i++) {
      scanDecodedValue(value[i], `${currentPath}[${i}]`, hits, otherVehHits);
    }
    return;
  }
  if (typeof value === 'object') {
    for (const [k, v] of Object.entries(value)) {
      scanDecodedValue(v, currentPath ? `${currentPath}.${k}` : k, hits, otherVehHits);
    }
  }
}

function replaceInFirestoreValue(rawVal, fieldName, collectionId) {
  if (!rawVal || typeof rawVal !== 'object') return { value: rawVal, changed: false };

  if ('stringValue' in rawVal) {
    const str = rawVal.stringValue;
    const upper = str.toUpperCase();
    const norm = upper.replace(/[^A-Z0-9]/g, '');
    if (!upper.includes(LEGACY_ID) && !norm.includes(LEGACY_NORM)) {
      return { value: rawVal, changed: false };
    }

    // Determinar el valor canónico exacto según colección y campo:
    // - `vehicleDocId` siempre usa CANONICAL_DOC_ID (`transportes_inostroza_WLWS_JHBZ64`).
    // - En `viajes`, `gastos` y `liquidaciones.detalleCruce`, `vehicleId` usa la patente (`JHBZ64`)
    //   para alinear con los registros sanos y con Rentabilidad por Patente / AntiFraud / Ziyu.
    // - En `incidencias` y `cotizaciones` (que tienen `vehiclePatente` aparte), `vehicleId` usa
    //   CANONICAL_DOC_ID (`transportes_inostroza_WLWS_JHBZ64`), exigido por `cotizador_provider.dart`.
    const keyLower = String(fieldName || '').toLowerCase();
    const isExplicitDocIdField =
      keyLower === 'vehicledocid' ||
      keyLower === 'rampladocid' ||
      keyLower === 'vehiculodocid';
    const isPlateField =
      keyLower.includes('patente') ||
      keyLower.includes('plate') ||
      keyLower === 'camion';
    const usePlate =
      !isExplicitDocIdField &&
      (isPlateField ||
        (keyLower === 'vehicleid' && PLATE_IN_VEHICLE_ID_COLLECTIONS.has(collectionId)));

    const replacement = usePlate ? CANONICAL_PLATE : CANONICAL_DOC_ID;
    let nextStr = str;
    if (str.trim().toUpperCase() === LEGACY_ID || norm === LEGACY_NORM) {
      nextStr = replacement;
    } else {
      nextStr = str
        .replace(new RegExp(LEGACY_ID, 'gi'), replacement)
        .replace(new RegExp(LEGACY_NORM, 'gi'), replacement);
    }

    return {
      value: { stringValue: nextStr },
      changed: nextStr !== str,
    };
  }

  if ('arrayValue' in rawVal) {
    const vals = rawVal.arrayValue.values || [];
    let anyChanged = false;
    const nextVals = vals.map((item) => {
      const r = replaceInFirestoreValue(item, fieldName, collectionId);
      if (r.changed) anyChanged = true;
      return r.value;
    });
    return {
      value: anyChanged ? { arrayValue: { values: nextVals } } : rawVal,
      changed: anyChanged,
    };
  }

  if ('mapValue' in rawVal) {
    const fields = rawVal.mapValue.fields || {};
    let anyChanged = false;
    const nextFields = {};
    for (const [k, v] of Object.entries(fields)) {
      const r = replaceInFirestoreValue(v, k, collectionId);
      if (r.changed) anyChanged = true;
      nextFields[k] = r.value;
    }
    return {
      value: anyChanged ? { mapValue: { fields: nextFields } } : rawVal,
      changed: anyChanged,
    };
  }

  return { value: rawVal, changed: false };
}

const PROTECTED_ACCOUNTING_FIELDS = new Set([
  'value',
  'tarifaFlete',
  'extraCostos',
  'sobreEstadia',
  'amount',
  'montoTotal',
  'montoNeto',
  'montoBruto',
  'totalNeto',
  'totalBruto',
  'status',
  'estado',
  'startDate',
  'endDate',
  'date',
  'fecha',
  'liquidacionId',
  'folio',
  'numeroFactura',
]);

function buildSafePatchForDoc(collectionId, doc) {
  const patchFields = {};
  const mask = [];

  for (const [topKey, rawVal] of Object.entries(doc.fields)) {
    if (PROTECTED_ACCOUNTING_FIELDS.has(topKey)) continue;
    const r = replaceInFirestoreValue(rawVal, topKey, collectionId);
    if (r.changed) {
      patchFields[topKey] = r.value;
      mask.push(topKey);
    }
  }

  // En `viajes` y `gastos` afectados, asegurar además `vehicleDocId = CANONICAL_DOC_ID`.
  if (ENSURE_VEHICLE_DOC_ID_COLLECTIONS.has(collectionId) && mask.length > 0) {
    if (doc.data.vehicleDocId !== CANONICAL_DOC_ID) {
      patchFields.vehicleDocId = { stringValue: CANONICAL_DOC_ID };
      if (!mask.includes('vehicleDocId')) mask.push('vehicleDocId');
    }
  }

  return { patchFields, mask };
}

function formatBackupStamp(d) {
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}_${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

async function auditCollections(collections, token) {
  const report = {};
  for (const col of collections) {
    const docs = await listTenantDocuments(col, token);
    const matchedDocs = [];
    const otherVehDocs = [];

    for (const doc of docs) {
      const hits = [];
      const otherHits = [];
      scanDecodedValue(doc.data, '', hits, otherHits);
      if (hits.length > 0) {
        matchedDocs.push({ doc, hits });
      }
      if (otherHits.length > 0) {
        otherVehDocs.push({ id: doc.id, otherHits });
      }
    }

    report[col] = {
      totalDocs: docs.length,
      matchedDocs,
      otherVehDocs,
      docs,
    };
  }
  return report;
}

async function main() {
  const applyMode = process.argv.includes('--apply');
  console.log('==================================================================');
  console.log('HEIRLOG TMS — Saneamiento Post Gate 0C-2 (VEH-1787795991810)');
  console.log(`Tenant: ${TARGET_TENANT}`);
  console.log(`Modo:   ${applyMode ? 'APPLY (respaldo JSON + backfill acotado + verificación)' : 'DRY-RUN (solo lectura)'}`);
  console.log('==================================================================');

  refreshFirebaseCliAuth();
  const token = readFirebaseAccessToken();

  console.log('\n1. Auditando las colecciones operativas + cotizaciones del tenant...');
  const opReport = await auditCollections(BACKFILL_COLLECTIONS, token);

  for (const col of BACKFILL_COLLECTIONS) {
    const r = opReport[col];
    console.log(
      `   - ${col.padEnd(16)} total=${String(r.totalDocs).padStart(4)} | hits_${LEGACY_ID}=${r.matchedDocs.length} | otros_VEH=${r.otherVehDocs.length}`
    );
  }

  // Inspeccionar los 3 viajes específicos reportados + muestra de viajes sanos de diciembre
  console.log('\n2. Inspección detallada de los 3 viajes reportados y convención en viajes sanos:');
  const viajesById = new Map(opReport.viajes.docs.map((d) => [d.id, d]));
  for (const tid of SPECIFIC_TRIP_IDS) {
    const found = viajesById.get(tid);
    if (!found) {
      console.log(`   - viajes/${tid}: NO ENCONTRADO en tenant ${TARGET_TENANT}`);
    } else {
      const d = found.data;
      console.log(
        `   - viajes/${tid}: ${JSON.stringify({
          status: d.status,
          billingType: d.billingType,
          startDate: d.startDate,
          osNumber: d.osNumber ?? null,
          guideNumber: d.guideNumber ?? null,
          containerNumber: d.containerNumber ?? null,
          vehicleId: d.vehicleId ?? null,
          vehicleDocId: d.vehicleDocId ?? null,
          patenteCamion: d.patenteCamion ?? null,
          patenteRemolque: d.patenteRemolque ?? null,
          value: d.value ?? null,
          liquidacionId: d.liquidacionId ?? null,
        })}`
      );
    }
  }

  const healthySamples = opReport.viajes.docs
    .filter((d) => !SPECIFIC_TRIP_IDS.includes(d.id) && d.data.vehicleId)
    .slice(0, 5);
  console.log('   Muestra de otros viajes del tenant (convención actual de campos vehículo):');
  for (const s of healthySamples) {
    console.log(
      `     * viajes/${s.id}: status=${s.data.status}, startDate=${s.data.startDate}, vehicleId=${JSON.stringify(
        s.data.vehicleId
      )}, vehicleDocId=${JSON.stringify(s.data.vehicleDocId ?? null)}`
    );
  }

  console.log('\n3. Escaneo read-only de colecciones complementarias (incluida auditoria inmutable):');
  const extraReport = await auditCollections(EXTRA_AUDIT_ONLY_COLLECTIONS, token);
  for (const col of EXTRA_AUDIT_ONLY_COLLECTIONS) {
    const r = extraReport[col];
    if (r.totalDocs > 0 || r.matchedDocs.length > 0 || r.otherVehDocs.length > 0) {
      console.log(
        `   - ${col.padEnd(20)} total=${String(r.totalDocs).padStart(4)} | hits_${LEGACY_ID}=${r.matchedDocs.length} | otros_VEH=${r.otherVehDocs.length}`
      );
      for (const item of r.matchedDocs) {
        console.log(`       * ${col}/${item.doc.id}: ${JSON.stringify(item.hits)}`);
      }
      for (const o of r.otherVehDocs) {
        console.log(`       [otro VEH-*] ${col}/${o.id}: ${JSON.stringify(o.otherHits)}`);
      }
    }
  }

  // Verificar existencia del vehículo canónico destino
  const canonicalVeh = extraReport.vehiculos.docs.find((v) => v.id === CANONICAL_DOC_ID);
  console.log(
    `\n4. Vehículo destino vehiculos/${CANONICAL_DOC_ID}: ${canonicalVeh
      ? `OK (patente=${canonicalVeh.data.patente}, tipo=${canonicalVeh.data.tipoUnidad}, estado=${canonicalVeh.data.estadoOperativo})`
      : 'NO ENCONTRADO (ABORTAR APPLY)'
    }`
  );

  // Plan de parches propuesto
  const plannedPatches = [];
  for (const col of BACKFILL_COLLECTIONS) {
    for (const item of opReport[col].matchedDocs) {
      const { patchFields, mask } = buildSafePatchForDoc(col, item.doc);
      if (mask.length > 0) {
        plannedPatches.push({
          collection: col,
          id: item.doc.id,
          beforeFields: item.doc.fields,
          beforeData: item.doc.data,
          mask,
          patchFields,
          previewAfter: Object.fromEntries(
            Object.entries(patchFields).map(([k, v]) => [k, decodeValue(v)])
          ),
        });
      }
    }
  }

  const byColCount = {};
  for (const p of plannedPatches) {
    byColCount[p.collection] = (byColCount[p.collection] || 0) + 1;
  }
  console.log(`\n5. Plan de backfill seguro (${plannedPatches.length} documento(s) a parchar): ${JSON.stringify(byColCount)}`);
  for (const col of BACKFILL_COLLECTIONS) {
    const sample = plannedPatches.find((p) => p.collection === col);
    if (sample) {
      console.log(
        `   - Ejemplo ${col}/${sample.id} | updateMask=[${sample.mask.join(', ')}] | preview=${JSON.stringify(
          sample.previewAfter
        ).slice(0, 220)}`
      );
    }
  }

  if (!applyMode) {
    console.log('\nDRY-RUN finalizado (0 escrituras en Firestore).');
    return;
  }

  if (!canonicalVeh) {
    throw new Error(`No existe vehiculos/${CANONICAL_DOC_ID}. Abortando backfill sin escribir.`);
  }

  // 6. Respaldo JSON previo (ignorado por Git en backups/)
  fs.mkdirSync(BACKUPS_DIR, { recursive: true });
  const backupFile = path.join(BACKUPS_DIR, `backfill_veh_refs_${formatBackupStamp(new Date())}.json`);
  const backupPayload = {
    createdAt: new Date().toISOString(),
    projectId: PROJECT_ID,
    tenant: TARGET_TENANT,
    legacyId: LEGACY_ID,
    canonicalDocId: CANONICAL_DOC_ID,
    canonicalPlate: CANONICAL_PLATE,
    affectedCount: plannedPatches.length,
    documents: plannedPatches.map((p) => ({
      collection: p.collection,
      id: p.id,
      fieldsBefore: p.beforeFields,
      plannedUpdateMask: p.mask,
      plannedAfter: p.previewAfter,
    })),
  };
  fs.writeFileSync(backupFile, JSON.stringify(backupPayload, null, 2), 'utf8');
  console.log(`\n6. Respaldo JSON previo guardado (gitignored): ${path.relative(REPO_ROOT, backupFile)}`);

  // 7. Aplicar parches estrictamente acotados con updateMask (concurrencia controlada de 8)
  console.log(`\n7. Aplicando backfill seguro con updateMask acotado (${plannedPatches.length} docs)...`);
  const CONCURRENCY = 8;
  for (let i = 0; i < plannedPatches.length; i += CONCURRENCY) {
    const slice = plannedPatches.slice(i, i + CONCURRENCY);
    await Promise.all(
      slice.map((p) => {
        const qs = p.mask.map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
        return firestoreRequest(
          'PATCH',
          `/${encodeURIComponent(p.collection)}/${encodeURIComponent(p.id)}?${qs}`,
          { fields: p.patchFields },
          token
        );
      })
    );
  }
  console.log(`   ✓ ${plannedPatches.length} documento(s) actualizados sin errores.`);

  // 8. Re-escaneo completo post-backfill verificando 0 referencias restantes e integridad contable
  console.log('\n8. Verificación final post-backfill en TODAS las colecciones del tenant...');
  const allToVerify = [...BACKFILL_COLLECTIONS, ...EXTRA_AUDIT_ONLY_COLLECTIONS];
  const postReport = await auditCollections(allToVerify, token);
  let remainingTotal = 0;
  for (const col of allToVerify) {
    const r = postReport[col];
    const count = r.matchedDocs.length;
    remainingTotal += count;
    if (r.totalDocs > 0 || count > 0) {
      console.log(`   - ${col.padEnd(20)} total=${String(r.totalDocs).padStart(4)} | restantes_${LEGACY_ID}=${count}`);
    }
  }

  // Verificar integridad de montos, fechas y estados contables en los 135 docs parchados
  let accountingDrift = 0;
  for (const p of plannedPatches) {
    const afterDoc = postReport[p.collection].docs.find((d) => d.id === p.id);
    if (!afterDoc) {
      accountingDrift++;
      continue;
    }
    for (const k of PROTECTED_ACCOUNTING_FIELDS) {
      const bVal = JSON.stringify(p.beforeData[k] ?? null);
      const aVal = JSON.stringify(afterDoc.data[k] ?? null);
      if (bVal !== aVal) {
        console.error(`   [DRIFT] ${p.collection}/${p.id}.${k}: ${bVal} -> ${aVal}`);
        accountingDrift++;
      }
    }
  }

  // Verificar estado final de los 3 viajes de diciembre reportados
  console.log('\n9. Estado final de los 3 viajes de diciembre reportados:');
  for (const tid of SPECIFIC_TRIP_IDS) {
    const doc = postReport.viajes.docs.find((d) => d.id === tid);
    console.log(
      `   - viajes/${tid}: ${doc
        ? JSON.stringify({
          status: doc.data.status,
          startDate: doc.data.startDate,
          value: doc.data.value,
          vehicleId: doc.data.vehicleId,
          vehicleDocId: doc.data.vehicleDocId,
          osNumber: doc.data.osNumber ?? null,
          guideNumber: doc.data.guideNumber ?? null,
          containerNumber: doc.data.containerNumber ?? null,
        })
        : 'NO ENCONTRADO'
      }`
    );
  }

  console.log('\n==================================================================');
  console.log(`CIERRE BACKFILL: ${plannedPatches.length} doc(s) actualizados | ${remainingTotal} referencia(s) restante(s) | drift contable=${accountingDrift}`);
  console.log(`Respaldo local:  ${path.relative(REPO_ROOT, backupFile)}`);
  console.log('==================================================================');

  if (remainingTotal > 0 || accountingDrift > 0) {
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error('Error en backfill_legacy_veh_refs:', err.message || err);
  process.exit(1);
});
