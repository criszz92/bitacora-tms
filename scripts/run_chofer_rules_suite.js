/* eslint-disable no-console */
/**
 * Suite real de Firestore Emulator para HEIRLOG TMS (sin dependencias npm).
 * Ejecuta 29 escenarios base de seguridad/CHOFER/multi-tenant + 9 escenarios Bloque 3
 * + 14 escenarios Bloque 3B + 12 escenarios Bloque 3C (Puerta Cerrada + Suscripción + Red-Team)
 * + 6 escenarios Bloque 1A (Colecciones SaaS HEIRLOG Console + soporte cross-tenant SUPER_ADMIN)
 * + 4 escenarios Gate 0C-2 (requireStrict = true, suscripcionVenceEn null "Sin fecha" y presupuesto <= 1.000 expresiones)
 * + 1 escenario Higiene Post 0C-2 (protección invitaciones ADMIN frente a ADMIN tenant + gastos.vehicleDocId)
 * + 6 escenarios Bloque 4F (Perfil Dual Seguro: esConductorActivo, cupo atómico, baja dual y jerarquía ADMIN/SUPER_ADMIN)
 * + 5 escenarios Bloque 2A (RegistrarPagoModal: viaticos/gastos/liquidaciones con bloque pago+R2, bloqueo CHOFER, 0 compiler warnings) = 86/86.
 *
 * Uso: node scripts/run_chofer_rules_suite.js
 */

const fs = require('fs');
const path = require('path');
const http = require('http');
const os = require('os');
const { spawn } = require('child_process');

const PROJECT_ID = 'heirlog-rules-test';
const HOST = '127.0.0.1';
const PORT = 8099;
const RULES_PATH = path.resolve(__dirname, '..', 'firestore.rules');

function findJava() {
  const candidates = [
    process.env.JAVA_HOME ? path.join(process.env.JAVA_HOME, 'bin', 'java.exe') : null,
    'C:\\Program Files\\Java\\jdk-26\\bin\\java.exe',
    'java',
  ].filter(Boolean);
  for (const c of candidates) {
    if (c === 'java' || fs.existsSync(c)) return c;
  }
  return 'java';
}

function findEmulatorJar() {
  const base = path.join(os.homedir(), '.cache', 'firebase', 'emulators');
  const exact = path.join(base, 'cloud-firestore-emulator-v1.20.4.jar');
  if (fs.existsSync(exact)) return exact;
  if (fs.existsSync(base)) {
    const jars = fs
      .readdirSync(base)
      .filter((f) => f.startsWith('cloud-firestore-emulator-') && f.endsWith('.jar'))
      .sort()
      .reverse();
    if (jars.length > 0) return path.join(base, jars[0]);
  }
  throw new Error(`No se encontró cloud-firestore-emulator JAR en ${base}`);
}

function makeJwt(uid, email = null) {
  const header = Buffer.from(JSON.stringify({ alg: 'none', typ: 'JWT' })).toString('base64url');
  const payloadObj = {
    user_id: uid,
    sub: uid,
    aud: PROJECT_ID,
    iss: `https://securetoken.google.com/${PROJECT_ID}`,
    iat: Math.floor(Date.now() / 1000),
    exp: Math.floor(Date.now() / 1000) + 3600,
    ...(email ? { email, email_verified: true } : {}),
  };
  const payload = Buffer.from(JSON.stringify(payloadObj)).toString('base64url');
  return `${header}.${payload}.`;
}

function encodeValue(val) {
  if (val === null || val === undefined) return { nullValue: null };
  if (typeof val === 'boolean') return { booleanValue: val };
  if (typeof val === 'number') {
    return Number.isInteger(val) ? { integerValue: String(val) } : { doubleValue: val };
  }
  if (typeof val === 'string') return { stringValue: val };
  if (val instanceof Date) return { timestampValue: val.toISOString() };
  if (Array.isArray(val)) return { arrayValue: { values: val.map(encodeValue) } };
  if (typeof val === 'object') {
    const fields = {};
    for (const [k, v] of Object.entries(val)) {
      if (v !== undefined) fields[k] = encodeValue(v);
    }
    return { mapValue: { fields } };
  }
  return { stringValue: String(val) };
}

function toDocFields(obj) {
  const fields = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined) fields[k] = encodeValue(v);
  }
  return fields;
}

function docName(docPath) {
  return `projects/${PROJECT_ID}/databases/(default)/documents/${docPath}`;
}

function request(method, reqPath, { body = null, token = null, contentType = 'application/json' } = {}) {
  return new Promise((resolve, reject) => {
    const headers = {};
    if (token) headers.Authorization = `Bearer ${token}`;
    let payload = null;
    if (body !== null) {
      payload = typeof body === 'string' ? body : JSON.stringify(body);
      headers['Content-Type'] = contentType;
      headers['Content-Length'] = Buffer.byteLength(payload);
    }
    const req = http.request({ host: HOST, port: PORT, method, path: reqPath, headers }, (res) => {
      let data = '';
      res.on('data', (chunk) => (data += chunk));
      res.on('end', () => resolve({ status: res.statusCode, body: data }));
    });
    req.on('error', reject);
    if (payload !== null) req.write(payload);
    req.end();
  });
}

async function waitForEmulator(timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const res = await request('GET', '/');
      if (res.status >= 200 && res.status < 500) return;
    } catch (_) {
      // retry
    }
    await new Promise((r) => setTimeout(r, 250));
  }
  throw new Error('Firestore Emulator no respondió a tiempo.');
}

async function loadRules() {
  const source = fs.readFileSync(RULES_PATH, 'utf8');
  const res = await request('PUT', `/emulator/v1/projects/${PROJECT_ID}:securityRules`, {
    body: {
      rules: {
        files: [{ name: 'firestore.rules', content: source }],
      },
    },
  });
  if (res.status !== 200) {
    throw new Error(`Error cargando firestore.rules (${res.status}): ${res.body}`);
  }
  try {
    const parsed = res.body ? JSON.parse(res.body) : {};
    return Array.isArray(parsed.issues) ? parsed.issues : [];
  } catch (_) {
    return [];
  }
}

async function clearDb() {
  await request('DELETE', `/emulator/v1/projects/${PROJECT_ID}/databases/(default)/documents`);
}

async function seedDoc(docPath, data) {
  const res = await request('PATCH', `/v1/${docName(docPath)}`, {
    token: 'owner',
    body: { fields: toDocFields(data) },
  });
  if (res.status !== 200) {
    throw new Error(`Seed failed for ${docPath} (${res.status}): ${res.body}`);
  }
}

async function getDoc(docPath, token) {
  return request('GET', `/v1/${docName(docPath)}`, { token });
}

async function listCol(colPath, empId, token) {
  return request('POST', `/v1/projects/${PROJECT_ID}/databases/(default)/documents:runQuery`, {
    token,
    body: {
      structuredQuery: {
        from: [{ collectionId: colPath }],
        where: {
          fieldFilter: {
            field: { fieldPath: 'idEmpresa' },
            op: 'EQUAL',
            value: { stringValue: empId },
          },
        },
      },
    },
  });
}

async function createDoc(colPath, docId, data, token) {
  return request(
    'POST',
    `/v1/projects/${PROJECT_ID}/databases/(default)/documents/${colPath}?documentId=${encodeURIComponent(docId)}`,
    { token, body: { fields: toDocFields(data) } }
  );
}

async function patchDoc(docPath, data, token) {
  const keys = Object.keys(data);
  const qs = keys.map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
  return request('PATCH', `/v1/${docName(docPath)}?${qs}`, {
    token,
    body: { fields: toDocFields(data) },
  });
}

async function deleteDoc(docPath, token) {
  return request('DELETE', `/v1/${docName(docPath)}`, { token });
}

async function commitBatch(writes, token) {
  return request('POST', `/v1/projects/${PROJECT_ID}/databases/(default)/documents:commit`, {
    token,
    body: { writes },
  });
}

function writeSet(docPath, data) {
  return { update: { name: docName(docPath), fields: toDocFields(data) } };
}

function writeUpdate(docPath, data) {
  return {
    update: { name: docName(docPath), fields: toDocFields(data) },
    updateMask: { fieldPaths: Object.keys(data) },
  };
}

function writeDelete(docPath) {
  return { delete: docName(docPath) };
}

async function runSuite() {
  const javaBin = findJava();
  const jarPath = findEmulatorJar();
  const proc = spawn(
    javaBin,
    ['-Duser.language=en', '-Duser.country=US', '-jar', jarPath, '--host', HOST, '--port', String(PORT)],
    {
      stdio: ['ignore', 'pipe', 'pipe'],
    }
  );

  let stderrBuf = '';
  proc.stderr.on('data', (d) => (stderrBuf += d.toString()));

  const results = [];
  const exprLimitScenarios = [];
  async function check(name, fn) {
    const beforeLen = stderrBuf.length;
    try {
      await fn();
      results.push({ name, ok: true });
      console.log(`  PASS  ${name}`);
    } catch (err) {
      results.push({ name, ok: false, err: err.message });
      console.error(`  FAIL  ${name}: ${err.message}`);
    }
    const delta = stderrBuf.slice(beforeLen);
    if (/maximum of 1000 expressions/i.test(delta)) {
      const m = delta.match(/Unable to evaluate[^\r\n]+/);
      const loc = m ? m[0].replace(/Unable to evaluate the expression as the maximum of 1000 expressions to evaluate has been reached\./g, '1000-EXPR').slice(0, 140) : '';
      exprLimitScenarios.push(`${name} (${loc})`);
    }
  }

  function assertAllow(res, label) {
    if (res.status !== 200) {
      throw new Error(`${label}: expected ALLOW (200), got ${res.status} — ${res.body.slice(0, 260)}`);
    }
  }

  function assertDeny(res, label) {
    if (res.status !== 403 && res.status !== 401) {
      throw new Error(`${label}: expected DENY (403/401), got ${res.status} — ${res.body.slice(0, 260)}`);
    }
  }

  try {
    await waitForEmulator();
    const compilerIssues = await loadRules();
    await clearDb();

    // Seed baseline multi-tenant data
    await seedDoc('empresas/emp_a', {
      nombre: 'Empresa Alpha SpA',
      idAdmin: 'admin_a',
      creadaEn: '2026-01-01T00:00:00.000Z',
      activo: true,
      maxCamiones: 2,
      camionesActivosCount: 1,
      semirremolquesActivosCount: 1,
    });
    await seedDoc('empresas/emp_b', {
      nombre: 'Empresa Beta SpA',
      idAdmin: 'admin_b',
      creadaEn: '2026-01-01T00:00:00.000Z',
      activo: true,
      maxCamiones: 1,
      camionesActivosCount: 0,
    });

    await seedDoc('usuarios/super_1', {
      uid: 'super_1',
      nombre: 'Super Admin',
      email: 'super@heirlog.cl',
      rol: 'SUPER_ADMIN',
      idEmpresa: 'emp_a',
      activo: true,
      isSuperAdmin: true,
    });
    await seedDoc('usuarios/admin_a', {
      uid: 'admin_a',
      nombre: 'Admin Alpha',
      email: 'admin@alpha.cl',
      rol: 'ADMIN',
      idEmpresa: 'emp_a',
      activo: true,
    });
    await seedDoc('usuarios/admin_b', {
      uid: 'admin_b',
      nombre: 'Admin Beta',
      email: 'admin@beta.cl',
      rol: 'ADMIN',
      idEmpresa: 'emp_b',
      activo: true,
    });
    await seedDoc('usuarios/chofer_a', {
      uid: 'chofer_a',
      nombre: 'Chofer Alpha',
      email: 'chofer@alpha.cl',
      rol: 'CHOFER',
      idEmpresa: 'emp_a',
      activo: true,
      estadoLaboral: 'activo',
    });
    await seedDoc('usuarios/chofer_a_off', {
      uid: 'chofer_a_off',
      nombre: 'Chofer Desvinculado',
      email: 'off@alpha.cl',
      rol: 'CHOFER',
      idEmpresa: 'emp_a',
      activo: false,
      estadoLaboral: 'desvinculado',
    });
    await seedDoc('usuarios/chofer_b', {
      uid: 'chofer_b',
      nombre: 'Chofer Beta',
      email: 'chofer@beta.cl',
      rol: 'CHOFER',
      idEmpresa: 'emp_b',
      activo: true,
      estadoLaboral: 'activo',
    });

    await seedDoc('vehiculos/emp_a_AA1111', {
      idEmpresa: 'emp_a',
      patente: 'AA1111',
      tipoUnidad: 'tractocamion',
      estadoOperativo: 'disponible',
      currentOdometer: 100000,
    });
    await seedDoc('vehiculos/emp_a_RMPL01', {
      idEmpresa: 'emp_a',
      patente: 'RMPL01',
      tipoUnidad: 'semirremolque',
      estadoOperativo: 'disponible',
    });
    await seedDoc('viajes/trip_a1', {
      idEmpresa: 'emp_a',
      idChofer: 'chofer_a',
      status: 'En Ruta',
      value: 150000,
      tarifaFlete: 150000,
      client: 'Mandante Alpha',
      mandante: 'Mandante Alpha',
      osNumber: 'OS-100',
      origin: 'San Antonio',
      destination: 'Santiago',
      vehiclePatente: 'AA1111',
      kmEstimados: 110,
      kmRecorridos: 10,
    });
    await seedDoc('viajes/trip_a_manual', {
      idEmpresa: 'emp_a',
      idChofer: 'chofer_a',
      status: 'En Ruta',
      value: 0,
      tarifaFlete: 0,
      client: 'Mandante Alpha',
      mandante: 'Mandante Alpha',
      osNumber: 'OS-101',
      origin: 'Valparaíso',
      destination: 'Rancagua',
      vehiclePatente: 'AA1111',
    });
    await seedDoc('viajes/trip_b1', {
      idEmpresa: 'emp_b',
      idChofer: 'chofer_b',
      status: 'En Ruta',
      value: 200000,
      tarifaFlete: 200000,
      client: 'Mandante Beta',
    });
    await seedDoc('secrets/modogps', {
      idEmpresa: 'emp_a',
      token: 'secret-token',
    });
    await seedDoc('app_version/android_driver', {
      version: '1.1.27',
      buildNumber: 38,
    });
    await seedDoc('viaticos/viat_a1', {
      idEmpresa: 'emp_a',
      idChofer: 'chofer_a',
      estado: 'pendiente',
      montoTotal: 25000,
    });
    await seedDoc('clientes/cli_a1', {
      idEmpresa: 'emp_a',
      razonSocial: 'Mandante Alpha SpA',
    });
    await seedDoc('clientes/cli_b1', {
      idEmpresa: 'emp_b',
      razonSocial: 'Mandante Beta SpA',
    });
    await seedDoc('movimientos_cuenta_corriente/mov_a1', {
      idEmpresa: 'emp_a',
      clienteId: 'cli_a1',
      tipo: 'FACTURA_EMITIDA',
      montoBruto: 119000,
    });

    const tokSuper = makeJwt('super_1', 'super@heirlog.cl');
    const tokAdminA = makeJwt('admin_a', 'admin@alpha.cl');
    const tokAdminB = makeJwt('admin_b', 'admin@beta.cl');
    const tokChoferA = makeJwt('chofer_a', 'chofer@alpha.cl');
    const tokChoferOff = makeJwt('chofer_a_off', 'off@alpha.cl');
    const tokChoferB = makeJwt('chofer_b', 'chofer@beta.cl');

    console.log('\nHEIRLOG Firestore Rules Emulator Suite (102 escenarios)');

    // ─── 1–29: Base CHOFER / Seguridad / Multi-Tenant ────────────────────────
    await check('01. CHOFER A lee su propio perfil', async () => {
      assertAllow(await getDoc('usuarios/chofer_a', tokChoferA), 'get own user');
    });
    await check('02. CHOFER A no puede leer perfil de Empresa B', async () => {
      assertDeny(await getDoc('usuarios/chofer_b', tokChoferA), 'get user emp_b');
    });
    await check('03. CHOFER A no puede escalar rol a ADMIN', async () => {
      assertDeny(await patchDoc('usuarios/chofer_a', { rol: 'ADMIN' }, tokChoferA), 'escalate rol');
    });
    await check('04. CHOFER A no puede activar isSuperAdmin', async () => {
      assertDeny(await patchDoc('usuarios/chofer_a', { isSuperAdmin: true }, tokChoferA), 'set isSuperAdmin');
    });
    await check('05. CHOFER A puede actualizar su fcmToken', async () => {
      assertAllow(await patchDoc('usuarios/chofer_a', { fcmToken: 'tok-abc-123' }, tokChoferA), 'update fcmToken');
    });
    await check('06. CHOFER desvinculado no puede leer viajes', async () => {
      assertDeny(await getDoc('viajes/trip_a1', tokChoferOff), 'off driver read trip');
    });
    await check('07. CHOFER A lee su propio viaje', async () => {
      assertAllow(await getDoc('viajes/trip_a1', tokChoferA), 'chofer read own trip');
    });
    await check('08. CHOFER A no puede leer viaje de Empresa B', async () => {
      assertDeny(await getDoc('viajes/trip_b1', tokChoferA), 'chofer read trip emp_b');
    });
    await check('09. CHOFER A no puede modificar value de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { value: 999999 }, tokChoferA), 'modify value');
    });
    await check('10. CHOFER A no puede modificar tarifaFlete en viaje asignado', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { tarifaFlete: 999999 }, tokChoferA), 'modify tarifaFlete');
    });
    await check('11. CHOFER A no puede modificar client de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { client: 'Hack SA' }, tokChoferA), 'modify client');
    });
    await check('12. CHOFER A no puede modificar mandante de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { mandante: 'Hack SA' }, tokChoferA), 'modify mandante');
    });
    await check('13. CHOFER A no puede modificar osNumber de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { osNumber: 'HACK-1' }, tokChoferA), 'modify osNumber');
    });
    await check('14. CHOFER A no puede modificar comision de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { comision: 99999 }, tokChoferA), 'modify comision');
    });
    await check('15. CHOFER A no puede reasignar idChofer', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { idChofer: 'chofer_b' }, tokChoferA), 'modify idChofer');
    });
    await check('16. CHOFER A no puede cambiar idEmpresa de viaje', async () => {
      assertDeny(await patchDoc('viajes/trip_a1', { idEmpresa: 'emp_b' }, tokChoferA), 'modify idEmpresa');
    });
    await check('17. CHOFER A no puede eliminar viajes', async () => {
      assertDeny(await deleteDoc('viajes/trip_a1', tokChoferA), 'delete trip');
    });
    await check('18. CHOFER A puede actualizar kmRecorridos en su viaje', async () => {
      assertAllow(await patchDoc('viajes/trip_a1', { kmRecorridos: 120 }, tokChoferA), 'update kmRecorridos');
    });
    await check('19. CHOFER A puede sincronizar tarifaFlete 0==0 en cierre manual', async () => {
      assertAllow(
        await patchDoc('viajes/trip_a_manual', { tarifaFlete: 0, status: 'Finalizado' }, tokChoferA),
        'sync 0==0 manual close'
      );
    });
    await check('20. CHOFER A no puede leer secrets/modogps', async () => {
      assertDeny(await getDoc('secrets/modogps', tokChoferA), 'read secrets');
    });
    await check('21. CHOFER A lee app_version/android_driver', async () => {
      assertAllow(await getDoc('app_version/android_driver', tokChoferA), 'read app_version');
    });
    await check('22. ADMIN A no puede escribir app_version/android_driver', async () => {
      assertDeny(await patchDoc('app_version/android_driver', { version: '9.9.9' }, tokAdminA), 'admin write app_version');
    });
    await check('23. SUPER_ADMIN puede escribir app_version/android_driver', async () => {
      assertAllow(await patchDoc('app_version/android_driver', { version: '1.1.28' }, tokSuper), 'super write app_version');
    });
    await check('24. CHOFER A puede actualizar odómetro en vehículo propio', async () => {
      assertAllow(
        await patchDoc('vehiculos/emp_a_AA1111', { currentOdometer: 100500 }, tokChoferA),
        'update odometer'
      );
    });
    await check('25. CHOFER A no puede modificar estadoOperativo de vehículo', async () => {
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { estadoOperativo: 'fuera_servicio' }, tokChoferA),
        'chofer change estadoOperativo'
      );
    });
    await check('26. CHOFER A puede crear viático pendiente propio', async () => {
      assertAllow(
        await createDoc(
          'viaticos',
          'viat_a_new',
          { idEmpresa: 'emp_a', idChofer: 'chofer_a', estado: 'pendiente', montoTotal: 15000 },
          tokChoferA
        ),
        'create viatico'
      );
    });
    await check('27. CHOFER A no puede crear viático ya pagado', async () => {
      assertDeny(
        await createDoc(
          'viaticos',
          'viat_a_hack',
          { idEmpresa: 'emp_a', idChofer: 'chofer_a', estado: 'pagado', montoTotal: 99999 },
          tokChoferA
        ),
        'create paid viatico'
      );
    });
    await check('28. ADMIN A lista solo clientes de Empresa A', async () => {
      assertAllow(await listCol('clientes', 'emp_a', tokAdminA), 'list clientes emp_a');
    });
    await check('29. Nadie puede borrar movimientos_cuenta_corriente', async () => {
      assertDeny(await deleteDoc('movimientos_cuenta_corriente/mov_a1', tokAdminA), 'delete cc');
      assertDeny(await deleteDoc('movimientos_cuenta_corriente/mov_a1', tokSuper), 'super delete cc');
    });

    // ─── 30–38: Bloque 3 (maxCamiones + Empresa B aislamiento estricto) ──────
    await check('30. [B3] ADMIN A no puede modificar maxCamiones', async () => {
      assertDeny(await patchDoc('empresas/emp_a', { maxCamiones: 99 }, tokAdminA), 'admin edit maxCamiones');
    });
    await check('31. [B3] SUPER_ADMIN sí puede modificar maxCamiones', async () => {
      assertAllow(await patchDoc('empresas/emp_a', { maxCamiones: 2 }, tokSuper), 'super edit maxCamiones');
    });
    await check('32. [B3] ADMIN A crea 2do camión (1→2/2) con batch atómico', async () => {
      assertAllow(
        await commitBatch(
          [
            writeSet('vehiculos/emp_a_BB2222', {
              idEmpresa: 'emp_a',
              patente: 'BB2222',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_a', {
              camionesActivosCount: 2,
              quotaReleaseVehicleId: null,
            }),
          ],
          tokAdminA
        ),
        'create 2nd truck within quota'
      );
    });
    await check('33. [B3] ADMIN A NO puede crear 3er camión sobre cupo (2/2)', async () => {
      assertDeny(
        await commitBatch(
          [
            writeSet('vehiculos/emp_a_CC3333', {
              idEmpresa: 'emp_a',
              patente: 'CC3333',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_a', {
              camionesActivosCount: 3,
              quotaReleaseVehicleId: null,
            }),
          ],
          tokAdminA
        ),
        'block 3rd truck over quota'
      );
    });
    await check('34. [B3] ADMIN A NO puede eludir cupo creando camión sin incrementar contador', async () => {
      assertDeny(
        await createDoc(
          'vehiculos',
          'emp_a_CC3333_bypass',
          {
            idEmpresa: 'emp_a',
            patente: 'CC3333',
            tipoUnidad: 'tractocamion',
            estadoOperativo: 'disponible',
          },
          tokAdminA
        ),
        'block bypass without counter update'
      );
    });
    await check('35. [B3] ADMIN A SÍ puede agregar semirremolque con cupo motorizado lleno (2/2) respetando maxSemirremolques', async () => {
      assertAllow(
        await commitBatch(
          [
            writeSet('vehiculos/emp_a_RMPL02', {
              idEmpresa: 'emp_a',
              patente: 'RMPL02',
              tipoUnidad: 'semirremolque',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_a', {
              semirremolquesActivosCount: 2,
              quotaReleaseSemirremolqueId: null,
            }),
          ],
          tokAdminA
        ),
        'allow semirremolque at full motorized quota'
      );
    });
    await check('36. [B3] ADMIN A NO puede decrementar camionesActivosCount sin liberar unidad real', async () => {
      assertDeny(
        await patchDoc(
          'empresas/emp_a',
          { camionesActivosCount: 1, quotaReleaseVehicleId: 'emp_a_AA1111' },
          tokAdminA
        ),
        'block fake quota release'
      );
    });
    await check('37. [B3] ADMIN A libera cupo marcando fuera_servicio + puede crear reemplazo', async () => {
      assertAllow(
        await commitBatch(
          [
            writeUpdate('vehiculos/emp_a_BB2222', { estadoOperativo: 'fuera_servicio' }),
            writeUpdate('empresas/emp_a', {
              camionesActivosCount: 1,
              quotaReleaseVehicleId: 'emp_a_BB2222',
            }),
          ],
          tokAdminA
        ),
        'release quota slot'
      );
      assertAllow(
        await commitBatch(
          [
            writeSet('vehiculos/emp_a_CC3333', {
              idEmpresa: 'emp_a',
              patente: 'CC3333',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_a', {
              camionesActivosCount: 2,
              quotaReleaseVehicleId: null,
            }),
          ],
          tokAdminA
        ),
        'create replacement truck'
      );
    });
    await check('38. [B3] Aislamiento estricto Empresa A vs Empresa B (cero lectura/escritura cruzada)', async () => {
      assertDeny(await getDoc('empresas/emp_a', tokAdminB), 'admin_b get emp_a');
      assertDeny(await getDoc('vehiculos/emp_a_AA1111', tokAdminB), 'admin_b get veh emp_a');
      assertDeny(await getDoc('clientes/cli_a1', tokAdminB), 'admin_b get cli emp_a');
      assertDeny(await getDoc('movimientos_cuenta_corriente/mov_a1', tokAdminB), 'admin_b get cc emp_a');
      assertDeny(await listCol('vehiculos', 'emp_a', tokAdminB), 'admin_b list veh emp_a');
      assertDeny(await getDoc('empresas/emp_b', tokAdminA), 'admin_a get emp_b');
      assertDeny(await getDoc('viajes/trip_b1', tokChoferA), 'chofer_a get trip emp_b');
      assertDeny(await getDoc('viajes/trip_a1', tokChoferB), 'chofer_b get trip emp_a');
    });

    // ─── 39–52: Bloque 3B (Blindaje Antifraude Operativo y Comercial) ────────
    await check('39. [B3B] ADMIN A no puede modificar maxSemirremolques ni maxChoferes', async () => {
      assertDeny(await patchDoc('empresas/emp_a', { maxSemirremolques: 99 }, tokAdminA), 'admin edit maxSemi');
      assertDeny(await patchDoc('empresas/emp_a', { maxChoferes: 99 }, tokAdminA), 'admin edit maxChoferes');
      assertAllow(
        await patchDoc('empresas/emp_a', { maxSemirremolques: 2, maxChoferes: 5 }, tokSuper),
        'super edit maxSemi & maxChoferes'
      );
    });
    await check('40. [B3B] ADMIN A NO puede crear semirremolque sobre maxSemirremolques (2/2)', async () => {
      assertDeny(
        await commitBatch(
          [
            writeSet('vehiculos/emp_a_RMPL03', {
              idEmpresa: 'emp_a',
              patente: 'RMPL03',
              tipoUnidad: 'semirremolque',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_a', {
              semirremolquesActivosCount: 3,
              quotaReleaseSemirremolqueId: null,
            }),
          ],
          tokAdminA
        ),
        'block semi over maxSemirremolques'
      );
    });
    await check('41. [B3B] Candado 6: patente inválida (7 chars / solo números) rechazada; patenteExtranjera=true permitida', async () => {
      assertDeny(
        await commitBatch(
          [
            writeSet('vehiculos/emp_b_BAD1234', {
              idEmpresa: 'emp_b',
              patente: 'BAD1234',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_b', { camionesActivosCount: 1 }),
          ],
          tokAdminB
        ),
        'reject 7-char non-foreign plate'
      );
      assertDeny(
        await commitBatch(
          [
            writeSet('vehiculos/emp_b_123456', {
              idEmpresa: 'emp_b',
              patente: '123456',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_b', { camionesActivosCount: 1 }),
          ],
          tokAdminB
        ),
        'reject digits-only plate'
      );
      assertAllow(
        await commitBatch(
          [
            writeSet('vehiculos/emp_b_AA123BB', {
              idEmpresa: 'emp_b',
              patente: 'AA123BB',
              patenteExtranjera: true,
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_b', { camionesActivosCount: 1 }),
          ],
          tokAdminB
        ),
        'allow foreign plate with flag'
      );
    });
    await check('42. [B3B] Candado 4: ADMIN A NO puede borrar vehículo con tieneHistorialOperativo=true (SUPER_ADMIN sí)', async () => {
      await seedDoc('vehiculos/emp_a_HIST01', {
        idEmpresa: 'emp_a',
        patente: 'HIST01',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'fuera_servicio',
        tieneHistorialOperativo: true,
      });
      assertDeny(await deleteDoc('vehiculos/emp_a_HIST01', tokAdminA), 'admin delete vehicle with history');
      assertAllow(await deleteDoc('vehiculos/emp_a_HIST01', tokSuper), 'super delete vehicle with history');
    });
    await check('43. [B3B] Candado 4: ADMIN A NO puede liberar camionesActivosCount mientras cupoBloqueadoHasta > ahora', async () => {
      const futureLock = new Date(Date.now() + 15 * 24 * 3600 * 1000);
      await seedDoc('vehiculos/emp_a_AA1111', {
        idEmpresa: 'emp_a',
        patente: 'AA1111',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
        tieneHistorialOperativo: true,
        cupoBloqueadoHasta: futureLock,
        ultimoMesOperado: '2026-12',
      });
      // Pasar a fuera_servicio SIN liberar cupo sí permitido
      assertAllow(
        await patchDoc('vehiculos/emp_a_AA1111', { estadoOperativo: 'fuera_servicio' }, tokAdminA),
        'admin set fuera_servicio keeping quota'
      );
      // Re-activar para probar intento de liberación fraudulenta en batch
      await seedDoc('vehiculos/emp_a_AA1111', {
        idEmpresa: 'emp_a',
        patente: 'AA1111',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
        tieneHistorialOperativo: true,
        cupoBloqueadoHasta: futureLock,
        ultimoMesOperado: '2026-12',
      });
      assertDeny(
        await commitBatch(
          [
            writeUpdate('vehiculos/emp_a_AA1111', { estadoOperativo: 'fuera_servicio' }),
            writeUpdate('empresas/emp_a', {
              camionesActivosCount: 1,
              quotaReleaseVehicleId: 'emp_a_AA1111',
            }),
          ],
          tokAdminA
        ),
        'block monthly-locked quota release'
      );
    });
    await check('44. [B3B] Candado 5: ADMIN A NO puede cambiar patente/tipoUnidad tras historial ni pasadas 24 h (SUPER_ADMIN sí)', async () => {
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { patente: 'XX9999' }, tokAdminA),
        'admin change plate after history'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { tipoUnidad: 'semirremolque' }, tokAdminA),
        'admin change tipoUnidad after history'
      );
      const oldCreated = new Date(Date.now() - 48 * 3600 * 1000);
      await seedDoc('vehiculos/emp_a_OLD024', {
        idEmpresa: 'emp_a',
        patente: 'OLD024',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'fuera_servicio',
        creadoEn: oldCreated,
      });
      assertDeny(
        await patchDoc('vehiculos/emp_a_OLD024', { patente: 'NEW024' }, tokAdminA),
        'admin change plate after 24h'
      );
      assertAllow(
        await patchDoc('vehiculos/emp_a_OLD024', { patente: 'NEW024' }, tokSuper),
        'super change plate override'
      );
    });
    await check('45. [B3B] Candado 4: ADMIN A NO puede revertir tieneHistorialOperativo ni borrar cupoBloqueadoHasta', async () => {
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { tieneHistorialOperativo: false }, tokAdminA),
        'admin revert history flag'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { cupoBloqueadoHasta: null }, tokAdminA),
        'admin clear monthly lock'
      );
    });
    await check('46. [B3B] Candado 1: NO se puede crear viaje ni jornada asignando semirremolque como unidad motriz', async () => {
      assertDeny(
        await createDoc(
          'viajes',
          'trip_rampla_hack',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            status: 'Programado',
            origenRegistro: 'web_despacho',
            value: 100000,
            vehicleId: 'RMPL01',
            vehicleDocId: 'emp_a_RMPL01',
          },
          tokAdminA
        ),
        'block web trip with trailer'
      );
      assertDeny(
        await createDoc(
          'jornadas',
          'jor_rampla_hack',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            patenteCamion: 'RMPL01',
            vehicleDocId: 'emp_a_RMPL01',
            status: 'Activa',
          },
          tokChoferA
        ),
        'block shift with trailer'
      );
    });
    await check('47. [B3B] Candado 3: NO se puede crear viaje web_despacho con patente fantasma no registrada', async () => {
      assertDeny(
        await createDoc(
          'viajes',
          'trip_ghost_web',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            status: 'Programado',
            origenRegistro: 'web_despacho',
            value: 120000,
            vehicleId: 'GHOST9',
          },
          tokAdminA
        ),
        'block ghost plate web dispatch'
      );
      assertAllow(
        await createDoc(
          'viajes',
          'trip_valid_web',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            status: 'Programado',
            origenRegistro: 'web_despacho',
            value: 120000,
            vehicleId: 'AA1111',
            vehicleDocId: 'emp_a_AA1111',
          },
          tokAdminA
        ),
        'allow registered motorized web dispatch'
      );
    });
    await check('48. [B3B] Candado 1: gastos de Peaje o Combustible tracción en rampla rechazados; AUXILIAR con equipo permitido', async () => {
      assertDeny(
        await createDoc(
          'gastos',
          'exp_toll_semi',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            type: 'Peaje',
            amount: 15000,
            vehicleId: 'emp_a_RMPL01',
          },
          tokChoferA
        ),
        'block toll on trailer'
      );
      assertDeny(
        await createDoc(
          'gastos',
          'exp_fuel_semi_noaux',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            type: 'Combustible',
            amount: 45000,
            litros: 40,
            vehicleId: 'emp_a_RMPL01',
            destinoCombustible: 'CAMION',
          },
          tokChoferA
        ),
        'block traction fuel on trailer'
      );
      await seedDoc('vehiculos/emp_a_RF0001', {
        idEmpresa: 'emp_a',
        patente: 'RF0001',
        tipoUnidad: 'semirremolque',
        estadoOperativo: 'disponible',
        tieneEquipoAuxiliar: true,
      });
      assertAllow(
        await createDoc(
          'gastos',
          'exp_fuel_reefer_aux',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            type: 'Combustible',
            amount: 45000,
            litros: 40,
            vehicleId: 'emp_a_RF0001',
            destinoCombustible: 'AUXILIAR',
          },
          tokChoferA
        ),
        'allow auxiliary fuel on reefer trailer'
      );
    });
    await check('49. [B3B] CHOFER puede estampar tieneHistorialOperativo=true y viajeActivoId, pero NO revertir ni pisar otro viaje activo', async () => {
      const nextLock = new Date(Date.now() + 25 * 24 * 3600 * 1000);
      assertAllow(
        await patchDoc(
          'vehiculos/emp_a_AA1111',
          {
            tieneHistorialOperativo: true,
            cupoBloqueadoHasta: nextLock,
            ultimoMesOperado: '2026-12',
            viajeActivoId: 'trip_a1',
          },
          tokChoferA
        ),
        'chofer stamp history and active trip'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { viajeActivoId: 'trip_hijack' }, tokChoferA),
        'chofer cannot overwrite active trip'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { tieneHistorialOperativo: false }, tokChoferA),
        'chofer cannot revert history'
      );
    });
    await check('50. [B3B] Alerta silenciosa ANTI_FRAUD_SIGNAL se escribe en auditoria y su lectura puntual queda solo para SUPER_ADMIN', async () => {
      assertAllow(
        await createDoc(
          'auditoria',
          'sig_af_1',
          {
            id: 'sig_af_1',
            idEmpresa: 'emp_a',
            idUsuario: 'admin_a',
            nombreUsuario: 'Admin Alpha',
            accion: 'ANTI_FRAUD_SIGNAL',
            coleccion: 'empresas',
            documentoId: 'emp_a',
            detalles: { signalType: 'MODOGPS_MOVING_OVER_QUOTA', severity: 'HIGH' },
          },
          tokAdminA
        ),
        'write ANTI_FRAUD_SIGNAL audit'
      );
      assertDeny(await getDoc('auditoria/sig_af_1', tokAdminA), 'admin cannot get ANTI_FRAUD_SIGNAL');
      assertAllow(await getDoc('auditoria/sig_af_1', tokSuper), 'super can get ANTI_FRAUD_SIGNAL');
    });
    await check('51. [B3B] Candado 2: CHOFER no puede pisar jornadaActivaId activa en vehiculos', async () => {
      assertAllow(
        await patchDoc('vehiculos/emp_a_AA1111', { jornadaActivaId: 'jor_1' }, tokChoferA),
        'chofer set jornadaActivaId'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_AA1111', { jornadaActivaId: 'jor_2' }, tokChoferA),
        'chofer cannot overwrite active shift'
      );
      assertAllow(
        await patchDoc('vehiculos/emp_a_AA1111', { jornadaActivaId: null, viajeActivoId: null }, tokChoferA),
        'chofer clear active shift & trip on close'
      );
    });
    await check('52. [B3B] ADMIN A puede registrar bajasTrimestreFechas en empresas/emp_a para señal (d)', async () => {
      assertAllow(
        await patchDoc(
          'empresas/emp_a',
          { bajasTrimestreFechas: ['2026-12-01T10:00:00.000Z', '2026-12-15T10:00:00.000Z'] },
          tokAdminA
        ),
        'admin update bajasTrimestreFechas'
      );
    });

    // ─── BLOQUE 3C: PUERTA CERRADA COMERCIAL + SUSCRIPCIÓN + CIERRE RED-TEAM (53..66) ───

    const tokNewUser = makeJwt('new_user_3c', 'nuevo@empresa.cl');
    const tokNewAdmin = makeJwt('new_admin_3c', 'admin_nuevo@pacifico.cl');
    const tokNewAdmin2 = makeJwt('new_admin_3c_2', 'admin2@pacifico.cl');
    const tokNewAdmin3 = makeJwt('new_admin_3c_3', 'admin3@pacifico.cl');
    const tokNewChofer = makeJwt('new_chofer_3c', 'chofer_nuevo@pacifico.cl');

    await check('53. [B3C] Puerta Cerrada: empresas.create bloqueado para público/ADMIN y permitido solo a SUPER_ADMIN con maxCamiones>=1 y contadores 0', async () => {
      assertDeny(
        await createDoc(
          'empresas',
          'emp_public_hack',
          {
            nombre: 'Empresa Hack',
            idAdmin: 'new_user_3c',
            creadaEn: '2026-12-24T00:00:00.000Z',
            activo: true,
            maxCamiones: 10,
            camionesActivosCount: 0,
            semirremolquesActivosCount: 0,
            choferesActivosCount: 0,
            adminsActivosCount: 0,
          },
          tokNewUser
        ),
        'public user cannot create empresa'
      );
      assertDeny(
        await createDoc(
          'empresas',
          'emp_admin_hack',
          {
            nombre: 'Empresa Admin Hack',
            idAdmin: 'admin_a',
            creadaEn: '2026-12-24T00:00:00.000Z',
            activo: true,
            maxCamiones: 1,
            camionesActivosCount: 0,
            semirremolquesActivosCount: 0,
            choferesActivosCount: 0,
            adminsActivosCount: 0,
          },
          tokAdminA
        ),
        'admin cannot create empresa'
      );
      assertDeny(
        await createDoc(
          'empresas',
          'emp_super_bad',
          {
            nombre: 'Sin Cupo',
            idAdmin: '',
            creadaEn: '2026-12-24T00:00:00.000Z',
            activo: true,
            maxCamiones: 0,
            camionesActivosCount: 0,
            semirremolquesActivosCount: 0,
            choferesActivosCount: 0,
            adminsActivosCount: 0,
          },
          tokSuper
        ),
        'super cannot create empresa with maxCamiones=0'
      );
      assertAllow(
        await createDoc(
          'empresas',
          'emp_pacifico',
          {
            nombre: 'Transportes Pacífico SpA',
            idAdmin: '',
            creadaEn: '2026-12-24T00:00:00.000Z',
            activo: true,
            maxCamiones: 2,
            maxAdmins: 2,
            camionesActivosCount: 0,
            semirremolquesActivosCount: 0,
            choferesActivosCount: 0,
            adminsActivosCount: 0,
            estadoSuscripcion: 'activa',
          },
          tokSuper
        ),
        'super creates emp_pacifico with Puerta Cerrada'
      );
    });

    await check('54. [B3C] Invitación ADMIN 1-uso exclusiva SUPER_ADMIN + canje atómico + tope maxAdmins', async () => {
      const futureExp = new Date(Date.now() + 48 * 3600 * 1000);
      assertDeny(
        await createDoc(
          'invitaciones',
          'BIT-ADMN-HACK-0001',
          {
            codigo: 'BIT-ADMN-HACK-0001',
            idEmpresa: 'emp_a',
            rol: 'ADMIN',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-24T00:00:00.000Z',
            expiresAt: futureExp,
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'ADMIN cannot issue ADMIN invitation'
      );
      assertAllow(
        await createDoc(
          'invitaciones',
          'BIT-ADMN-PACI-0001',
          {
            codigo: 'BIT-ADMN-PACI-0001',
            idEmpresa: 'emp_pacifico',
            rol: 'ADMIN',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-24T00:00:00.000Z',
            expiresAt: futureExp,
            creadoPor: 'super_1',
          },
          tokSuper
        ),
        'SUPER_ADMIN issues 1-use ADMIN invite'
      );
      assertAllow(
        await commitBatch(
          [
            writeSet('usuarios/new_admin_3c', {
              uid: 'new_admin_3c',
              idEmpresa: 'emp_pacifico',
              nombre: 'Admin Pacífico 1',
              email: 'admin_nuevo@pacifico.cl',
              rol: 'ADMIN',
              activo: true,
              estadoLaboral: 'activo',
              invitationId: 'BIT-ADMN-PACI-0001',
            }),
            writeUpdate('invitaciones/BIT-ADMN-PACI-0001', {
              usada: true,
              usadaPor: 'new_admin_3c',
              usadaEn: new Date().toISOString(),
            }),
            writeUpdate('empresas/emp_pacifico', { adminsActivosCount: 1 }),
          ],
          tokNewAdmin
        ),
        'new user redeems ADMIN invite atomically'
      );

      // 2° admin ok (2/2), 3° admin bloqueado por maxAdmins=2
      await createDoc(
        'invitaciones',
        'BIT-ADMN-PACI-0002',
        {
          codigo: 'BIT-ADMN-PACI-0002',
          idEmpresa: 'emp_pacifico',
          rol: 'ADMIN',
          usada: false,
          revocada: false,
          creadaEn: '2026-12-24T00:00:00.000Z',
          expiresAt: futureExp,
          creadoPor: 'super_1',
        },
        tokSuper
      );
      assertAllow(
        await commitBatch(
          [
            writeSet('usuarios/new_admin_3c_2', {
              uid: 'new_admin_3c_2',
              idEmpresa: 'emp_pacifico',
              nombre: 'Admin Pacífico 2',
              email: 'admin2@pacifico.cl',
              rol: 'ADMIN',
              activo: true,
              estadoLaboral: 'activo',
              invitationId: 'BIT-ADMN-PACI-0002',
            }),
            writeUpdate('invitaciones/BIT-ADMN-PACI-0002', {
              usada: true,
              usadaPor: 'new_admin_3c_2',
              usadaEn: new Date().toISOString(),
            }),
            writeUpdate('empresas/emp_pacifico', { adminsActivosCount: 2 }),
          ],
          tokNewAdmin2
        ),
        'second admin redeems up to maxAdmins=2'
      );

      await createDoc(
        'invitaciones',
        'BIT-ADMN-PACI-0003',
        {
          codigo: 'BIT-ADMN-PACI-0003',
          idEmpresa: 'emp_pacifico',
          rol: 'ADMIN',
          usada: false,
          revocada: false,
          creadaEn: '2026-12-24T00:00:00.000Z',
          expiresAt: futureExp,
          creadoPor: 'super_1',
        },
        tokSuper
      );
      assertDeny(
        await commitBatch(
          [
            writeSet('usuarios/new_admin_3c_3', {
              uid: 'new_admin_3c_3',
              idEmpresa: 'emp_pacifico',
              nombre: 'Admin Extra',
              email: 'admin3@pacifico.cl',
              rol: 'ADMIN',
              activo: true,
              estadoLaboral: 'activo',
              invitationId: 'BIT-ADMN-PACI-0003',
            }),
            writeUpdate('invitaciones/BIT-ADMN-PACI-0003', {
              usada: true,
              usadaPor: 'new_admin_3c_3',
              usadaEn: new Date().toISOString(),
            }),
            writeUpdate('empresas/emp_pacifico', { adminsActivosCount: 3 }),
          ],
          tokNewAdmin3
        ),
        'third admin blocked by maxAdmins=2'
      );
    });

    await check('55. [B3C] Control de suscripción editable solo por SUPER_ADMIN (ADMIN bloqueado en estadoSuscripcion, suscripcionVenceEn y maxAdmins)', async () => {
      assertDeny(
        await patchDoc('empresas/emp_pacifico', { estadoSuscripcion: 'activa', maxAdmins: 10 }, tokNewAdmin),
        'admin cannot edit subscription or maxAdmins'
      );
      assertAllow(
        await patchDoc(
          'empresas/emp_pacifico',
          { estadoSuscripcion: 'suspendida', suscripcionVenceEn: new Date(Date.now() + 86400000) },
          tokSuper
        ),
        'super can suspend subscription'
      );
    });

    await check('56. [B3C] Modo Solo Lectura en estadoSuscripcion=suspendida bloquea escrituras operativas y preserva lecturas', async () => {
      // Lectura preservada
      assertAllow(await getDoc('empresas/emp_pacifico', tokNewAdmin), 'read empresa allowed while suspended');
      // Escrituras bloqueadas en vehiculos, viajes, jornadas, gastos, invitaciones, usuarios
      assertDeny(
        await commitBatch(
          [
            writeSet('vehiculos/emp_pacifico_PA1111', {
              idEmpresa: 'emp_pacifico',
              patente: 'PA1111',
              tipoUnidad: 'tractocamion',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_pacifico', { camionesActivosCount: 1 }),
          ],
          tokNewAdmin
        ),
        'create vehicle blocked while suspended'
      );
      assertDeny(
        await createDoc(
          'invitaciones',
          'BIT-SUSP-0001-0001',
          {
            codigo: 'BIT-SUSP-0001-0001',
            idEmpresa: 'emp_pacifico',
            rol: 'CHOFER',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-24T00:00:00.000Z',
            expiresAt: new Date(Date.now() + 86400000),
            creadoPor: 'new_admin_3c',
          },
          tokNewAdmin
        ),
        'create invite blocked while suspended'
      );
      assertDeny(
        await createDoc(
          'viajes',
          'trip_susp_1',
          {
            idEmpresa: 'emp_pacifico',
            idChofer: 'new_admin_3c',
            origin: 'A',
            destination: 'B',
            value: 100000,
            status: 'Borrador',
          },
          tokNewAdmin
        ),
        'create trip blocked while suspended'
      );
      // Reactivar para pruebas siguientes
      assertAllow(
        await patchDoc(
          'empresas/emp_pacifico',
          { estadoSuscripcion: 'activa', suscripcionVenceEn: new Date(Date.now() + 30 * 86400000) },
          tokSuper
        ),
        'super reactivates emp_pacifico'
      );
    });

    await check('57. [B3C] Modo Solo Lectura por suscripcionVenceEn vencida (< request.time) bloquea escrituras y permite lecturas', async () => {
      await patchDoc(
        'empresas/emp_pacifico',
        { estadoSuscripcion: 'activa', suscripcionVenceEn: new Date(Date.now() - 3600 * 1000) },
        tokSuper
      );
      assertAllow(await getDoc('empresas/emp_pacifico', tokNewAdmin), 'read allowed when expired');
      assertDeny(
        await createDoc(
          'gastos',
          'gas_exp_1',
          {
            idEmpresa: 'emp_pacifico',
            idChofer: 'new_admin_3c',
            type: 'Varios',
            amount: 10000,
          },
          tokNewAdmin
        ),
        'create expense blocked when subscription expired'
      );
      await patchDoc(
        'empresas/emp_pacifico',
        { suscripcionVenceEn: new Date(Date.now() + 30 * 86400000) },
        tokSuper
      );
    });

    await check('58. [B3C] Inmutabilidad financiera en viajes.delete: ADMIN bloqueado en Liquidada/Facturada/Pagada, SUPER_ADMIN permitido', async () => {
      await seedDoc('viajes/trip_liq_del', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        vehicleId: 'AA1111',
        origin: 'Valpo',
        destination: 'Stgo',
        value: 300000,
        status: 'Liquidada',
        liquidacionId: 'LIQ-1',
      });
      await seedDoc('viajes/trip_pag_del', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        vehicleId: 'AA1111',
        origin: 'Valpo',
        destination: 'Stgo',
        value: 300000,
        status: 'Pagada',
        liquidacionId: 'LIQ-2',
      });
      assertDeny(await deleteDoc('viajes/trip_liq_del', tokAdminA), 'admin cannot delete Liquidada trip');
      assertDeny(await deleteDoc('viajes/trip_pag_del', tokAdminA), 'admin cannot delete Pagada trip');
      assertAllow(await deleteDoc('viajes/trip_liq_del', tokSuper), 'super can delete Liquidada trip');
    });

    await check('59. [B3C] Inmutabilidad financiera en viajes.update: ADMIN no puede alterar montos/unidad en Liquidada/Facturada ni editar Pagada', async () => {
      await seedDoc('viajes/trip_fact_upd', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        vehicleId: 'AA1111',
        origin: 'Valpo',
        destination: 'Stgo',
        value: 350000,
        tarifaFlete: 350000,
        status: 'Facturada',
        liquidacionId: 'LIQ-F1',
      });
      assertDeny(
        await patchDoc('viajes/trip_fact_upd', { value: 999999 }, tokAdminA),
        'admin cannot alter value on Facturada'
      );
      assertDeny(
        await patchDoc('viajes/trip_fact_upd', { vehicleId: 'BB2222' }, tokAdminA),
        'admin cannot alter vehicleId on Facturada'
      );
      assertDeny(
        await patchDoc('viajes/trip_fact_upd', { status: 'En Ruta' }, tokAdminA),
        'admin cannot freely revert Facturada to En Ruta'
      );
      assertDeny(
        await patchDoc('viajes/trip_pag_del', { status: 'Finalizado', liquidacionId: null }, tokAdminA),
        'admin cannot modify Pagada trip'
      );
      // Transición formal Facturada -> Finalizado con liquidacionId=null (reversa NC) permitida
      assertAllow(
        await patchDoc('viajes/trip_fact_upd', { status: 'Finalizado', liquidacionId: null }, tokAdminA),
        'admin formal NC reversal allowed'
      );
    });

    await check('60. [B3C] Blindaje maxChoferes y choferesActivosCount + usuarios.delete bloqueado para ADMIN', async () => {
      await patchDoc('empresas/emp_pacifico', { maxChoferes: 1, choferesActivosCount: 0 }, tokSuper);
      const futureExp = new Date(Date.now() + 48 * 3600 * 1000);
      assertAllow(
        await createDoc(
          'invitaciones',
          'BIT-CHOF-PACI-0001',
          {
            codigo: 'BIT-CHOF-PACI-0001',
            idEmpresa: 'emp_pacifico',
            rol: 'CHOFER',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-24T00:00:00.000Z',
            expiresAt: futureExp,
            creadoPor: 'new_admin_3c',
          },
          tokNewAdmin
        ),
        'admin issues CHOFER invite with Timestamp expiresAt'
      );
      assertAllow(
        await commitBatch(
          [
            writeSet('usuarios/new_chofer_3c', {
              uid: 'new_chofer_3c',
              idEmpresa: 'emp_pacifico',
              nombre: 'Chofer Pacífico 1',
              email: 'chofer_nuevo@pacifico.cl',
              rol: 'CHOFER',
              activo: true,
              estadoLaboral: 'activo',
              invitationId: 'BIT-CHOF-PACI-0001',
            }),
            writeUpdate('invitaciones/BIT-CHOF-PACI-0001', {
              usada: true,
              usadaPor: 'new_chofer_3c',
              usadaEn: new Date().toISOString(),
            }),
            writeUpdate('empresas/emp_pacifico', { choferesActivosCount: 1 }),
          ],
          tokNewChofer
        ),
        'chofer redeems invite incrementing choferesActivosCount=1'
      );
      // 2° chofer pasivo excede maxChoferes=1 -> DENY
      assertDeny(
        await commitBatch(
          [
            writeSet('usuarios/pasivo_pacifico_2', {
              uid: 'pasivo_pacifico_2',
              idEmpresa: 'emp_pacifico',
              nombre: 'Chofer Extra',
              email: 'extra@pacifico.cl',
              rol: 'CHOFER',
              activo: true,
              estadoLaboral: 'activo',
              modoOperacion: 'pasivo_web',
            }),
            writeUpdate('empresas/emp_pacifico', { choferesActivosCount: 2 }),
          ],
          tokNewAdmin
        ),
        'second driver blocked by maxChoferes=1'
      );
      // Borrado físico de usuario bloqueado para ADMIN; baja lógica con prueba permitida
      assertDeny(await deleteDoc('usuarios/new_chofer_3c', tokNewAdmin), 'admin cannot physically delete user');
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/new_chofer_3c', { activo: false, estadoLaboral: 'desvinculado' }),
            writeUpdate('empresas/emp_pacifico', {
              choferesActivosCount: 0,
              quotaReleaseChoferId: 'new_chofer_3c',
            }),
          ],
          tokNewAdmin
        ),
        'admin soft-deletes driver releasing choferesActivosCount'
      );
      assertAllow(await deleteDoc('usuarios/new_chofer_3c', tokSuper), 'super can physically delete user');
    });

    await check('61. [B3C] Expiración real de invitaciones: rechaza string ISO y Timestamp vencido', async () => {
      assertDeny(
        await createDoc(
          'invitaciones',
          'BIT-STRG-HACK-0001',
          {
            codigo: 'BIT-STRG-HACK-0001',
            idEmpresa: 'emp_pacifico',
            rol: 'CHOFER',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-24T00:00:00.000Z',
            expiresAt: '2099-01-01T00:00:00.000Z',
            creadoPor: 'new_admin_3c',
          },
          tokNewAdmin
        ),
        'ISO string expiresAt rejected on invite create'
      );
      await seedDoc('invitaciones/BIT-EXPD-0001-0001', {
        codigo: 'BIT-EXPD-0001-0001',
        idEmpresa: 'emp_pacifico',
        rol: 'CHOFER',
        usada: false,
        revocada: false,
        creadaEn: '2026-12-01T00:00:00.000Z',
        expiresAt: new Date(Date.now() - 3600 * 1000),
      });
      assertDeny(
        await getDoc('invitaciones/BIT-EXPD-0001-0001', tokNewUser),
        'expired Timestamp invite cannot be read by new user'
      );
    });

    await check('62. [B3C] Colección dedicada antifraud_signals: create permitido a tenant, get/list bloqueados a ADMIN, exclusivos de SUPER_ADMIN', async () => {
      assertAllow(
        await createDoc(
          'antifraud_signals',
          'sig_ded_1',
          {
            id: 'sig_ded_1',
            idEmpresa: 'emp_a',
            accion: 'ANTI_FRAUD_SIGNAL',
            signalType: 'EXCESSIVE_DAILY_KM',
            severity: 'HIGH',
            coleccion: 'viajes',
            documentoId: 'trip_a1',
            actorUid: 'chofer_a',
            actorNombre: 'Cabina',
          },
          tokChoferA
        ),
        'tenant user writes structured signal to antifraud_signals'
      );
      assertDeny(await getDoc('antifraud_signals/sig_ded_1', tokAdminA), 'admin cannot get antifraud_signals');
      assertDeny(await listCol('antifraud_signals', 'emp_a', tokAdminA), 'admin cannot list antifraud_signals');
      assertDeny(await getDoc('antifraud_signals/sig_ded_1', tokChoferA), 'chofer cannot get antifraud_signals');
      assertAllow(await getDoc('antifraud_signals/sig_ded_1', tokSuper), 'super can get antifraud_signals');
      assertAllow(await listCol('antifraud_signals', 'emp_a', tokSuper), 'super can list antifraud_signals');
    });

    await check('63. [B3C] Anti-manipulación de reloj en cupoBloqueadoHasta (< request.time bloqueado para ADMIN y CHOFER)', async () => {
      const pastTs = new Date(Date.now() - 24 * 3600 * 1000);
      const futureTs = new Date(Date.now() + 15 * 24 * 3600 * 1000);
      await seedDoc('vehiculos/emp_a_CLCK01', {
        idEmpresa: 'emp_a',
        patente: 'CLCK01',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
      });
      assertDeny(
        await patchDoc('vehiculos/emp_a_CLCK01', { cupoBloqueadoHasta: pastTs }, tokAdminA),
        'admin cannot stamp past cupoBloqueadoHasta'
      );
      assertDeny(
        await patchDoc('vehiculos/emp_a_CLCK01', { cupoBloqueadoHasta: pastTs }, tokChoferA),
        'chofer cannot stamp past cupoBloqueadoHasta'
      );
      assertAllow(
        await patchDoc('vehiculos/emp_a_CLCK01', { cupoBloqueadoHasta: futureTs }, tokChoferA),
        'chofer can stamp future cupoBloqueadoHasta >= request.time'
      );
    });

    await check('64. [B3C] CxC movimientos_cuenta_corriente valida liquidacionId del mismo tenant', async () => {
      await seedDoc('liquidaciones/LIQ-A-3C', { idEmpresa: 'emp_a', estado: 'facturada' });
      await seedDoc('liquidaciones/LIQ-B-3C', { idEmpresa: 'emp_b', estado: 'facturada' });
      assertAllow(
        await createDoc(
          'movimientos_cuenta_corriente',
          'mov_liq_ok',
          {
            idEmpresa: 'emp_a',
            clienteId: 'cli_a',
            clienteNombre: 'Mandante A',
            tipoMovimiento: 'FACTURA_EMITIDA',
            folioDte: '5501',
            liquidacionId: 'LIQ-A-3C',
            montoNeto: 100000,
            montoIva: 19000,
            montoTotal: 119000,
            periodoContable: '2026-12',
            estadoDocumento: 'PENDIENTE',
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'valid same-tenant liquidacionId allowed'
      );
      assertDeny(
        await createDoc(
          'movimientos_cuenta_corriente',
          'mov_liq_cross',
          {
            idEmpresa: 'emp_a',
            clienteId: 'cli_a',
            clienteNombre: 'Mandante A',
            tipoMovimiento: 'FACTURA_EMITIDA',
            folioDte: '5502',
            liquidacionId: 'LIQ-B-3C',
            montoNeto: 100000,
            montoIva: 19000,
            montoTotal: 119000,
            periodoContable: '2026-12',
            estadoDocumento: 'PENDIENTE',
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'cross-tenant liquidacionId denied'
      );
    });

    // ─── 65–70: Bloque 1A (HEIRLOG Console SaaS + soporte cross-tenant SUPER_ADMIN) ───
    await check('65. [1A] saas_planes exclusivo SUPER_ADMIN (ADMIN y CHOFER bloqueados en read/write)', async () => {
      assertDeny(
        await createDoc('saas_planes', 'plan_admin', { nombre: 'Plan Hack', maxCamiones: 10 }, tokAdminA),
        'admin cannot create saas_planes'
      );
      assertDeny(
        await createDoc('saas_planes', 'plan_chofer', { nombre: 'Plan Chofer', maxCamiones: 2 }, tokChoferA),
        'chofer cannot create saas_planes'
      );
      assertAllow(
        await createDoc('saas_planes', 'plan_flota', {
          nombre: 'Plan Flota',
          codigo: 'FLOTA',
          moneda: 'UF',
          maxCamiones: 5,
          precioMensual: 1.5,
          activo: true,
        }, tokSuper),
        'super can create saas_planes'
      );
      assertDeny(await getDoc('saas_planes/plan_flota', tokAdminA), 'admin cannot get saas_planes');
      assertDeny(await getDoc('saas_planes/plan_flota', tokChoferA), 'chofer cannot get saas_planes');
      assertAllow(await getDoc('saas_planes/plan_flota', tokSuper), 'super can get saas_planes');
      assertAllow(
        await patchDoc('saas_planes/plan_flota', { precioMensual: 1.8 }, tokSuper),
        'super can update saas_planes'
      );
      assertDeny(await deleteDoc('saas_planes/plan_flota', tokAdminA), 'admin cannot delete saas_planes');
    });

    await check('66. [1A] saas_pagos exclusivo SUPER_ADMIN (ADMIN y CHOFER bloqueados en read/write)', async () => {
      assertDeny(
        await createDoc('saas_pagos', 'pago_admin', {
          idEmpresa: 'emp_a',
          periodo: '2026-12',
          monto: 60000,
          estado: 'pagado',
        }, tokAdminA),
        'admin cannot create saas_pagos'
      );
      assertAllow(
        await createDoc('saas_pagos', 'pago_1', {
          idEmpresa: 'emp_b',
          empresaNombre: 'Empresa B',
          periodo: '2026-12',
          monto: 65000,
          estado: 'pagado',
          metodoPago: 'TRANSFERENCIA',
          referencia: 'OP-99123',
        }, tokSuper),
        'super can create saas_pagos'
      );
      assertDeny(await getDoc('saas_pagos/pago_1', tokAdminA), 'admin cannot get saas_pagos');
      assertDeny(await getDoc('saas_pagos/pago_1', tokChoferA), 'chofer cannot get saas_pagos');
      assertAllow(await getDoc('saas_pagos/pago_1', tokSuper), 'super can get saas_pagos');
      assertAllow(await listCol('saas_pagos', 'emp_b', tokSuper), 'super can list saas_pagos');
    });

    await check('67. [1A] saas_tickets exclusivo SUPER_ADMIN (ADMIN y CHOFER bloqueados en read/write)', async () => {
      assertDeny(
        await createDoc('saas_tickets', 'tk_admin', {
          idEmpresa: 'emp_a',
          tipo: 'CUPO',
          titulo: 'Intento admin',
        }, tokAdminA),
        'admin cannot create saas_tickets'
      );
      assertAllow(
        await createDoc('saas_tickets', 'tk_1', {
          idEmpresa: 'emp_b',
          empresaNombre: 'Empresa B',
          tipo: 'LIBERACION_CUPO',
          titulo: 'Liberar patente vendida',
          detalle: 'Siniestro total acreditado',
          estado: 'resuelto',
          prioridad: 'alta',
          creadoPor: 'super_1',
        }, tokSuper),
        'super can create saas_tickets'
      );
      assertDeny(await getDoc('saas_tickets/tk_1', tokAdminA), 'admin cannot get saas_tickets');
      assertDeny(await getDoc('saas_tickets/tk_1', tokChoferA), 'chofer cannot get saas_tickets');
      assertAllow(await getDoc('saas_tickets/tk_1', tokSuper), 'super can get saas_tickets');
    });

    await check('68. [1A] SUPER_ADMIN puede listar, leer y corregir vehículos cross-tenant (ADMIN A sigue aislado)', async () => {
      await seedDoc('vehiculos/emp_b_SUP999', {
        idEmpresa: 'emp_b',
        patente: 'SUP999',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
        tieneHistorialOperativo: true,
      });
      assertDeny(await getDoc('vehiculos/emp_b_SUP999', tokAdminA), 'admin A cannot get emp_b vehicle');
      assertAllow(await getDoc('vehiculos/emp_b_SUP999', tokSuper), 'super can get emp_b vehicle');
      assertAllow(await listCol('vehiculos', 'emp_b', tokSuper), 'super can list emp_b vehicles');
      assertAllow(
        await patchDoc('vehiculos/emp_b_SUP999', { patente: 'SUP888' }, tokSuper),
        'super can fix locked plate on emp_b'
      );
    });

    await check('69. [1A] SUPER_ADMIN puede auditar acciones cross-tenant; ADMIN A bloqueado en emp_b', async () => {
      assertDeny(
        await createDoc('auditoria', 'aud_cross_admin', {
          idEmpresa: 'emp_b',
          accion: 'INTENTO_CROSS',
          coleccion: 'empresas',
          documentoId: 'emp_b',
        }, tokAdminA),
        'admin A cannot write auditoria for emp_b'
      );
      assertAllow(
        await createDoc('auditoria', 'aud_cross_super', {
          idEmpresa: 'emp_b',
          accion: 'LIBERACION_MANUAL_CUPO_MENSUAL',
          coleccion: 'vehiculos',
          documentoId: 'emp_b_SUP999',
          idUsuario: 'super_1',
          nombreUsuario: 'SUPER_ADMIN',
        }, tokSuper),
        'super can write auditoria for emp_b'
      );
    });

    await check('70. [1A] Alta atómica en 1 paso desde HEIRLOG Console (empresa + config + invitación ADMIN + auditoría)', async () => {
      const futureIso = new Date(Date.now() + 72 * 3600 * 1000);
      const txRes = await commitBatch(
        [
          writeSet('empresas/emp_console_1', {
            nombre: 'Transportes Console SpA',
            idAdmin: '',
            creadaEn: new Date().toISOString(),
            activo: true,
            maxCamiones: 5,
            camionesActivosCount: 0,
            maxSemirremolques: 15,
            semirremolquesActivosCount: 0,
            maxChoferes: 11,
            choferesActivosCount: 0,
            maxAdmins: 2,
            adminsActivosCount: 0,
            estadoSuscripcion: 'activa',
          }),
          writeSet('configuraciones_empresa/emp_console_1', {
            idEmpresa: 'emp_console_1',
            emisorRazonSocial: 'Transportes Console SpA',
          }),
          writeSet('invitaciones/BIT-CONS-1111-2222', {
            codigo: 'BIT-CONS-1111-2222',
            idEmpresa: 'emp_console_1',
            rol: 'ADMIN',
            usada: false,
            revocada: false,
            creadaEn: new Date().toISOString(),
            expiresAt: futureIso,
            creadoPor: 'super_1',
          }),
          writeSet('auditoria/aud_prov_console_1', {
            id: 'aud_prov_console_1',
            idEmpresa: 'emp_console_1',
            idUsuario: 'super_1',
            nombreUsuario: 'SUPER_ADMIN',
            accion: 'PROVISION_TENANT_SAAS',
            coleccion: 'empresas',
            documentoId: 'emp_console_1',
          }),
        ],
        tokSuper
      );
      assertAllow(txRes, 'super admin atomic 1-step provisioning from console');
    });

    // ─── 71–74: Gate 0C-2 (requireStrict = true + Sin fecha + cero 1000-expr warnings) ───
    await check('71. [0C-2] requireStrict=true en viajes APK: rechaza VEH-*/patente fantasma y acepta unidad canónica activa', async () => {
      await seedDoc('vehiculos/emp_a_TRCK71', {
        idEmpresa: 'emp_a',
        patente: 'TRCK71',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
      });
      assertDeny(
        await createDoc(
          'viajes',
          'viaje_apk_ghost',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            origenRegistro: 'manual_app',
            status: 'En Ruta',
            vehicleId: 'GHST99',
            value: 0,
          },
          tokChoferA
        ),
        'APK trip with unregistered ghost plate must be denied under requireStrict=true'
      );
      assertDeny(
        await createDoc(
          'viajes',
          'viaje_apk_legacy_veh',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            origenRegistro: 'manual_app',
            status: 'En Ruta',
            vehicleDocId: 'VEH-9999999999',
            vehicleId: 'OLD999',
            value: 0,
          },
          tokChoferA
        ),
        'APK trip with missing legacy VEH-* docId must be denied under requireStrict=true'
      );
      assertAllow(
        await createDoc(
          'viajes',
          'viaje_apk_ok_71',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            origenRegistro: 'manual_app',
            status: 'En Ruta',
            vehicleDocId: 'emp_a_TRCK71',
            vehicleId: 'TRCK71',
            value: 0,
          },
          tokChoferA
        ),
        'APK trip with canonical active vehicleDocId must be allowed'
      );
    });

    await check('72. [0C-2] requireStrict=true en jornadas: rechaza patente fantasma/VEH-* y acepta unidad canónica activa', async () => {
      assertDeny(
        await createDoc(
          'jornadas',
          'jor_ghost_72',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            patenteCamion: 'GHST99',
            status: 'En Curso',
          },
          tokChoferA
        ),
        'jornada with unregistered plate must be denied under requireStrict=true'
      );
      assertDeny(
        await createDoc(
          'jornadas',
          'jor_legacy_veh_72',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            patenteCamion: 'OLD999',
            vehicleDocId: 'VEH-9999999999',
            status: 'En Curso',
          },
          tokChoferA
        ),
        'jornada with non-existent VEH-* docId must be denied under requireStrict=true'
      );
      assertAllow(
        await createDoc(
          'jornadas',
          'jor_ok_72',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            patenteCamion: 'TRCK71',
            vehicleDocId: 'emp_a_TRCK71',
            status: 'En Curso',
          },
          tokChoferA
        ),
        'jornada with canonical active vehicleDocId must be allowed'
      );
    });

    await check('73. [0C-2] Tenant Activa con suscripcionVenceEn null ("Sin fecha") opera sin bloqueo en todos los módulos', async () => {
      await seedDoc('empresas/emp_sinfecha', {
        nombre: 'Flota Sin Fecha SpA',
        idAdmin: 'admin_sf',
        creadaEn: '2026-01-01T00:00:00.000Z',
        activo: true,
        estadoSuscripcion: 'activa',
        suscripcionVenceEn: null,
        maxCamiones: 3,
        camionesActivosCount: 1,
        semirremolquesActivosCount: 0,
        choferesActivosCount: 1,
        adminsActivosCount: 1,
      });
      await seedDoc('usuarios/admin_sf', {
        uid: 'admin_sf',
        nombre: 'Admin Sin Fecha',
        email: 'admin@sinfecha.cl',
        rol: 'ADMIN',
        idEmpresa: 'emp_sinfecha',
        activo: true,
      });
      await seedDoc('usuarios/chofer_sf', {
        uid: 'chofer_sf',
        nombre: 'Chofer Sin Fecha',
        email: 'chofer@sinfecha.cl',
        rol: 'CHOFER',
        idEmpresa: 'emp_sinfecha',
        activo: true,
        estadoLaboral: 'activo',
      });
      await seedDoc('vehiculos/emp_sinfecha_SF1122', {
        idEmpresa: 'emp_sinfecha',
        patente: 'SF1122',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'disponible',
      });
      const tokAdminSf = makeJwt('admin_sf', 'admin@sinfecha.cl');
      const tokChoferSf = makeJwt('chofer_sf', 'chofer@sinfecha.cl');

      assertAllow(
        await createDoc(
          'jornadas',
          'jor_sf_1',
          {
            idEmpresa: 'emp_sinfecha',
            idChofer: 'chofer_sf',
            patenteCamion: 'SF1122',
            vehicleDocId: 'emp_sinfecha_SF1122',
            status: 'En Curso',
          },
          tokChoferSf
        ),
        'jornada allowed for activa tenant with suscripcionVenceEn=null'
      );
      assertAllow(
        await createDoc(
          'viajes',
          'viaje_sf_1',
          {
            idEmpresa: 'emp_sinfecha',
            idChofer: 'chofer_sf',
            origenRegistro: 'web_despacho',
            status: 'En Ruta',
            vehicleDocId: 'emp_sinfecha_SF1122',
            vehicleId: 'SF1122',
            value: 150000,
          },
          tokAdminSf
        ),
        'viaje allowed for activa tenant with suscripcionVenceEn=null'
      );
      assertAllow(
        await createDoc(
          'gastos',
          'gasto_sf_1',
          {
            idEmpresa: 'emp_sinfecha',
            idChofer: 'chofer_sf',
            vehicleId: 'SF1122',
            type: 'Peaje',
            amount: 12500,
          },
          tokChoferSf
        ),
        'gasto allowed for activa tenant with suscripcionVenceEn=null'
      );
      assertAllow(
        await patchDoc('usuarios/chofer_sf', { fcmToken: 'tok_sf_123' }, tokChoferSf),
        'self update allowed for activa tenant with suscripcionVenceEn=null'
      );
    });

    await check('74. [Higiene 0C-2] ADMIN no puede leer (get), revocar (update), escalar ni borrar invitaciones ADMIN emitidas por SUPER_ADMIN', async () => {
      const futureExp = new Date(Date.now() + 48 * 3600 * 1000);
      assertAllow(
        await createDoc(
          'invitaciones',
          'BIT-ADMN-PROT-0001',
          {
            codigo: 'BIT-ADMN-PROT-0001',
            idEmpresa: 'emp_a',
            rol: 'ADMIN',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-25T00:00:00.000Z',
            expiresAt: futureExp,
            creadoPor: 'super_1',
          },
          tokSuper
        ),
        'SUPER_ADMIN creates ADMIN invitation for emp_a'
      );

      // ADMIN de emp_a NO puede leer por get, revocar por update ni eliminar una invitación ADMIN
      assertDeny(
        await getDoc('invitaciones/BIT-ADMN-PROT-0001', tokAdminA),
        'ADMIN cannot get ADMIN invitation of own company'
      );
      assertDeny(
        await patchDoc('invitaciones/BIT-ADMN-PROT-0001', { revocada: true, usada: true }, tokAdminA),
        'ADMIN cannot revoke ADMIN invitation of own company'
      );
      assertDeny(
        await deleteDoc('invitaciones/BIT-ADMN-PROT-0001', tokAdminA),
        'ADMIN cannot delete ADMIN invitation of own company'
      );

      // ADMIN sí opera normalmente sobre invitaciones CHOFER (crear, leer, revocar), pero no puede escalar rol a ADMIN
      assertAllow(
        await createDoc(
          'invitaciones',
          'BIT-CHOF-PROT-0001',
          {
            codigo: 'BIT-CHOF-PROT-0001',
            idEmpresa: 'emp_a',
            rol: 'CHOFER',
            usada: false,
            revocada: false,
            creadaEn: '2026-12-25T00:00:00.000Z',
            expiresAt: futureExp,
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'ADMIN creates CHOFER invitation'
      );
      assertAllow(
        await getDoc('invitaciones/BIT-CHOF-PROT-0001', tokAdminA),
        'ADMIN reads own CHOFER invitation'
      );
      assertDeny(
        await patchDoc('invitaciones/BIT-CHOF-PROT-0001', { rol: 'ADMIN' }, tokAdminA),
        'ADMIN cannot escalate CHOFER invitation to ADMIN'
      );
      assertAllow(
        await patchDoc('invitaciones/BIT-CHOF-PROT-0001', { revocada: true, usada: true }, tokAdminA),
        'ADMIN revokes own CHOFER invitation'
      );
      assertAllow(
        await listCol('invitaciones', 'emp_a', tokAdminA),
        'ADMIN list by idEmpresa sigue operando sin índice compuesto nuevo'
      );

      // SUPER_ADMIN mantiene control total sobre invitaciones ADMIN
      assertAllow(
        await getDoc('invitaciones/BIT-ADMN-PROT-0001', tokSuper),
        'SUPER_ADMIN reads ADMIN invitation'
      );
      assertAllow(
        await patchDoc('invitaciones/BIT-ADMN-PROT-0001', { revocada: true, usada: true }, tokSuper),
        'SUPER_ADMIN revokes ADMIN invitation'
      );

      // Gasto móvil con vehicleId=patente + vehicleDocId=canónico admitido por reglas
      assertAllow(
        await createDoc(
          'gastos',
          'gasto_higiene_vdoc_1',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            vehicleId: 'AA1122',
            vehicleDocId: 'emp_a_AA1122',
            type: 'Peaje',
            amount: 8500,
          },
          tokChoferA
        ),
        'CHOFER creates gasto with vehicleId=patente and vehicleDocId=canonical'
      );
    });

    // ─── 75–80: Bloque 4F (Perfil Dual Seguro: ADMIN / SUPER_ADMIN Operativo como Conductor) ───
    await seedDoc('empresas/emp_4f', {
      nombre: 'Transportes Dual 4F SpA',
      idAdmin: 'admin_4f_1',
      creadaEn: '2026-01-01T00:00:00.000Z',
      activo: true,
      estadoSuscripcion: 'activa',
      maxCamiones: 2,
      camionesActivosCount: 1,
      maxChoferes: 2,
      choferesActivosCount: 1,
      maxAdmins: 2,
      adminsActivosCount: 2,
    });
    await seedDoc('usuarios/super_4f', {
      uid: 'super_4f',
      nombre: 'Super 4F',
      email: 'super4f@heirlog.cl',
      rol: 'SUPER_ADMIN',
      isSuperAdmin: true,
      idEmpresa: 'emp_4f',
      activo: true,
      estadoLaboral: 'activo',
      esConductorActivo: false,
    });
    await seedDoc('usuarios/admin_4f_1', {
      uid: 'admin_4f_1',
      nombre: 'Admin Dual 1',
      email: 'admin1@4f.cl',
      rol: 'ADMIN',
      idEmpresa: 'emp_4f',
      activo: true,
      estadoLaboral: 'activo',
      esConductorActivo: false,
    });
    await seedDoc('usuarios/admin_4f_2', {
      uid: 'admin_4f_2',
      nombre: 'Admin Dual 2',
      email: 'admin2@4f.cl',
      rol: 'ADMIN',
      idEmpresa: 'emp_4f',
      activo: true,
      estadoLaboral: 'activo',
      esConductorActivo: false,
    });
    await seedDoc('usuarios/chofer_4f', {
      uid: 'chofer_4f',
      nombre: 'Chofer 4F',
      email: 'chofer@4f.cl',
      rol: 'CHOFER',
      idEmpresa: 'emp_4f',
      activo: true,
      estadoLaboral: 'activo',
    });
    const tokSuper4f = makeJwt('super_4f', 'super4f@heirlog.cl');
    const tokAdmin4f1 = makeJwt('admin_4f_1', 'admin1@4f.cl');
    const tokChofer4f = makeJwt('chofer_4f', 'chofer@4f.cl');

    await check('75. [4F] Activación/desactivación atómica de esConductorActivo actualiza choferesActivosCount sin alterar rol/activo', async () => {
      // Sin incrementar choferesActivosCount -> DENY
      assertDeny(
        await patchDoc('usuarios/admin_4f_1', { esConductorActivo: true }, tokAdmin4f1),
        'enabling esConductorActivo without incrementing choferesActivosCount must fail'
      );

      // Activación atómica 1 -> 2 -> ALLOW
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_1', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 2,
              quotaReleaseChoferId: null,
            }),
          ],
          tokAdmin4f1
        ),
        'atomic activation of ADMIN esConductorActivo with choferesActivosCount 1->2'
      );

      // Desactivación atómica 2 -> 1 con quotaReleaseChoferId -> ALLOW (cuenta ADMIN sigue activa)
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_1', { esConductorActivo: false }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 1,
              quotaReleaseChoferId: 'admin_4f_1',
            }),
          ],
          tokAdmin4f1
        ),
        'atomic deactivation of ADMIN esConductorActivo with choferesActivosCount 2->1'
      );

      // Intentar volver a decrementar choferesActivosCount sin transición real -> DENY
      assertDeny(
        await patchDoc(
          'empresas/emp_4f',
          { choferesActivosCount: 0, quotaReleaseChoferId: 'admin_4f_1' },
          tokAdmin4f1
        ),
        'decrementing choferesActivosCount without active->inactive transition must fail'
      );
    });

    await check('76. [4F] Cupo lleno (maxChoferes) bloquea activación de esConductorActivo tanto a ADMIN como a SUPER_ADMIN', async () => {
      // Ocupar el último cupo (1 -> 2) con admin_4f_1
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_1', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 2,
              quotaReleaseChoferId: null,
            }),
          ],
          tokAdmin4f1
        ),
        'fill last driver slot 1->2 with admin_4f_1'
      );

      // Segundo ADMIN bloqueado al exceder maxChoferes=2 (2 -> 3)
      assertDeny(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_2', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 3,
              quotaReleaseChoferId: null,
            }),
          ],
          tokAdmin4f1
        ),
        'ADMIN cannot activate second dual driver when maxChoferes is full'
      );

      // Incluso SUPER_ADMIN bloqueado al intentar activar esConductorActivo con cupo lleno (2 -> 3)
      assertDeny(
        await commitBatch(
          [
            writeUpdate('usuarios/super_4f', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 3,
              quotaReleaseChoferId: null,
            }),
          ],
          tokSuper4f
        ),
        'SUPER_ADMIN cannot bypass maxChoferes when activating esConductorActivo'
      );

      // Liberar cupo de admin_4f_1 (2 -> 1) y validar que SUPER_ADMIN sí puede habilitarse y deshabilitarse dentro de cupo
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_1', { esConductorActivo: false }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 1,
              quotaReleaseChoferId: 'admin_4f_1',
            }),
          ],
          tokAdmin4f1
        ),
        'release admin_4f_1 slot 2->1'
      );
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/super_4f', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 2,
              quotaReleaseChoferId: null,
            }),
          ],
          tokSuper4f
        ),
        'SUPER_ADMIN activates own esConductorActivo within quota 1->2'
      );
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/super_4f', { esConductorActivo: false }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 1,
              quotaReleaseChoferId: 'super_4f',
            }),
          ],
          tokSuper4f
        ),
        'SUPER_ADMIN deactivates own esConductorActivo releasing slot 2->1'
      );
    });

    await check('77. [4F] Baja lógica de ADMIN dual exige apagar esConductorActivo y permite liberar ambos contadores en 1 batch', async () => {
      // Habilitar admin_4f_2 como conductor (choferesActivosCount 1 -> 2)
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_2', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', {
              choferesActivosCount: 2,
              quotaReleaseChoferId: null,
            }),
          ],
          tokAdmin4f1
        ),
        'enable admin_4f_2 as dual driver'
      );

      // Intentar desactivar cuenta ADMIN dejando esConductorActivo=true -> DENY
      assertDeny(
        await patchDoc(
          'usuarios/admin_4f_2',
          { activo: false, estadoLaboral: 'desvinculado' },
          tokAdmin4f1
        ),
        'deactivating dual ADMIN while leaving esConductorActivo=true must fail'
      );

      // Baja atómica liberando adminsActivosCount (2->1) y choferesActivosCount (2->1) en el mismo batch -> ALLOW
      assertAllow(
        await commitBatch(
          [
            writeUpdate('usuarios/admin_4f_2', {
              activo: false,
              estadoLaboral: 'desvinculado',
              esConductorActivo: false,
            }),
            writeUpdate('empresas/emp_4f', {
              adminsActivosCount: 1,
              quotaReleaseAdminId: 'admin_4f_2',
              choferesActivosCount: 1,
              quotaReleaseChoferId: 'admin_4f_2',
            }),
          ],
          tokAdmin4f1
        ),
        'atomic deactivation of dual ADMIN releasing both admin and chofer counters'
      );
    });

    await check('78. [4F] CHOFER bloqueado de tocar esConductorActivo, escalar rol/isSuperAdmin o modificar otros usuarios', async () => {
      assertDeny(
        await patchDoc('usuarios/chofer_4f', { esConductorActivo: true }, tokChofer4f),
        'CHOFER cannot write esConductorActivo on own doc'
      );
      assertDeny(
        await patchDoc('usuarios/chofer_4f', { rol: 'ADMIN' }, tokChofer4f),
        'CHOFER cannot escalate own rol to ADMIN'
      );
      assertDeny(
        await patchDoc('usuarios/chofer_4f', { isSuperAdmin: true }, tokChofer4f),
        'CHOFER cannot set isSuperAdmin=true'
      );
      assertDeny(
        await patchDoc('usuarios/admin_4f_1', { esConductorActivo: true }, tokChofer4f),
        'CHOFER cannot modify ADMIN doc'
      );
      // ADMIN tampoco puede marcar esConductorActivo=true sobre un usuario de rol CHOFER
      assertDeny(
        await patchDoc('usuarios/chofer_4f', { esConductorActivo: true }, tokAdmin4f1),
        'ADMIN cannot set esConductorActivo=true on a CHOFER doc'
      );
    });

    await check('79. [4F] ADMIN bloqueado de modificar, habilitar o desactivar el perfil de un SUPER_ADMIN del mismo tenant', async () => {
      assertDeny(
        await commitBatch(
          [
            writeUpdate('usuarios/super_4f', { esConductorActivo: true }),
            writeUpdate('empresas/emp_4f', { choferesActivosCount: 2 }),
          ],
          tokAdmin4f1
        ),
        'ADMIN cannot enable esConductorActivo on SUPER_ADMIN'
      );
      assertDeny(
        await patchDoc('usuarios/super_4f', { nombre: 'Super Editado Por Admin' }, tokAdmin4f1),
        'ADMIN cannot edit SUPER_ADMIN operational fields'
      );
      assertDeny(
        await patchDoc('usuarios/super_4f', { activo: false, estadoLaboral: 'desvinculado' }, tokAdmin4f1),
        'ADMIN cannot deactivate SUPER_ADMIN'
      );
      assertDeny(
        await patchDoc('usuarios/super_4f', { rol: 'CHOFER' }, tokAdmin4f1),
        'ADMIN cannot downgrade SUPER_ADMIN role'
      );
    });

    await check('80. [4F] Alta de usuario con esConductorActivo=true desde cliente bloqueada (validUsuarioCreateBase)', async () => {
      assertDeny(
        await commitBatch(
          [
            writeSet('usuarios/pasivo_4f_hack', {
              uid: 'pasivo_4f_hack',
              idEmpresa: 'emp_4f',
              nombre: 'Chofer Hack',
              email: 'hack@4f.cl',
              rol: 'CHOFER',
              activo: true,
              estadoLaboral: 'activo',
              esConductorActivo: true,
            }),
            writeUpdate('empresas/emp_4f', { choferesActivosCount: 2 }),
          ],
          tokAdmin4f1
        ),
        'creating user with esConductorActivo=true must be denied'
      );
    });

    // ─── 81–85: Bloque 2A (RegistrarPagoModal + Reserva R2 + 0 compiler warnings) ───
    await check('81. [2A] viaticos ampliado (<= 32 keys): ADMIN registra pago estructurado + campos R2 y bloquea valores inválidos', async () => {
      await seedDoc('viaticos/viat_2a_1', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        fechaInicio: '2026-12-01T00:00:00.000Z',
        fechaFin: '2026-12-05T00:00:00.000Z',
        estado: 'pendiente',
        creadoEn: '2026-12-06T00:00:00.000Z',
        montoTotal: 45000,
        diasPagados: 5,
        tripIds: ['t1', 't2'],
      });
      // Método de pago inválido -> DENY
      assertDeny(
        await patchDoc('viaticos/viat_2a_1', { estado: 'pagado', estadoPago: 'PAGADO', metodoPago: 'CRYPTO' }, tokAdminA),
        'invalid metodoPago must be denied on viaticos'
      );
      // comprobanteSizeKb > 2048 -> DENY
      assertDeny(
        await patchDoc('viaticos/viat_2a_1', { estado: 'pagado', estadoPago: 'PAGADO', comprobanteSizeKb: 4096 }, tokAdminA),
        'oversized comprobanteSizeKb must be denied on viaticos'
      );
      // Pago completo 2A + reserva R2 (21+ keys > viejo tope 20) -> ALLOW
      assertAllow(
        await patchDoc(
          'viaticos/viat_2a_1',
          {
            estado: 'pagado',
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'TRANSFERENCIA',
            bancoOrigen: 'BCI',
            numeroOperacion: 'OP-998877',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            observacionPago: 'Transferencia nómina semana 1',
            comprobanteKey: 'emp_a/pagos/viat_2a_1.webp',
            comprobanteMime: 'image/webp',
            comprobanteSizeKb: 95,
            comprobanteSubidoAt: new Date(),
          },
          tokAdminA
        ),
        'ADMIN pays viatico with full 2A payment block + R2 fields (>20 keys)'
      );
    });

    await check('82. [2A] CHOFER bloqueado de forjar estadoPago/pagadoPor/numeroOperacion/comprobanteKey al crear viaticos o gastos', async () => {
      assertDeny(
        await createDoc(
          'viaticos',
          'viat_2a_chofer_forge',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            fechaInicio: '2026-12-10T00:00:00.000Z',
            fechaFin: '2026-12-11T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-12T00:00:00.000Z',
            estadoPago: 'PAGADO',
            numeroOperacion: 'FAKE-123',
          },
          tokChoferA
        ),
        'CHOFER cannot forge estadoPago=PAGADO on viaticos.create'
      );
      assertDeny(
        await createDoc(
          'viaticos',
          'viat_2a_chofer_r2',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            fechaInicio: '2026-12-10T00:00:00.000Z',
            fechaFin: '2026-12-11T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-12T00:00:00.000Z',
            comprobanteKey: 'emp_a/fake.jpg',
          },
          tokChoferA
        ),
        'CHOFER cannot inject comprobanteKey on viaticos.create'
      );
      assertDeny(
        await createDoc(
          'gastos',
          'gasto_2a_chofer_forge',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            vehicleId: 'TRCK71',
            vehicleDocId: 'emp_a_TRCK71',
            type: 'Peaje',
            amount: 5000,
            estadoPago: 'PAGADO',
            pagadoPor: 'chofer_a',
          },
          tokChoferA
        ),
        'CHOFER cannot forge admin payment fields on gastos.create'
      );
    });

    await check('83. [2A] gastos ampliado (<= 48 keys): ADMIN registra pago de gasto/remuneración con bloque 2A + R2 preservando vehicleDocId', async () => {
      await seedDoc('gastos/gasto_2a_1', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        idJornada: 'jor_1',
        vehicleId: 'TRCK71',
        vehicleDocId: 'emp_a_TRCK71',
        type: 'Mantenimiento / Taller',
        amount: 185000,
        date: '2026-12-15T10:00:00.000Z',
        description: 'Cambio de filtros',
        status: 'Pendiente',
      });
      assertAllow(
        await patchDoc(
          'gastos/gasto_2a_1',
          {
            status: 'Pagado',
            vehicleId: 'TRCK71',
            vehicleDocId: 'emp_a_TRCK71',
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'TRANSFERENCIA',
            bancoOrigen: 'Banco Santander',
            numeroOperacion: 'ST-445566',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            observacionPago: 'Factura taller 4521',
            comprobanteKey: 'emp_a/pagos/gasto_2a_1.pdf',
            comprobanteMime: 'application/pdf',
            comprobanteSizeKb: 310,
          },
          tokAdminA
        ),
        'ADMIN marks gasto paid with 2A payment block + R2 fields'
      );
      // Remuneración 'Sueldo' (SIN_DOC) creada y pagada desde Web por ADMIN -> ALLOW
      assertAllow(
        await createDoc(
          'gastos',
          'REM-emp_a_2026-12_chofer_a',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            idJornada: '',
            type: 'Sueldo',
            amount: 920000,
            date: '2026-12-28T00:00:00.000Z',
            description: 'Remuneración 2026-12 · Chofer Alpha',
            status: 'Pagado',
            isExento: true,
            tipoDocumento: 'SIN_DOC',
            creadoDesdeWeb: true,
            creadoPorAdminUid: 'admin_a',
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'TRANSFERENCIA',
            bancoOrigen: 'Banco de Chile',
            numeroOperacion: 'REM-202612-01',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
          },
          tokAdminA
        ),
        'ADMIN records paid payroll Sueldo egress in gastos with 2A block'
      );
    });

    await check('84. [2A] liquidaciones ampliado (<= 45 keys): ADMIN marca pagada con bloque 2A y mantiene inmutabilidad posterior', async () => {
      await seedDoc('liquidaciones/LIQ-2A-1', {
        idEmpresa: 'emp_a',
        numeroLiquidacion: 'LIQ-2026-099',
        montoTotal: 500000,
        montoNeto: 500000,
        montoIva: 95000,
        montoBruto: 595000,
        viajesCount: 2,
        estado: 'facturada',
        nroFactura: '7788',
        tripIds: ['t1', 't2'],
      });
      assertAllow(
        await patchDoc(
          'liquidaciones/LIQ-2A-1',
          {
            estado: 'pagada',
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'TRANSFERENCIA',
            bancoOrigen: 'BancoEstado',
            numeroOperacion: 'LIQ-OP-8811',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            observacionPago: 'Abono mandante verificado',
            comprobanteKey: 'emp_a/pagos/LIQ-2A-1.pdf',
            comprobanteMime: 'application/pdf',
            comprobanteSizeKb: 220,
          },
          tokAdminA
        ),
        'ADMIN marks facturada liquidacion paid with 2A block'
      );
      // Tras quedar pagada, sigue inmutable -> DENY
      assertDeny(
        await patchDoc('liquidaciones/LIQ-2A-1', { observacionPago: 'Cambio post pago' }, tokAdminA),
        'paid liquidacion remains immutable after 2A payment'
      );
    });

    await check('85. [2A] effectiveMaxSemirremolques/effectiveMaxChoferes sin límite (-1) permiten altas sin regresión', async () => {
      await seedDoc('empresas/emp_unlim', {
        nombre: 'Empresa Sin Limite',
        idAdmin: 'admin_unlim',
        creadaEn: '2026-01-01T00:00:00.000Z',
        activo: true,
        estadoSuscripcion: 'activa',
        maxCamiones: null,
        maxSemirremolques: null,
        maxChoferes: null,
        semirremolquesActivosCount: 0,
        choferesActivosCount: 0,
      });
      await seedDoc('usuarios/admin_unlim', {
        uid: 'admin_unlim',
        nombre: 'Admin Unlim',
        email: 'unlim@emp.cl',
        rol: 'ADMIN',
        idEmpresa: 'emp_unlim',
        activo: true,
      });
      const tokAdminUnlim = makeJwt('admin_unlim', 'unlim@emp.cl');
      assertAllow(
        await commitBatch(
          [
            writeSet('vehiculos/emp_unlim_RM1122', {
              idEmpresa: 'emp_unlim',
              patente: 'RM1122',
              tipoUnidad: 'semirremolque',
              estadoOperativo: 'disponible',
            }),
            writeUpdate('empresas/emp_unlim', { semirremolquesActivosCount: 1 }),
          ],
          tokAdminUnlim
        ),
        'unlimited tenant (-1 sentinel) allows semirremolque create cleanly'
      );
    });

    // ─── 86–90: Bloque 2B (Viáticos Automáticos Doble Candado + Doble Conformidad Efectivo VE-AAAA-NNNN) ───
    await check('86. [2B] modalidadViatico: exclusivo ADMIN/SUPER_ADMIN, CHOFER bloqueado y ADMIN bloqueado sobre SUPER_ADMIN', async () => {
      await seedDoc('usuarios/chofer_2b_mod', {
        uid: 'chofer_2b_mod',
        nombre: 'Chofer 2B Mod',
        email: 'c2bmod@a.cl',
        rol: 'CHOFER',
        idEmpresa: 'emp_a',
        activo: true,
        modalidadViatico: 'MANUAL',
      });
      const tokChofer2bMod = makeJwt('chofer_2b_mod', 'c2bmod@a.cl');

      assertDeny(
        await patchDoc('usuarios/chofer_2b_mod', { modalidadViatico: 'QUINCENAL' }, tokChofer2bMod),
        'CHOFER cannot self-update modalidadViatico'
      );
      assertDeny(
        await patchDoc('usuarios/chofer_2b_mod', { modalidadViaticoPendiente: 'MENSUAL' }, tokChofer2bMod),
        'CHOFER cannot self-update modalidadViaticoPendiente'
      );
      assertAllow(
        await patchDoc(
          'usuarios/chofer_2b_mod',
          {
            modalidadViatico: 'MANUAL',
            modalidadViaticoPendiente: 'QUINCENAL',
            modalidadVigenteDesde: new Date(Date.now() + 7 * 86400 * 1000),
          },
          tokAdminA
        ),
        'ADMIN schedules QUINCENAL modality on tenant CHOFER'
      );
      assertDeny(
        await patchDoc(
          'usuarios/chofer_2b_mod',
          { modalidadViatico: 'BIMESTRAL_INVALIDA' },
          tokAdminA
        ),
        'invalid modalidadViatico enum rejected'
      );
      assertDeny(
        await patchDoc('usuarios/super_1', { modalidadViatico: 'SEMANAL' }, tokAdminA),
        'ADMIN cannot alter SUPER_ADMIN modalidadViatico'
      );
    });

    await check('87. [2B] Doble Candado viaticos: bloquea creación manual y borrado de auto_* bajo modalidad automática (directa y programada)', async () => {
      await seedDoc('usuarios/chofer_2b_auto', {
        uid: 'chofer_2b_auto',
        nombre: 'Chofer Auto 2B',
        email: 'c2bauto@a.cl',
        rol: 'CHOFER',
        idEmpresa: 'emp_a',
        activo: true,
        modalidadViatico: 'QUINCENAL',
      });
      const tokAuto = makeJwt('chofer_2b_auto', 'c2bauto@a.cl');

      assertDeny(
        await createDoc(
          'viaticos',
          'VIAT-MANUAL-BLOCKED-1',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_2b_auto',
            fechaInicio: '2026-12-01T00:00:00.000Z',
            fechaFin: '2026-12-05T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-06T00:00:00.000Z',
            montoTotal: 35000,
          },
          tokAuto
        ),
        'QUINCENAL driver blocked (403) from creating manual VIAT-*'
      );
      assertDeny(
        await createDoc(
          'viaticos',
          'auto_emp_a_chofer_a_20261116_20261130',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_2b_auto',
            fechaInicio: '2026-11-16T00:00:00.000Z',
            fechaFin: '2026-11-30T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-01T00:00:00.000Z',
            montoTotal: 65000,
          },
          tokAuto
        ),
        'auto_* docId with another uid prefix denied'
      );
      assertAllow(
        await createDoc(
          'viaticos',
          'auto_emp_a_chofer_2b_auto_20261116_20261130',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_2b_auto',
            fechaInicio: '2026-11-16T00:00:00.000Z',
            fechaFin: '2026-11-30T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-01T00:00:00.000Z',
            montoTotal: 65000,
          },
          tokAuto
        ),
        'QUINCENAL driver allowed to consolidate own deterministic auto_* viatico'
      );
      assertDeny(
        await deleteDoc('viaticos/auto_emp_a_chofer_2b_auto_20261116_20261130', tokAuto),
        'CHOFER cannot delete own auto_* consolidated viatico'
      );

      // Modalidad programada cuya fecha modalidadVigenteDesde ya venció -> activa Doble Candado automáticamente
      await seedDoc('usuarios/chofer_2b_sched', {
        uid: 'chofer_2b_sched',
        nombre: 'Chofer Sched 2B',
        email: 'c2bsched@a.cl',
        rol: 'CHOFER',
        idEmpresa: 'emp_a',
        activo: true,
        modalidadViatico: 'MANUAL',
        modalidadViaticoPendiente: 'MENSUAL',
        modalidadVigenteDesde: new Date(Date.now() - 86400 * 1000),
      });
      const tokSched = makeJwt('chofer_2b_sched', 'c2bsched@a.cl');
      assertDeny(
        await createDoc(
          'viaticos',
          'VIAT-MANUAL-SCHED-BLOCKED',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_2b_sched',
            fechaInicio: '2026-12-01T00:00:00.000Z',
            fechaFin: '2026-12-02T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-03T00:00:00.000Z',
          },
          tokSched
        ),
        'scheduled MENSUAL past modalidadVigenteDesde enforces Doble Candado (403)'
      );
    });

    await check('88. [2B] Emisión atómica VE-AAAA-NNNN en contadores y pago en EFECTIVO (CHOFER bloqueado de forjar folio/conformidad)', async () => {
      const getMissingOwn = await getDoc('contadores/vales_efectivo_emp_a_2026', tokAdminA);
      if (getMissingOwn.status !== 404) {
        throw new Error(
          `ADMIN get non-existent vales_efectivo counter should be allowed (404 NOT_FOUND, not 403), got ${getMissingOwn.status}`
        );
      }
      assertDeny(
        await getDoc('contadores/vales_efectivo_emp_b_2026', tokAdminA),
        'ADMIN cannot get cross-tenant vales_efectivo counter'
      );
      assertDeny(
        await getDoc('contadores/vales_efectivo_emp_a_2026', tokChoferA),
        'CHOFER cannot read vales_efectivo counter'
      );
      assertAllow(
        await createDoc(
          'contadores',
          'vales_efectivo_emp_a_2026',
          {
            idEmpresa: 'emp_a',
            tipo: 'vales_efectivo',
            anio: 2026,
            seq: 1,
          },
          tokAdminA
        ),
        'ADMIN initializes vales_efectivo_emp_a_2026 counter'
      );
      assertAllow(
        await patchDoc('contadores/vales_efectivo_emp_a_2026', { seq: 2 }, tokAdminA),
        'ADMIN increments vales_efectivo_emp_a_2026 counter'
      );
      assertDeny(
        await createDoc(
          'viaticos',
          'viat_2b_chofer_forge_ve',
          {
            idEmpresa: 'emp_a',
            idChofer: 'chofer_a',
            fechaInicio: '2026-12-08T00:00:00.000Z',
            fechaFin: '2026-12-09T00:00:00.000Z',
            estado: 'pendiente',
            creadoEn: '2026-12-10T00:00:00.000Z',
            folioEfectivo: 'VE-2026-9999',
            estadoConformidad: 'CONFIRMADO_APK',
          },
          tokChoferA
        ),
        'CHOFER cannot forge folioEfectivo or estadoConformidad on viaticos.create'
      );

      await seedDoc('viaticos/viat_2b_cash_1', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        fechaInicio: '2026-12-01T00:00:00.000Z',
        fechaFin: '2026-12-04T00:00:00.000Z',
        estado: 'pendiente',
        creadoEn: '2026-12-05T00:00:00.000Z',
        montoTotal: 40000,
      });
      assertAllow(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estado: 'pagado',
            montoTotal: 40000,
            fechaPago: new Date(),
            estadoPago: 'PAGADO',
            metodoPago: 'EFECTIVO',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            folioEfectivo: 'VE-2026-0001',
            estadoConformidad: 'ENTREGADO_POR_CONFIRMAR',
            hashVerificacion: 'A1B2C3D4E5F60708',
          },
          tokAdminA
        ),
        'ADMIN marks viatico paid in EFECTIVO with VE-2026-0001 and ENTREGADO_POR_CONFIRMAR'
      );
    });

    await check('89. [2B] Doble Conformidad APK: solo el beneficiario confirma (0 suplantación, 0 mutación de monto/folio, 0 reconfirmación)', async () => {
      await seedDoc('usuarios/chofer_2b_other', {
        uid: 'chofer_2b_other',
        nombre: 'Otro Chofer 2B',
        email: 'c2bother@a.cl',
        rol: 'CHOFER',
        idEmpresa: 'emp_a',
        activo: true,
      });
      const tokOther = makeJwt('chofer_2b_other', 'c2bother@a.cl');

      assertDeny(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_APK',
            confirmadoPor: 'chofer_2b_other',
            confirmadoAt: new Date(),
          },
          tokOther
        ),
        'other CHOFER cannot impersonate beneficiary to confirm cash voucher'
      );
      assertDeny(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_APK',
            confirmadoPor: 'chofer_a',
            confirmadoAt: new Date(),
            montoTotal: 999999,
          },
          tokChoferA
        ),
        'beneficiary cannot alter montoTotal while confirming cash voucher'
      );
      assertDeny(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            confirmadoPor: 'chofer_a',
            confirmadoAt: new Date(),
          },
          tokChoferA
        ),
        'beneficiary cannot self-set CONFIRMADO_FISICO'
      );
      assertAllow(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_APK',
            confirmadoPor: 'chofer_a',
            confirmadoAt: new Date(),
          },
          tokChoferA
        ),
        'exact beneficiary confirms cash voucher receipt in APK'
      );
      assertDeny(
        await patchDoc(
          'viaticos/viat_2b_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_APK',
            confirmadoPor: 'chofer_a',
            confirmadoAt: new Date(),
          },
          tokChoferA
        ),
        'already confirmed cash voucher cannot be re-confirmed by beneficiary'
      );
    });

    await check('90. [2B] Contingencia física CONFIRMADO_FISICO exige motivoContingencia >= 5 chars', async () => {
      await seedDoc('viaticos/viat_2b_cash_fisico', {
        idEmpresa: 'emp_a',
        idChofer: 'chofer_a',
        fechaInicio: '2026-12-06T00:00:00.000Z',
        fechaFin: '2026-12-07T00:00:00.000Z',
        estado: 'pagado',
        creadoEn: '2026-12-07T00:00:00.000Z',
        montoTotal: 25000,
        estadoPago: 'PAGADO',
        metodoPago: 'EFECTIVO',
        folioEfectivo: 'VE-2026-0002',
        estadoConformidad: 'ENTREGADO_POR_CONFIRMAR',
        hashVerificacion: '1122334455667788',
      });

      assertDeny(
        await patchDoc(
          'viaticos/viat_2b_cash_fisico',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            confirmadoPor: 'admin_a',
            confirmadoAt: new Date(),
            motivoContingencia: 'abc',
          },
          tokAdminA
        ),
        'ADMIN cannot set CONFIRMADO_FISICO with motivoContingencia < 5 chars'
      );
      assertAllow(
        await patchDoc(
          'viaticos/viat_2b_cash_fisico',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            confirmadoPor: 'admin_a',
            confirmadoAt: new Date(),
            motivoContingencia: 'Teléfono averiado — Vale físico firmado en oficina',
          },
          tokAdminA
        ),
        'ADMIN sets CONFIRMADO_FISICO with valid motivoContingencia >= 5 chars'
      );
    });

    // ─── 91–93: Bloque 2C (Cuentas por Pagar RCV_COMPRAS — aislamiento multi-tenant y bloqueo CHOFER) ───
    await check('91. [2C] cuentas_por_pagar: CHOFER bloqueado (read/write/delete) y aislamiento multi-tenant estricto', async () => {
      assertAllow(
        await createDoc(
          'cuentas_por_pagar',
          'cxp_emp_a_33_76123456K_1001',
          {
            idEmpresa: 'emp_a',
            origen: 'RCV_COMPRAS',
            tipoDte: 33,
            tipoCompra: 'Del Giro',
            rutEmisor: '76123456-K',
            razonSocialEmisor: 'COPEC S.A.',
            folio: '1001',
            fechaDocumento: '2026-12-05T00:00:00.000Z',
            periodoContable: '2026-12',
            categoria: 'COMBUSTIBLE',
            montoExento: 0,
            montoNeto: 100000,
            montoIvaRecuperable: 19000,
            montoIvaNoRecuperable: 0,
            otrosImpuestos: 0,
            montoTotal: 119000,
            estado: 'PENDIENTE',
            creadoPor: 'admin_a',
            creadoAt: new Date(),
          },
          tokAdminA
        ),
        'ADMIN A creates own tenant RCV_COMPRAS CxP doc'
      );
      assertDeny(
        await getDoc('cuentas_por_pagar/cxp_emp_a_33_76123456K_1001', tokChoferA),
        'CHOFER cannot get cuentas_por_pagar'
      );
      assertDeny(
        await listCol('cuentas_por_pagar', 'emp_a', tokChoferA),
        'CHOFER cannot list cuentas_por_pagar'
      );
      assertDeny(
        await createDoc(
          'cuentas_por_pagar',
          'cxp_chofer_hack',
          {
            idEmpresa: 'emp_a',
            origen: 'MANUAL',
            tipoDte: 99,
            rutEmisor: '76123456-K',
            razonSocialEmisor: 'Hack',
            folio: '999',
            periodoContable: '2026-12',
            montoNeto: 1000,
            montoIvaRecuperable: 0,
            montoTotal: 1000,
            estado: 'PENDIENTE',
            creadoPor: 'chofer_a',
          },
          tokChoferA
        ),
        'CHOFER cannot create cuentas_por_pagar'
      );
      await seedDoc('cuentas_por_pagar/cxp_emp_b_1', {
        idEmpresa: 'emp_b',
        origen: 'RCV_COMPRAS',
        tipoDte: 33,
        rutEmisor: '77999888-1',
        razonSocialEmisor: 'Proveedor B',
        folio: '500',
        periodoContable: '2026-12',
        montoNeto: 50000,
        montoIvaRecuperable: 9500,
        montoTotal: 59500,
        estado: 'PENDIENTE',
        creadoPor: 'admin_b',
      });
      assertDeny(
        await getDoc('cuentas_por_pagar/cxp_emp_b_1', tokAdminA),
        'ADMIN A cannot read emp_b cuentas_por_pagar'
      );
      assertDeny(
        await listCol('cuentas_por_pagar', 'emp_b', tokAdminA),
        'ADMIN A cannot list emp_b cuentas_por_pagar'
      );
      assertDeny(
        await deleteDoc('cuentas_por_pagar/cxp_emp_a_33_76123456K_1001', tokAdminA),
        'ADMIN A cannot hard-delete cuentas_por_pagar'
      );
      assertDeny(
        await deleteDoc('cuentas_por_pagar/cxp_emp_a_33_76123456K_1001', tokSuper),
        'SUPER_ADMIN cannot hard-delete cuentas_por_pagar'
      );
    });

    await check('92. [2C] cuentas_por_pagar: pago con bloque 2A/R2 + efectivo VE-AAAA-NNNN + inmutabilidad post-pago salvo contingencia física', async () => {
      assertAllow(
        await patchDoc(
          'cuentas_por_pagar/cxp_emp_a_33_76123456K_1001',
          {
            estado: 'PAGADO',
            updatedBy: 'admin_a',
            updatedAt: new Date(),
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'TRANSFERENCIA',
            bancoOrigen: 'Banco Santander',
            numeroOperacion: 'CXP-OP-202612',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            comprobanteKey: 'emp_a/cxp/1001.pdf',
            comprobanteMime: 'application/pdf',
            comprobanteSizeKb: 180,
          },
          tokAdminA
        ),
        'ADMIN A pays pending CxP with full 2A/R2 payment block'
      );
      assertDeny(
        await patchDoc(
          'cuentas_por_pagar/cxp_emp_a_33_76123456K_1001',
          { notas: 'Intento post pago' },
          tokAdminA
        ),
        'paid transfer CxP is immutable for ADMIN'
      );

      await seedDoc('cuentas_por_pagar/cxp_emp_a_cash_1', {
        idEmpresa: 'emp_a',
        origen: 'MANUAL',
        tipoDte: 99,
        rutEmisor: '76555444-2',
        razonSocialEmisor: 'Taller Sur',
        folio: 'OT-88',
        periodoContable: '2026-12',
        montoNeto: 80000,
        montoIvaRecuperable: 0,
        montoTotal: 80000,
        estado: 'PENDIENTE',
        creadoPor: 'admin_a',
      });
      assertAllow(
        await patchDoc(
          'cuentas_por_pagar/cxp_emp_a_cash_1',
          {
            estado: 'PAGADO',
            updatedBy: 'admin_a',
            updatedAt: new Date(),
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'EFECTIVO',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            folioEfectivo: 'VE-2026-0050',
            estadoConformidad: 'ENTREGADO_POR_CONFIRMAR',
            hashVerificacion: 'CAFEBABE12345678',
          },
          tokAdminA
        ),
        'ADMIN A pays CxP in EFECTIVO with VE-2026-0050'
      );
      assertDeny(
        await patchDoc(
          'cuentas_por_pagar/cxp_emp_a_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            confirmadoPor: 'admin_a',
            confirmadoAt: new Date(),
            motivoContingencia: 'ok',
          },
          tokAdminA
        ),
        'CxP CONFIRMADO_FISICO rejects motivoContingencia < 5 chars'
      );
      assertAllow(
        await patchDoc(
          'cuentas_por_pagar/cxp_emp_a_cash_1',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            confirmadoPor: 'admin_a',
            confirmadoAt: new Date(),
            motivoContingencia: 'Vale de caja firmado en taller presencialmente',
          },
          tokAdminA
        ),
        'CxP CONFIRMADO_FISICO allowed with valid motivoContingencia >= 5 chars'
      );
    });

    await check('93. [2C] cuentas_por_pagar: rechaza tipoDte inválido, montoTotal <= 0 y periodoContable malformado', async () => {
      assertDeny(
        await createDoc(
          'cuentas_por_pagar',
          'cxp_bad_dte',
          {
            idEmpresa: 'emp_a',
            origen: 'RCV_COMPRAS',
            tipoDte: 77,
            rutEmisor: '76123456-K',
            razonSocialEmisor: 'Bad DTE',
            folio: '1',
            periodoContable: '2026-12',
            montoNeto: 1000,
            montoIvaRecuperable: 190,
            montoTotal: 1190,
            estado: 'PENDIENTE',
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'invalid tipoDte rejected'
      );
      assertDeny(
        await createDoc(
          'cuentas_por_pagar',
          'cxp_zero_total',
          {
            idEmpresa: 'emp_a',
            origen: 'RCV_COMPRAS',
            tipoDte: 33,
            rutEmisor: '76123456-K',
            razonSocialEmisor: 'Zero Total',
            folio: '2',
            periodoContable: '2026-12',
            montoNeto: 0,
            montoIvaRecuperable: 0,
            montoTotal: 0,
            estado: 'PENDIENTE',
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'montoTotal <= 0 rejected'
      );
      assertDeny(
        await createDoc(
          'cuentas_por_pagar',
          'cxp_bad_period',
          {
            idEmpresa: 'emp_a',
            origen: 'RCV_COMPRAS',
            tipoDte: 33,
            rutEmisor: '76123456-K',
            razonSocialEmisor: 'Bad Period',
            folio: '3',
            periodoContable: '2026-13',
            montoNeto: 1000,
            montoIvaRecuperable: 190,
            montoTotal: 1190,
            estado: 'PENDIENTE',
            creadoPor: 'admin_a',
          },
          tokAdminA
        ),
        'malformed periodoContable rejected'
      );
    });

    // ─── 94–96: Bloque 2D (Mantenimiento 2.0: Hoja de Vida / OTs + planPreventivo) ───
    await check('94. [2D] mantenimientos: CHOFER bloqueado (read/write/delete) y aislamiento multi-tenant estricto', async () => {
      assertAllow(
        await createDoc(
          'mantenimientos',
          'ot_emp_a_1',
          {
            idEmpresa: 'emp_a',
            vehicleId: 'TRCK71',
            vehicleDocId: 'emp_a_TRCK71',
            esSemirremolque: false,
            tipoIntervencion: 'PREVENTIVA',
            estadoOt: 'PENDIENTE',
            modalidadTaller: 'EXTERNO',
            proveedorTaller: 'Taller Diesel Sur',
            componentesAtendidos: ['aceiteMotor', 'filtrosDiesel'],
            descripcion: 'Mantención 15.000 km aceite y filtros',
            repuestos: [{ nombre: 'Filtro aceite', cantidad: 1, costoUnitario: 35000, subtotal: 35000 }],
            costoManoObra: 80000,
            costoRepuestos: 35000,
            costoNeto: 96639,
            costoTotal: 115000,
            odometroRegistro: 250000,
            fechaIntervencion: '2026-12-18T00:00:00.000Z',
            creadoPor: 'admin_a',
            creadoAt: new Date(),
          },
          tokAdminA
        ),
        'ADMIN A creates PREVENTIVA work order in mantenimientos'
      );
      assertDeny(await getDoc('mantenimientos/ot_emp_a_1', tokChoferA), 'CHOFER cannot get mantenimientos');
      assertDeny(await listCol('mantenimientos', 'emp_a', tokChoferA), 'CHOFER cannot list mantenimientos');
      assertDeny(
        await createDoc(
          'mantenimientos',
          'ot_chofer_hack',
          {
            idEmpresa: 'emp_a',
            vehicleId: 'TRCK71',
            vehicleDocId: 'emp_a_TRCK71',
            tipoIntervencion: 'CORRECTIVA',
            estadoOt: 'PENDIENTE',
            descripcion: 'Hack chofer',
            costoTotal: 1000,
          },
          tokChoferA
        ),
        'CHOFER cannot create mantenimientos'
      );
      await seedDoc('mantenimientos/ot_emp_b_1', {
        idEmpresa: 'emp_b',
        vehicleId: 'BBBB11',
        vehicleDocId: 'emp_b_BBBB11',
        tipoIntervencion: 'CORRECTIVA',
        estadoOt: 'EN_TALLER',
        descripcion: 'Freno B',
        costoTotal: 50000,
      });
      assertDeny(await getDoc('mantenimientos/ot_emp_b_1', tokAdminA), 'ADMIN A cannot get emp_b mantenimientos');
      assertDeny(await listCol('mantenimientos', 'emp_b', tokAdminA), 'ADMIN A cannot list emp_b mantenimientos');
      assertDeny(await deleteDoc('mantenimientos/ot_emp_a_1', tokAdminA), 'ADMIN cannot hard-delete mantenimientos');
      assertDeny(await deleteDoc('mantenimientos/ot_emp_a_1', tokSuper), 'SUPER_ADMIN cannot hard-delete mantenimientos');
    });

    await check('95. [2D] mantenimientos: ciclo PENDIENTE -> EN_TALLER -> CERRADA, pago 2A/R2 + efectivo VE-AAAA-NNNN y rechazo de enums inválidos', async () => {
      assertAllow(
        await patchDoc(
          'mantenimientos/ot_emp_a_1',
          {
            estadoOt: 'EN_TALLER',
            updatedBy: 'admin_a',
            updatedAt: new Date(),
          },
          tokAdminA
        ),
        'ADMIN transitions OT to EN_TALLER'
      );
      assertAllow(
        await patchDoc(
          'mantenimientos/ot_emp_a_1',
          {
            estadoOt: 'CERRADA',
            fechaCierre: '2026-12-19T16:00:00.000Z',
            estadoPago: 'PAGADO',
            fechaPago: new Date(),
            metodoPago: 'EFECTIVO',
            pagadoPor: 'admin_a',
            pagadoAt: new Date(),
            folioEfectivo: 'VE-2026-0077',
            estadoConformidad: 'ENTREGADO_POR_CONFIRMAR',
            hashVerificacion: 'DEADBEEF00112233',
            comprobanteKey: 'emp_a/mant/ot_emp_a_1.pdf',
            comprobanteMime: 'application/pdf',
            comprobanteSizeKb: 240,
          },
          tokAdminA
        ),
        'ADMIN closes OT with 2A/R2 + EFECTIVO VE-2026-0077'
      );
      assertDeny(
        await patchDoc(
          'mantenimientos/ot_emp_a_1',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            motivoContingencia: 'no',
          },
          tokAdminA
        ),
        'OT CONFIRMADO_FISICO rejects motivoContingencia < 5 chars'
      );
      assertAllow(
        await patchDoc(
          'mantenimientos/ot_emp_a_1',
          {
            estadoConformidad: 'CONFIRMADO_FISICO',
            motivoContingencia: 'Vale físico firmado por jefe de taller',
          },
          tokAdminA
        ),
        'OT CONFIRMADO_FISICO allowed with valid motivoContingencia'
      );
      assertDeny(
        await patchDoc('mantenimientos/ot_emp_a_1', { estadoOt: 'INVALIDA' }, tokAdminA),
        'invalid estadoOt rejected'
      );
      assertDeny(
        await patchDoc('mantenimientos/ot_emp_a_1', { vehicleDocId: 'emp_a_OTRO99' }, tokAdminA),
        'mutating vehicleDocId on OT denied'
      );
    });

    await check('96. [2D] vehiculos.planPreventivo: ADMIN actualiza mapa resumen (<= 15 claves) y neumáticos; rechaza mapa > 15 claves y CHOFER bloqueado', async () => {
      assertAllow(
        await patchDoc(
          'vehiculos/emp_a_TRCK71',
          {
            planPreventivo: {
              aceiteMotor: { ultimoKm: 250000, intervaloKm: 15000, ultimaFecha: '2026-12-19T00:00:00.000Z', intervaloDias: 180 },
              filtrosDiesel: { ultimoKm: 250000, intervaloKm: 15000, ultimaFecha: '2026-12-19T00:00:00.000Z', intervaloDias: 180 },
              neumaticos: [{ posicion: 'E1-I', marcaMedida: 'Bridgestone 295/80R22.5', kmPostura: 240000, estadoCiclo: 'NUEVO', recauchajesCount: 0 }],
            },
          },
          tokAdminA
        ),
        'ADMIN updates vehiculos.planPreventivo map with counters + tires'
      );
      const bloatedPlan = {};
      for (let i = 1; i <= 16; i++) bloatedPlan[`k${i}`] = { ultimoKm: i };
      assertDeny(
        await patchDoc('vehiculos/emp_a_TRCK71', { planPreventivo: bloatedPlan }, tokAdminA),
        'planPreventivo with > 15 keys rejected'
      );
      assertDeny(
        await patchDoc(
          'vehiculos/emp_a_TRCK71',
          { planPreventivo: { aceiteMotor: { ultimoKm: 999999 } } },
          tokChoferA
        ),
        'CHOFER cannot modify vehiculos.planPreventivo'
      );
    });

    // ─── 97–99: Bloque 6A — Catálogos Empaquetados (`empresas/{idEmpresa}/meta/catalogos`) ───
    await check('97. [6A] meta/catalogos: ADMIN del tenant y SUPER_ADMIN leen/escriben; CHOFER 100% bloqueado (protege PII/tarifario)', async () => {
      const validBundle = {
        schemaVersion: 1,
        idEmpresa: 'emp_a',
        vehiculos: [{ id: 'emp_a_TRCK71', idEmpresa: 'emp_a', patente: 'TRCK71' }],
        usuarios: [{ id: 'chofer_a', uid: 'chofer_a', idEmpresa: 'emp_a', rol: 'CHOFER' }],
        clientes: [{ id: 'cli_a', idEmpresa: 'emp_a', razonSocial: 'Cliente A' }],
        clientesPacked: true,
        vehiculosCount: 1,
        usuariosCount: 1,
        clientesCount: 1,
      };
      assertDeny(
        await createDoc('empresas/emp_a/meta', 'catalogos', validBundle, tokChoferA),
        'CHOFER cannot write empresas/emp_a/meta/catalogos'
      );
      assertAllow(
        await createDoc('empresas/emp_a/meta', 'catalogos', validBundle, tokAdminA),
        'ADMIN A creates empresas/emp_a/meta/catalogos'
      );
      assertAllow(
        await getDoc('empresas/emp_a/meta/catalogos', tokAdminA),
        'ADMIN A reads empresas/emp_a/meta/catalogos'
      );
      assertAllow(
        await getDoc('empresas/emp_a/meta/catalogos', tokSuper),
        'SUPER_ADMIN reads empresas/emp_a/meta/catalogos'
      );
      assertDeny(
        await getDoc('empresas/emp_a/meta/catalogos', tokChoferA),
        'CHOFER cannot read empresas/emp_a/meta/catalogos (contains payroll/tariffs)'
      );
      assertDeny(
        await getDoc('empresas/emp_a/meta', tokAdminA),
        'list on empresas/emp_a/meta denied'
      );
      assertDeny(
        await deleteDoc('empresas/emp_a/meta/catalogos', tokAdminA),
        'ADMIN cannot delete meta/catalogos'
      );
      assertDeny(
        await deleteDoc('empresas/emp_a/meta/catalogos', tokSuper),
        'SUPER_ADMIN cannot delete meta/catalogos'
      );
    });

    await check('98. [6A] meta/catalogos: aislamiento multi-tenant estricto y rechazo de metaDoc arbitrario o esquema inválido', async () => {
      const validBundleA = {
        schemaVersion: 1,
        idEmpresa: 'emp_a',
        vehiculos: [],
        usuarios: [],
        clientes: [],
        clientesPacked: true,
      };
      assertDeny(
        await getDoc('empresas/emp_a/meta/catalogos', tokAdminB),
        'ADMIN B cannot read emp_a meta/catalogos'
      );
      assertDeny(
        await patchDoc('empresas/emp_a/meta/catalogos', { schemaVersion: 2 }, tokAdminB),
        'ADMIN B cannot update emp_a meta/catalogos'
      );
      assertDeny(
        await createDoc('empresas/emp_a/meta', 'otro_doc', validBundleA, tokAdminA),
        'arbitrary meta/{other} doc creation denied'
      );
      assertDeny(
        await createDoc(
          'empresas/emp_b/meta',
          'catalogos',
          { ...validBundleA, idEmpresa: 'emp_a' },
          tokAdminB
        ),
        'mismatched payload idEmpresa rejected in meta/catalogos'
      );
      assertDeny(
        await createDoc(
          'empresas/emp_b/meta',
          'catalogos',
          { schemaVersion: 0, idEmpresa: 'emp_b', vehiculos: [], usuarios: [], clientes: [] },
          tokAdminB
        ),
        'schemaVersion < 1 rejected in meta/catalogos'
      );
    });

    await check('99. [6A] meta/catalogos: tenant suspendido queda en modo solo lectura (ADMIN bloqueado en write, lectura permitida)', async () => {
      await seedDoc('empresas/emp_susp_6a', {
        nombre: 'Empresa Suspendida 6A',
        maxCamiones: 2,
        camionesActivosCount: 0,
        estadoSuscripcion: 'suspendida',
      });
      await seedDoc('usuarios/adm_susp_6a', {
        idEmpresa: 'emp_susp_6a',
        rol: 'ADMIN',
        activo: true,
        nombre: 'Admin Susp 6A',
      });
      await seedDoc('empresas/emp_susp_6a/meta/catalogos', {
        schemaVersion: 1,
        idEmpresa: 'emp_susp_6a',
        vehiculos: [],
        usuarios: [],
        clientes: [],
        clientesPacked: true,
      });
      const tokAdminSusp6a = makeJwt('adm_susp_6a', 'adm6a@susp.cl');
      assertAllow(
        await getDoc('empresas/emp_susp_6a/meta/catalogos', tokAdminSusp6a),
        'suspended tenant ADMIN can still read meta/catalogos (read-only mode)'
      );
      assertDeny(
        await patchDoc('empresas/emp_susp_6a/meta/catalogos', { schemaVersion: 2 }, tokAdminSusp6a),
        'suspended tenant ADMIN cannot write meta/catalogos'
      );
      assertAllow(
        await patchDoc(
          'empresas/emp_susp_6a/meta/catalogos',
          { schemaVersion: 2, idEmpresa: 'emp_susp_6a', vehiculos: [], usuarios: [], clientes: [] },
          tokSuper
        ),
        'SUPER_ADMIN can still maintain meta/catalogos on suspended tenant'
      );
    });

    // ─── 100–101: Reproducción y blindaje Conciliación Nómina BCI (movimientos_cuenta_corriente) ───
    await check('100. [BCI-FIX] WriteBatch BCI limpio (2 ABONO_BANCARIO tenant-scoped + 2 update FACTURA_EMITIDA) permitido para ADMIN y bloqueado para CHOFER/cross-tenant', async () => {
      await seedDoc('movimientos_cuenta_corriente/fac_bci_a_701', {
        idEmpresa: 'emp_a',
        clienteId: 'cli_medlog_spa',
        clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
        tipoMovimiento: 'FACTURA_EMITIDA',
        folioDte: '701',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        montoAbonado: 0,
        fechaDocumento: '2026-12-01T00:00:00.000',
        periodoContable: '2026-12',
        estadoDocumento: 'PENDIENTE',
        creadoPor: 'admin_a',
        creadoAt: '2026-12-01T00:00:00.000',
      });
      await seedDoc('movimientos_cuenta_corriente/fac_bci_a_702', {
        idEmpresa: 'emp_a',
        clienteId: 'cli_medlog_spa',
        clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
        tipoMovimiento: 'FACTURA_EMITIDA',
        folioDte: '702',
        montoNeto: 400000,
        montoIva: 76000,
        montoTotal: 476000,
        montoAbonado: 0,
        fechaDocumento: '2026-12-02T00:00:00.000',
        periodoContable: '2026-12',
        estadoDocumento: 'PENDIENTE',
        creadoPor: 'admin_a',
        creadoAt: '2026-12-02T00:00:00.000',
      });

      const abono701 = {
        idEmpresa: 'emp_a',
        clienteId: 'cli_medlog_spa',
        clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
        tipoMovimiento: 'ABONO_BANCARIO',
        folioDte: '701',
        folioReferencia: '701',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        montoAbonado: 595000,
        fechaDocumento: '2026-12-20T00:00:00.000',
        numeroOperacion: '407247068200',
        motivo: 'Abono Banco BCI (Transferencia Electrónica) · Op. 407247068200',
        periodoContable: '2026-12',
        estadoDocumento: 'PAGADA',
        creadoPor: 'admin_a',
        creadoAt: '2026-12-20T00:00:00.000',
      };
      const abono702 = {
        ...abono701,
        folioDte: '702',
        folioReferencia: '702',
        montoNeto: 400000,
        montoIva: 76000,
        montoTotal: 476000,
        montoAbonado: 476000,
      };
      const bciBatch = [
        writeSet('movimientos_cuenta_corriente/abono_emp_a_bci_407247068200_701', abono701),
        writeUpdate('movimientos_cuenta_corriente/fac_bci_a_701', {
          estadoDocumento: 'PAGADA',
          updatedBy: 'admin_a',
          updatedAt: '2026-12-26T14:00:00.000',
          montoAbonado: 595000,
        }),
        writeSet('movimientos_cuenta_corriente/abono_emp_a_bci_407247068200_702', abono702),
        writeUpdate('movimientos_cuenta_corriente/fac_bci_a_702', {
          estadoDocumento: 'PAGADA',
          updatedBy: 'admin_a',
          updatedAt: '2026-12-26T14:00:00.000',
          montoAbonado: 476000,
        }),
      ];

      assertDeny(await commitBatch(bciBatch, tokChoferA), 'CHOFER cannot apply BCI reconciliation batch');
      assertDeny(await commitBatch(bciBatch, tokAdminB), 'ADMIN B cannot apply emp_a BCI batch');
      assertAllow(await commitBatch(bciBatch, tokAdminA), 'ADMIN A can apply clean 2-invoice BCI batch');
    });

    await check('101. [BCI-FIX] Reproducción exacta: colisión de ID determinista (abono_bci_407247068200_701 ya existente en otro mandante) deniega batch.set por allow update, mientras query pre-flight y ID tenant-scoped aíslan correctamente', async () => {
      // Sembrar abono legacy creado previamente bajo otro mandante ("MEDLOG TRUCK") del mismo idEmpresa
      await seedDoc('movimientos_cuenta_corriente/abono_bci_407247068200_801', {
        idEmpresa: 'emp_a',
        clienteId: 'cli_medlog_old',
        clienteNombre: 'MEDLOG TRUCK',
        tipoMovimiento: 'ABONO_BANCARIO',
        folioDte: '801',
        folioReferencia: '801',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        montoAbonado: 595000,
        fechaDocumento: '2026-12-18T00:00:00.000',
        numeroOperacion: '407247068200',
        motivo: 'Abono Banco BCI (Transferencia Electrónica) · Op. 407247068200',
        periodoContable: '2026-12',
        estadoDocumento: 'PAGADA',
        creadoPor: 'admin_a',
        creadoAt: '2026-12-18T00:00:00.000',
      });
      await seedDoc('movimientos_cuenta_corriente/fac_bci_a_801_spa', {
        idEmpresa: 'emp_a',
        clienteId: 'cli_medlog_spa',
        clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
        tipoMovimiento: 'FACTURA_EMITIDA',
        folioDte: '801',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        montoAbonado: 0,
        fechaDocumento: '2026-12-01T00:00:00.000',
        periodoContable: '2026-12',
        estadoDocumento: 'PENDIENTE',
        creadoPor: 'admin_a',
        creadoAt: '2026-12-01T00:00:00.000',
      });

      // Reproducción exacta: batch.set sobre ID existente abono_bci_407247068200_801 con otro clienteId
      // -> Firestore evalúa allow update -> changed.hasOnly(...) RECHAZA con PERMISSION_DENIED
      assertDeny(
        await commitBatch(
          [
            writeSet('movimientos_cuenta_corriente/abono_bci_407247068200_801', {
              idEmpresa: 'emp_a',
              clienteId: 'cli_medlog_spa',
              clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
              tipoMovimiento: 'ABONO_BANCARIO',
              folioDte: '801',
              folioReferencia: '801',
              montoNeto: 500000,
              montoIva: 95000,
              montoTotal: 595000,
              montoAbonado: 595000,
              fechaDocumento: '2026-12-20T00:00:00.000',
              numeroOperacion: '407247068200',
              motivo: 'Abono Banco BCI (Transferencia Electrónica) · Op. 407247068200',
              periodoContable: '2026-12',
              estadoDocumento: 'PAGADA',
              creadoPor: 'admin_a',
              creadoAt: '2026-12-20T00:00:00.000',
            }),
            writeUpdate('movimientos_cuenta_corriente/fac_bci_a_801_spa', {
              estadoDocumento: 'PAGADA',
              updatedBy: 'admin_a',
              updatedAt: '2026-12-26T14:05:00.000',
              montoAbonado: 595000,
            }),
          ],
          tokAdminA
        ),
        'colliding batch.set on existing legacy abono_bci_407247068200_801 must be denied by allow update whitelist'
      );

      // Query pre-flight por igualdad (idEmpresa + numeroOperacion, 0 índices compuestos):
      // permitida para ADMIN A y bloqueada para ADMIN B
      const preflightQuery = (emp) => ({
        structuredQuery: {
          from: [{ collectionId: 'movimientos_cuenta_corriente' }],
          where: {
            compositeFilter: {
              op: 'AND',
              filters: [
                {
                  fieldFilter: {
                    field: { fieldPath: 'idEmpresa' },
                    op: 'EQUAL',
                    value: { stringValue: emp },
                  },
                },
                {
                  fieldFilter: {
                    field: { fieldPath: 'numeroOperacion' },
                    op: 'EQUAL',
                    value: { stringValue: '407247068200' },
                  },
                },
              ],
            },
          },
          limit: 50,
        },
      });

      assertAllow(
        await request(
          'POST',
          `/v1/projects/${PROJECT_ID}/databases/(default)/documents:runQuery`,
          { token: tokAdminA, body: preflightQuery('emp_a') }
        ),
        'ADMIN A can run equality-only preflight duplicate check by idEmpresa + numeroOperacion'
      );
      assertDeny(
        await request(
          'POST',
          `/v1/projects/${PROJECT_ID}/databases/(default)/documents:runQuery`,
          { token: tokAdminB, body: preflightQuery('emp_a') }
        ),
        'ADMIN B cannot run preflight duplicate check on emp_a'
      );

      // Multi-tenant: ADMIN B con ID tenant-scoped abono_emp_b_bci_407247068200_801 NO colisiona con emp_a
      await seedDoc('movimientos_cuenta_corriente/fac_bci_b_801', {
        idEmpresa: 'emp_b',
        clienteId: 'cli_b_1',
        clienteNombre: 'Cliente B',
        tipoMovimiento: 'FACTURA_EMITIDA',
        folioDte: '801',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        montoAbonado: 0,
        fechaDocumento: '2026-12-01T00:00:00.000',
        periodoContable: '2026-12',
        estadoDocumento: 'PENDIENTE',
        creadoPor: 'admin_b',
        creadoAt: '2026-12-01T00:00:00.000',
      });
      assertAllow(
        await commitBatch(
          [
            writeSet('movimientos_cuenta_corriente/abono_emp_b_bci_407247068200_801', {
              idEmpresa: 'emp_b',
              clienteId: 'cli_b_1',
              clienteNombre: 'Cliente B',
              tipoMovimiento: 'ABONO_BANCARIO',
              folioDte: '801',
              folioReferencia: '801',
              montoNeto: 500000,
              montoIva: 95000,
              montoTotal: 595000,
              montoAbonado: 595000,
              fechaDocumento: '2026-12-20T00:00:00.000',
              numeroOperacion: '407247068200',
              motivo: 'Abono Banco BCI · Op. 407247068200',
              periodoContable: '2026-12',
              estadoDocumento: 'PAGADA',
              creadoPor: 'admin_b',
              creadoAt: '2026-12-20T00:00:00.000',
            }),
            writeUpdate('movimientos_cuenta_corriente/fac_bci_b_801', {
              estadoDocumento: 'PAGADA',
              updatedBy: 'admin_b',
              updatedAt: '2026-12-26T14:06:00.000',
              montoAbonado: 595000,
            }),
          ],
          tokAdminB
        ),
        'ADMIN B succeeds without colliding with emp_a using tenant-scoped abono ID'
      );
    });

    await check('102. [0C-2 / 4F / 2A / 2B / 2C / 2D / 6A / BCI] Cero compiler warnings y presupuesto <= 1.000 expresiones en firestore.rules', async () => {
      if (compilerIssues.length > 0) {
        const formatted = compilerIssues
          .map((i) => `L${i.sourcePosition?.line ?? '?'}: ${i.description || JSON.stringify(i)}`)
          .join(' | ');
        throw new Error(`firestore.rules compiló con ${compilerIssues.length} warning(s): ${formatted}`);
      }
      if (/maximum of 1000 expressions/i.test(stderrBuf)) {
        throw new Error(
          `Se alcanzó el tope de 1.000 expresiones en escenarios: [${exprLimitScenarios.join(' ; ')}]`
        );
      }
    });

    const passed = results.filter((r) => r.ok).length;
    const failed = results.filter((r) => !r.ok).length;
    console.log(`\nResultado Emulator Suite: ${passed}/${results.length} PASS, ${failed} FAIL`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  } catch (err) {
    process.exitCode = 1;
    throw err;
  } finally {
    proc.kill();
    if (stderrBuf && process.exitCode) {
      const lines = stderrBuf.split(/\r?\n/).filter((l) => /Exception|Error|error|Caused by|L\d+:|INVALID|expression|limit/i.test(l));
      console.error('--- Emulator error lines ---\n' + lines.slice(0, 35).join('\n'));
    }
  }
}

runSuite().catch((err) => {
  console.error('Fatal error running rules suite:', err);
  process.exit(1);
});
