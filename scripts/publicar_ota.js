const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const os = require('os');
const https = require('https');
const { execSync } = require('child_process');

const APP_BRAND = 'HEIRLOG TMS';
const PACKAGE_ID = 'cl.heirlog.tms';
const REPO = 'criszz92/bitacora-tms';
const PROJECT_ID = 'bitacora-tms';
const REPO_ROOT = path.resolve(__dirname, '..');
const PUBSPEC_PATH = path.join(REPO_ROOT, 'pubspec.yaml');
const KEY_PROPERTIES_PATH = path.join(REPO_ROOT, 'android', 'key.properties');
const DEBUG_INFO_DIR = 'build/debug-info';
const APK_PATH = path.join(REPO_ROOT, 'build', 'app', 'outputs', 'flutter-apk', 'app-release.apk');
const FIREBASE_CONFIG_PATH = path.join(os.homedir(), '.config', 'configstore', 'firebase-tools.json');

const ALLOWED_OTA_HOSTS = new Set([
  'firebasestorage.googleapis.com',
  'storage.googleapis.com',
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com'
]);

const ALLOWED_GITHUB_PREFIXES = [
  '/criszz92/bitacora-tms/releases/',
  '/criszz92/heirlog-tms/releases/'
];

const ALLOWED_BUCKET_PREFIXES = [
  'bitacora-tms.',
  'heirlog-tms.'
];

function isAllowedOtaUrl(urlStr) {
  let parsed;
  try {
    parsed = new URL(String(urlStr || '').trim());
  } catch (_) {
    return false;
  }

  if (parsed.protocol !== 'https:') return false;
  if (parsed.username || parsed.password) return false;
  if (parsed.port && parsed.port !== '443') return false;

  const host = parsed.hostname.toLowerCase();
  if (!ALLOWED_OTA_HOSTS.has(host)) return false;

  const p = parsed.pathname || '';
  if (!p || p === '/' || p.includes('..')) return false;

  if (host === 'github.com') {
    const lp = p.toLowerCase();
    return ALLOWED_GITHUB_PREFIXES.some((prefix) => lp.startsWith(prefix));
  }
  if (host === 'firebasestorage.googleapis.com') {
    const lp = p.toLowerCase();
    return ALLOWED_BUCKET_PREFIXES.some((prefix) => lp.startsWith(`/v0/b/${prefix}`));
  }
  if (host === 'storage.googleapis.com') {
    const lp = p.toLowerCase();
    return ALLOWED_BUCKET_PREFIXES.some((prefix) => lp.startsWith(`/${prefix}`));
  }

  return p.length > 1;
}

function validateReleaseSigningConfig() {
  if (!fs.existsSync(KEY_PROPERTIES_PATH)) {
    throw new Error(
      `Falta android/key.properties (${KEY_PROPERTIES_PATH}). ` +
      'Nunca se debe compilar ni publicar un APK OTA firmado con clave debug (SEC-014). ' +
      'Copia android/key.properties.example a android/key.properties con tu keystore de producción fuera del repo.'
    );
  }

  const lines = fs.readFileSync(KEY_PROPERTIES_PATH, 'utf8').split(/\r?\n/);
  const props = {};
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith('#')) continue;
    const eqIdx = line.indexOf('=');
    if (eqIdx === -1) continue;
    const key = line.slice(0, eqIdx).trim();
    const val = line.slice(eqIdx + 1).trim();
    props[key] = val;
  }

  const required = ['storeFile', 'storePassword', 'keyAlias', 'keyPassword'];
  const missing = required.filter((k) => !props[k]);
  if (missing.length > 0) {
    throw new Error(`android/key.properties está incompleto. Faltan: ${missing.join(', ')}`);
  }

  const resolvedStoreFile = path.isAbsolute(props.storeFile)
    ? props.storeFile
    : path.resolve(REPO_ROOT, 'android', props.storeFile);
  if (!fs.existsSync(resolvedStoreFile)) {
    throw new Error(`No se encontró el keystore configurado en storeFile: ${resolvedStoreFile}`);
  }
}

function computeFileSha256(filePath) {
  const hash = crypto.createHash('sha256');
  const fileBuffer = fs.readFileSync(filePath);
  hash.update(fileBuffer);
  const digest = hash.digest('hex').toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(digest)) {
    throw new Error(`Hash SHA-256 inválido calculado para ${filePath}`);
  }
  return digest;
}

function resolveGithubToken() {
  const envToken = (process.env.GITHUB_TOKEN || '').trim();
  if (envToken) return envToken;

  for (const cmd of ['gh auth token', '"C:\\Program Files\\GitHub CLI\\gh.exe" auth token']) {
    try {
      const token = execSync(cmd, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
      if (token) return token;
    } catch (_) {
      // Intenta la siguiente opción
    }
  }

  console.error('Error: No se encontró un token de GitHub.');
  console.error('Ejecuta: $env:GITHUB_TOKEN="tu_token"  (o inicia sesión con: gh auth login)');
  process.exit(1);
}

function bumpPubspecVersion() {
  if (!fs.existsSync(PUBSPEC_PATH)) {
    throw new Error(`No se encontró pubspec.yaml en ${PUBSPEC_PATH}`);
  }

  const content = fs.readFileSync(PUBSPEC_PATH, 'utf8');
  const match = content.match(/^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)(\r?)$/m);
  if (!match) {
    throw new Error("No se pudo parsear 'version: X.Y.Z+N' en pubspec.yaml");
  }

  const major = Number(match[1]);
  const minor = Number(match[2]);
  const patch = Number(match[3]) + 1;
  const buildNumber = Number(match[4]) + 1;
  const versionName = `${major}.${minor}.${patch}`;
  const fullVersion = `${versionName}+${buildNumber}`;

  const updated = content.replace(
    /^version:\s*\d+\.\d+\.\d+\+\d+(?=\r?$)/m,
    `version: ${fullVersion}`
  );
  fs.writeFileSync(PUBSPEC_PATH, updated, 'utf8');

  return { versionName, buildNumber, fullVersion, tag: `v${versionName}` };
}

function ghRequest(token, options, data) {
  return new Promise((resolve, reject) => {
    const req = https.request({
      hostname: options.hostname || 'api.github.com',
      path: options.path,
      method: options.method || 'GET',
      headers: {
        'User-Agent': 'HEIRLOG-TMS-AutoUpdater',
        'Authorization': `Bearer ${token}`,
        'Accept': 'application/vnd.github.v3+json',
        ...(options.headers || {})
      }
    }, (res) => {
      let body = '';
      res.on('data', chunk => { body += chunk; });
      res.on('end', () => {
        try {
          const json = body ? JSON.parse(body) : {};
          if (res.statusCode >= 200 && res.statusCode < 300) {
            resolve(json);
          } else {
            reject(new Error(`GitHub API Error (${res.statusCode}): ${body}`));
          }
        } catch (_) {
          if (res.statusCode >= 200 && res.statusCode < 300) {
            resolve(body);
          } else {
            reject(new Error(`GitHub API Error (${res.statusCode}): ${body}`));
          }
        }
      });
    });

    req.on('error', reject);
    if (data) req.write(data);
    req.end();
  });
}

async function uploadFileStream(token, uploadUrl, filePath, fileName) {
  const fileStats = fs.statSync(filePath);
  const fileSize = fileStats.size;
  const parsed = new URL(uploadUrl.replace('{?name,label}', `?name=${encodeURIComponent(fileName)}`));

  console.log(`Subiendo archivo (${(fileSize / (1024 * 1024)).toFixed(2)} MB) a GitHub Releases...`);

  return new Promise((resolve, reject) => {
    const req = https.request({
      hostname: parsed.hostname,
      path: parsed.pathname + parsed.search,
      method: 'POST',
      headers: {
        'User-Agent': 'HEIRLOG-TMS-AutoUpdater',
        'Authorization': `Bearer ${token}`,
        'Content-Type': 'application/vnd.android.package-archive',
        'Content-Length': fileSize
      }
    }, (res) => {
      let body = '';
      res.on('data', chunk => { body += chunk; });
      res.on('end', () => {
        try {
          const json = JSON.parse(body);
          if (res.statusCode >= 200 && res.statusCode < 300) {
            resolve(json);
          } else {
            reject(new Error(`Error al subir asset (${res.statusCode}): ${body}`));
          }
        } catch (e) {
          reject(e);
        }
      });
    });

    req.on('error', reject);
    const stream = fs.createReadStream(filePath);
    stream.pipe(req);
  });
}

async function updateFirestore(projectId, {
  buildNumber,
  versionName,
  downloadUrl,
  sha256,
  releaseNotes,
  mandatory = false
}) {
  if (!isAllowedOtaUrl(downloadUrl)) {
    throw new Error(`URL OTA rechazada por allowlist HTTPS del proyecto: ${downloadUrl}`);
  }
  if (!/^[0-9a-f]{64}$/.test(String(sha256 || ''))) {
    throw new Error('Hash sha256 inválido al publicar en Firestore (se exigen 64 caracteres hex en minúsculas).');
  }
  if (!fs.existsSync(FIREBASE_CONFIG_PATH)) {
    throw new Error(`No se encontró ${FIREBASE_CONFIG_PATH}. Ejecuta 'firebase login' primero.`);
  }

  const config = JSON.parse(fs.readFileSync(FIREBASE_CONFIG_PATH, 'utf8'));
  const accessToken = config?.tokens?.access_token;
  if (!accessToken) {
    throw new Error("No se encontró 'tokens.access_token' en firebase-tools.json. Ejecuta 'firebase login --reauth'.");
  }

  const docPath = `projects/${projectId}/databases/(default)/documents/app_version/android_driver`;
  const payload = {
    fields: {
      buildNumber: { integerValue: buildNumber.toString() },
      version: { stringValue: versionName },
      versionName: { stringValue: versionName },
      apkUrl: { stringValue: downloadUrl },
      sha256: { stringValue: sha256 },
      packageId: { stringValue: PACKAGE_ID },
      releaseNotes: { stringValue: releaseNotes },
      mandatory: { booleanValue: Boolean(mandatory) },
      updatedAt: { timestampValue: new Date().toISOString() }
    }
  };

  return new Promise((resolve, reject) => {
    const postData = JSON.stringify(payload);
    const req = https.request(`https://firestore.googleapis.com/v1/${docPath}`, {
      method: 'PATCH',
      headers: {
        'Authorization': `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(postData)
      }
    }, (res) => {
      let body = '';
      res.on('data', chunk => { body += chunk; });
      res.on('end', () => {
        if (res.statusCode >= 200 && res.statusCode < 300) {
          resolve(JSON.parse(body));
        } else {
          reject(new Error(`Error en Firestore (${res.statusCode}): ${body}`));
        }
      });
    });

    req.on('error', reject);
    req.write(postData);
    req.end();
  });
}

async function main() {
  try {
    console.log('0. Verificando configuración de firma Release (android/key.properties)...');
    validateReleaseSigningConfig();

    const GITHUB_TOKEN = resolveGithubToken();

    console.log('1. Incrementando versión en pubspec.yaml...');
    const { versionName, buildNumber, fullVersion, tag } = bumpPubspecVersion();
    const apkFilename = `heirlog-tms-${tag}.apk`;
    const releaseNotes = process.argv[2] || `Actualización operativa ${APP_BRAND} ${tag} (Build ${buildNumber}).`;
    console.log(`   Nueva versión: ${fullVersion} (tag: ${tag}, packageId: ${PACKAGE_ID}, asset: ${apkFilename})`);

    console.log('2. Compilando APK release ofuscado (--obfuscate --split-debug-info)...');
    execSync(
      `flutter build apk --release --obfuscate --split-debug-info=${DEBUG_INFO_DIR}`,
      { cwd: REPO_ROOT, stdio: 'inherit' }
    );
    if (!fs.existsSync(APK_PATH)) {
      throw new Error(`No se generó el APK esperado en ${APK_PATH}`);
    }

    const sha256 = computeFileSha256(APK_PATH);
    console.log(`   ✓ SHA-256 APK verificado: ${sha256}`);

    console.log('3. Commit, tag y push en Git...');
    execSync('git add pubspec.yaml', { cwd: REPO_ROOT, stdio: 'inherit' });
    execSync(`git commit -m "chore(release): ${tag}+${buildNumber}"`, { cwd: REPO_ROOT, stdio: 'inherit' });
    execSync(`git tag ${tag}`, { cwd: REPO_ROOT, stdio: 'inherit' });
    execSync(`git push origin main ${tag}`, { cwd: REPO_ROOT, stdio: 'inherit' });

    console.log(`4. Creando o buscando Release en GitHub (${tag})...`);
    let release;
    try {
      release = await ghRequest(GITHUB_TOKEN, {
        path: `/repos/${REPO}/releases/tags/${tag}`,
        method: 'GET'
      });
      console.log('   Release ya existe, id:', release.id);
    } catch (_) {
      console.log('   Creando nueva Release...');
      release = await ghRequest(GITHUB_TOKEN, {
        path: `/repos/${REPO}/releases`,
        method: 'POST',
        headers: { 'Content-Type': 'application/json' }
      }, JSON.stringify({
        tag_name: tag,
        name: `${APP_BRAND} ${tag} (Build ${buildNumber})`,
        body: `${releaseNotes}\n\nSHA-256: \`${sha256}\``,
        draft: false,
        prerelease: false
      }));
      console.log('   Release creada con éxito, id:', release.id);
    }

    console.log('5. Comprobando si el APK ya está subido en la Release...');
    const existingAsset = (release.assets || []).find(a => a.name === apkFilename);
    if (existingAsset) {
      console.log('   Borrando asset anterior...');
      await ghRequest(GITHUB_TOKEN, {
        path: `/repos/${REPO}/releases/assets/${existingAsset.id}`,
        method: 'DELETE'
      });
    }

    console.log('6. Subiendo APK a GitHub Releases...');
    const uploadedAsset = await uploadFileStream(GITHUB_TOKEN, release.upload_url, APK_PATH, apkFilename);
    const downloadUrl = uploadedAsset.browser_download_url;
    if (!isAllowedOtaUrl(downloadUrl)) {
      throw new Error(`URL devuelta por GitHub fuera de allowlist HTTPS: ${downloadUrl}`);
    }
    console.log('   ✓ APK subido! URL directa:', downloadUrl);

    console.log('7. Publicando en Firestore app_version/android_driver...');
    await updateFirestore(PROJECT_ID, {
      buildNumber,
      versionName,
      downloadUrl,
      sha256,
      releaseNotes,
      mandatory: false
    });
    console.log('   ✓ Firestore actualizado con la nueva versión y huella SHA-256.');

    console.log('\n======================================================');
    console.log(`🎉 AUTO-UPDATE ${APP_BRAND} VERIFICADO Y PUBLICADO`);
    console.log(`Versión: ${versionName} (Build ${buildNumber})`);
    console.log(`Package: ${PACKAGE_ID}`);
    console.log(`SHA-256: ${sha256}`);
    console.log(`URL APK: ${downloadUrl}`);
    console.log('======================================================');
  } catch (err) {
    console.error('Error:', err);
    process.exit(1);
  }
}

main();
