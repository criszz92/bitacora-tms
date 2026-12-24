import { initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { getMessaging, MulticastMessage } from "firebase-admin/messaging";
import { setGlobalOptions } from "firebase-functions/v2";
import {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentWritten,
} from "firebase-functions/v2/firestore";
import * as logger from "firebase-functions/logger";

initializeApp();

// Disciplina Spark sobre Blaze ($0 CLP/mes):
// - Región Tier 1 (us-central1)
// - maxInstances: 2, memory: 256MiB, timeoutSeconds: 30
// - CERO onSchedule / Cloud Scheduler
setGlobalOptions({
  region: "us-central1",
  maxInstances: 2,
  memory: "256MiB",
  timeoutSeconds: 30,
});

const ANDROID_CHANNEL_ID = "heirlog_operacion";
const OTA_ANDROID_TOPIC = "heirlog_ota_android";
const DEAD_TOKEN_CODE = "messaging/registration-token-not-registered";

/**
 * Formatea un Date o string ISO en hora chilena 24h (HH:mm, cero AM/PM).
 */
function formatTime24hChile(raw: unknown): string {
  if (!raw) return "";
  let date: Date | null = null;
  if (typeof raw === "string") {
    const parsed = new Date(raw);
    if (!Number.isNaN(parsed.getTime())) date = parsed;
  } else if (typeof raw === "object" && raw !== null && "toDate" in raw) {
    const fn = (raw as { toDate?: () => Date }).toDate;
    if (typeof fn === "function") date = fn();
  }
  if (!date) return "";
  return new Intl.DateTimeFormat("es-CL", {
    timeZone: "America/Santiago",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(date);
}

/**
 * Helper común: elimina fcmToken de usuarios/{uid} únicamente si FCM devuelve
 * messaging/registration-token-not-registered para evitar reintentos fallidos.
 */
async function cleanupDeadToken(uid: string, errorCode?: string): Promise<void> {
  if (errorCode !== DEAD_TOKEN_CODE) return;
  try {
    await getFirestore().collection("usuarios").doc(uid).update({
      fcmToken: FieldValue.delete(),
    });
    logger.info(`Token FCM obsoleto eliminado para usuario ${uid}`);
  } catch (err) {
    logger.warn(`No se pudo limpiar token obsoleto para ${uid}`, err);
  }
}

function resolveDriverUid(data: Record<string, unknown> | undefined): string {
  if (!data) return "";
  const candidate = data.idChofer ?? data.conductorId ?? data.driverId;
  return typeof candidate === "string" ? candidate.trim() : "";
}

/**
 * Bloque 3C: valida aislamiento estricto multi-tenant y estado activo/laboral
 * antes de despachar cualquier notificación Push FCM.
 */
function isActiveTenantUser(
  userData: Record<string, unknown> | undefined,
  expectedEmpresa: string,
): boolean {
  if (!userData || !expectedEmpresa) return false;
  const userEmpresa = String(userData.idEmpresa ?? "").trim();
  if (userEmpresa !== expectedEmpresa) return false;
  if (userData.activo === false) return false;
  const estadoLaboral = String(userData.estadoLaboral ?? "activo")
    .trim()
    .toLowerCase();
  if (estadoLaboral === "desvinculado") return false;
  return true;
}

/**
 * 1) Push de alta prioridad cuando se asigna o reasigna un viaje a un conductor.
 * Trigger estrictamente solo lectura sobre `viajes/{viajeId}` (cero bucles).
 */
export const onViajeAsignadoPush = onDocumentWritten(
  "viajes/{viajeId}",
  async (event) => {
    const afterData = event.data?.after.data();
    if (!afterData) return; // Viaje eliminado

    const beforeData = event.data?.before.data();
    const newDriverUid = resolveDriverUid(afterData);
    const oldDriverUid = resolveDriverUid(beforeData);

    // Solo dispara si es viaje nuevo con chofer asignado o si cambió el chofer.
    if (!newDriverUid || newDriverUid === oldDriverUid) {
      return;
    }

    const tripEmpresa = String(afterData.idEmpresa ?? "").trim();
    if (!tripEmpresa) {
      logger.warn(
        `Viaje ${event.params.viajeId} sin idEmpresa; push bloqueado por aislamiento.`,
      );
      return;
    }

    const userSnap = await getFirestore()
      .collection("usuarios")
      .doc(newDriverUid)
      .get();

    const userData = userSnap.data() as Record<string, unknown> | undefined;
    if (!isActiveTenantUser(userData, tripEmpresa)) {
      logger.warn(
        `Push bloqueado para viaje ${event.params.viajeId}: usuario ${newDriverUid} inactivo, desvinculado o fuera de empresa ${tripEmpresa}.`,
      );
      return;
    }

    const token =
      typeof userData?.fcmToken === "string" ? userData.fcmToken.trim() : "";
    if (!token) {
      logger.info(`Usuario ${newDriverUid} sin fcmToken activo.`);
      return;
    }

    const origen = String(afterData.origin ?? afterData.origen ?? "Origen");
    const destino = String(
      afterData.destination ?? afterData.destino ?? "Destino",
    );
    const hora24 = formatTime24hChile(
      afterData.scheduledDate ?? afterData.startDate,
    );
    const body = hora24
      ? `${origen} → ${destino} · ${hora24} hrs`
      : `${origen} → ${destino}`;

    try {
      await getMessaging().send({
        token,
        notification: {
          title: "Nuevo viaje asignado",
          body,
        },
        data: {
          type: "viaje_asignado",
          viajeId: event.params.viajeId,
          idEmpresa: String(afterData.idEmpresa ?? ""),
        },
        android: {
          priority: "high",
          notification: {
            channelId: ANDROID_CHANNEL_ID,
            priority: "max",
            sound: "default",
          },
        },
      });
    } catch (err: unknown) {
      const code = (err as { code?: string })?.code;
      logger.warn(`Error enviando push viaje ${event.params.viajeId}`, { code });
      await cleanupDeadToken(newDriverUid, code);
    }
  },
);

/**
 * 2) Push masivo para comunicados de flota (`empresas/{companyId}/mensajes/{msgId}`).
 * Solo dispara si `channelType === "announcements"`. Consulta acotada `.limit(100)`.
 */
export const onAvisoMasivoPush = onDocumentCreated(
  "empresas/{companyId}/mensajes/{msgId}",
  async (event) => {
    const data = event.data?.data();
    if (!data) return;

    const channelType = String(data.channelType ?? "").trim();
    if (channelType !== "announcements") return;

    const companyId = event.params.companyId.trim();
    if (!companyId) return;

    const isUrgent = data.isUrgent === true;
    const rawContent = String(data.content ?? "Nuevo comunicado de flota.").trim();
    const body =
      rawContent.length > 180 ? `${rawContent.slice(0, 177)}...` : rawContent;

    const usersSnap = await getFirestore()
      .collection("usuarios")
      .where("idEmpresa", "==", companyId)
      .limit(100)
      .get();

    const targets: Array<{ uid: string; token: string }> = [];
    usersSnap.forEach((doc) => {
      const u = doc.data() as Record<string, unknown>;
      if (!isActiveTenantUser(u, companyId)) {
        return;
      }
      const token = typeof u.fcmToken === "string" ? u.fcmToken.trim() : "";
      if (token) {
        targets.push({ uid: doc.id, token });
      }
    });

    if (targets.length === 0) return;

    const message: MulticastMessage = {
      tokens: targets.map((t) => t.token),
      notification: {
        title: isUrgent ? "URGENTE · Aviso de Flota" : "Aviso de Flota · HEIRLOG",
        body,
      },
      data: {
        type: "aviso_masivo",
        idEmpresa: companyId,
        msgId: event.params.msgId,
        isUrgent: isUrgent ? "true" : "false",
      },
      android: {
        priority: "high",
        notification: {
          channelId: ANDROID_CHANNEL_ID,
          priority: "max",
          sound: "default",
        },
      },
    };

    const response = await getMessaging().sendEachForMulticast(message);
    const cleanupPromises: Promise<void>[] = [];
    response.responses.forEach((res, idx) => {
      if (!res.success && res.error?.code === DEAD_TOKEN_CODE) {
        cleanupPromises.push(cleanupDeadToken(targets[idx].uid, res.error.code));
      }
    });
    if (cleanupPromises.length > 0) {
      await Promise.all(cleanupPromises);
    }
  },
);

/**
 * 3) Push al topic `heirlog_ota_android` cuando cambia la versión/build en
 * `app_version/android_driver`.
 */
export const onOtaAndroidReleasePush = onDocumentUpdated(
  "app_version/android_driver",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!after) return;

    const prevBuild = Number(before?.buildNumber ?? 0);
    const nextBuild = Number(after.buildNumber ?? 0);
    const prevVersion = String(before?.versionName ?? before?.version ?? "").trim();
    const nextVersion = String(after.versionName ?? after.version ?? "").trim();

    if (prevBuild === nextBuild && prevVersion === nextVersion) {
      return;
    }

    const versionLabel = nextVersion ? `v${nextVersion}` : `build ${nextBuild}`;

    await getMessaging().send({
      topic: OTA_ANDROID_TOPIC,
      notification: {
        title: "Actualización disponible · HEIRLOG",
        body: `Nueva versión ${versionLabel} lista para instalar en Cabina.`,
      },
      data: {
        type: "ota_android",
        buildNumber: String(nextBuild),
        versionName: nextVersion,
      },
      android: {
        priority: "high",
        notification: {
          channelId: ANDROID_CHANNEL_ID,
          priority: "max",
          sound: "default",
        },
      },
    });
  },
);

