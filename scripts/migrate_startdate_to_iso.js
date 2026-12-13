#!/usr/bin/env node
/**
 * Migración idempotente CNT-001: normaliza `viajes.startDate` de Timestamp nativo
 * a String ISO-8601 local en zona horaria fija `America/Santiago` (`YYYY-MM-DDTHH:mm:ss.SSS`),
 * preservando el Timestamp original en `startedAtServer` si aún no existe.
 *
 * Uso:
 *   node scripts/migrate_startdate_to_iso.js            # Modo --dry-run (por defecto, solo lectura)
 *   node scripts/migrate_startdate_to_iso.js --dry-run  # Explícito (solo lectura)
 *   node scripts/migrate_startdate_to_iso.js --apply    # Aplica cambios en batches de máx. 450 docs
 *
 * Credenciales:
 *   Usa Application Default Credentials (ADC) o la variable de entorno
 *   `GOOGLE_APPLICATION_CREDENTIALS` apuntando al JSON de cuenta de servicio.
 *   NUNCA hardcodear claves en este script.
 */

'use strict';

const admin = require('firebase-admin');

const TIMEZONE = 'America/Santiago';
const MAX_BATCH_SIZE = 450;
const PAGE_SIZE = 500;

const santiagoFormatter = new Intl.DateTimeFormat('en-CA', {
  timeZone: TIMEZONE,
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hourCycle: 'h23',
});

/**
 * Convierte un objeto Date/Timestamp a ISO-8601 local en America/Santiago:
 * `YYYY-MM-DDTHH:mm:ss.SSS` (sin sufijo `Z`, independiente de la TZ del PC).
 */
function formatSantiagoIso(date) {
  const parts = santiagoFormatter.formatToParts(date);
  const map = {};
  for (const p of parts) {
    map[p.type] = p.value;
  }
  const hour = map.hour === '24' ? '00' : map.hour;
  const ms = String(date.getUTCMilliseconds()).padStart(3, '0');
  return `${map.year}-${map.month}-${map.day}T${hour}:${map.minute}:${map.second}.${ms}`;
}

function isFirestoreTimestamp(value) {
  if (!value || typeof value !== 'object') return false;
  if (value instanceof admin.firestore.Timestamp) return true;
  return (
    typeof value.toDate === 'function' &&
    typeof value.seconds === 'number' &&
    typeof value.nanoseconds === 'number'
  );
}

async function main() {
  const args = process.argv.slice(2);
  const applyMode = args.includes('--apply');
  const dryRun = !applyMode;

  console.log('==============================================================');
  console.log('Migración viajes.startDate (Timestamp -> ISO-8601 America/Santiago)');
  console.log(`Modo: ${dryRun ? 'DRY-RUN (solo lectura; pase --apply para escribir)' : 'APPLY (escritura activa)'}`);
  console.log('==============================================================');

  if (!admin.apps.length) {
    admin.initializeApp();
  }

  const db = admin.firestore();
  const collectionRef = db.collection('viajes');

  let scanned = 0;
  const toMigrate = [];
  let lastDoc = null;

  while (true) {
    let query = collectionRef
      .orderBy(admin.firestore.FieldPath.documentId())
      .limit(PAGE_SIZE);
    if (lastDoc) {
      query = query.startAfter(lastDoc);
    }

    const snap = await query.get();
    if (snap.empty) break;

    for (const doc of snap.docs) {
      scanned++;
      const data = doc.data();
      const startDate = data.startDate;
      if (isFirestoreTimestamp(startDate)) {
        const jsDate = startDate.toDate();
        const isoLocal = formatSantiagoIso(jsDate);
        const updatePayload = {
          startDate: isoLocal,
        };
        if (data.startedAtServer === undefined || data.startedAtServer === null) {
          updatePayload.startedAtServer = startDate;
        }
        toMigrate.push({
          id: doc.id,
          ref: doc.ref,
          isoLocal,
          preservesStartedAtServer: updatePayload.startedAtServer !== undefined,
          payload: updatePayload,
        });
      }
    }

    lastDoc = snap.docs[snap.docs.length - 1];
    if (snap.size < PAGE_SIZE) break;
  }

  console.log(`Documentos escaneados en viajes: ${scanned}`);
  console.log(`Documentos con startDate Timestamp a migrar: ${toMigrate.length}`);

  if (toMigrate.length === 0) {
    console.log('No hay documentos pendientes de migración.');
    return;
  }

  for (const item of toMigrate) {
    console.log(
      `  - ${item.id} -> startDate="${item.isoLocal}"${item.preservesStartedAtServer ? ' (+startedAtServer)' : ''}`
    );
  }

  if (dryRun) {
    console.log('');
    console.log('DRY-RUN finalizado sin escribir cambios. Ejecute con --apply para aplicar.');
    return;
  }

  let committed = 0;
  for (let i = 0; i < toMigrate.length; i += MAX_BATCH_SIZE) {
    const chunk = toMigrate.slice(i, i + MAX_BATCH_SIZE);
    const batch = db.batch();
    for (const item of chunk) {
      batch.update(item.ref, item.payload);
    }
    await batch.commit();
    committed += chunk.length;
    console.log(`Batch confirmado: ${committed}/${toMigrate.length} documentos migrados.`);
  }

  console.log(`Migración completada exitosamente (${committed} documentos actualizados).`);
}

if (require.main === module) {
  main().catch((err) => {
    console.error('Error durante la migración:', err);
    process.exit(1);
  });
}

module.exports = {
  formatSantiagoIso,
  isFirestoreTimestamp,
  TIMEZONE,
  MAX_BATCH_SIZE,
};

