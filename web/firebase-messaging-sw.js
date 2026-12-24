// HEIRLOG TMS — Service Worker local para notificaciones Web Push / PWA.
// Sin importScripts externos para cumplir la Content-Security-Policy estricta de firebase.json.

self.addEventListener('install', (event) => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', (event) => {
  if (!event.data) return;

  let payload = {};
  try {
    payload = event.data.json();
  } catch (_) {
    payload = { notification: { title: 'HEIRLOG TMS', body: event.data.text() } };
  }

  const notification = payload.notification || {};
  const data = payload.data || {};
  const title = notification.title || data.title || 'HEIRLOG TMS';
  const body = notification.body || data.body || 'Tienes una nueva actualización operativa.';
  const targetUrl = (data.url && String(data.url).startsWith('/')) ? String(data.url) : '/';

  const options = {
    body: body,
    icon: 'icons/Icon-192.png',
    badge: 'icons/apple-touch-icon-180.png',
    tag: data.tag || 'heirlog-operacion',
    renotify: true,
    data: {
      url: targetUrl,
      tripId: data.tripId || null,
      idEmpresa: data.idEmpresa || null,
    },
  };

  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const rawUrl = (event.notification.data && event.notification.data.url) || '/';
  const safePath = String(rawUrl).startsWith('/') ? String(rawUrl) : '/';
  const target = new URL(safePath, self.location.origin).href;

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clientsArr) => {
      for (const client of clientsArr) {
        if (client.url.startsWith(self.location.origin) && 'focus' in client) {
          return client.focus().then((focused) => {
            if (focused && 'navigate' in focused && focused.url !== target) {
              return focused.navigate(target).catch(() => focused);
            }
            return focused;
          });
        }
      }
      if (self.clients.openWindow) {
        return self.clients.openWindow(target);
      }
      return undefined;
    })
  );
});

