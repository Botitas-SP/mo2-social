/* MO2 Social — service worker básico (PWA instalable).
   HTML: network-first para no quedarse con una versión vieja.
   Estáticos propios: cache-first. Supabase/externos: solo red. */
const CACHE = 'mo2-social-v2';
const PRECACHE = [
  './',
  'index.html',
  'manifest.webmanifest',
  'icon-192.png',
  'icon-512.png',
  'logo.jpg'
];

self.addEventListener('install', event => {
  event.waitUntil(
    caches.open(CACHE)
      .then(cache => cache.addAll(PRECACHE))
      .then(() => self.skipWaiting())
      .catch(() => self.skipWaiting())
  );
});

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  // Solo mismo origen: Supabase, CDN y demás van directo a la red
  if (url.origin !== self.location.origin) return;

  const isHtml = req.mode === 'navigate' ||
    url.pathname.endsWith('/') || url.pathname.endsWith('.html');
  if (isHtml) {
    // Network-first: siempre la versión más nueva; caché solo sin conexión
    event.respondWith(
      fetch(req)
        .then(res => {
          const copy = res.clone();
          caches.open(CACHE).then(cache => cache.put('index.html', copy)).catch(() => {});
          return res;
        })
        .catch(() => caches.match('index.html'))
    );
    return;
  }
  // Estáticos propios (iconos, manifest, logo): cache-first
  event.respondWith(
    caches.match(req).then(cached => cached || fetch(req).then(res => {
      const copy = res.clone();
      caches.open(CACHE).then(cache => cache.put(req, copy)).catch(() => {});
      return res;
    }))
  );
});

/* ===== Push al celular (v26) =====
   Solo llega si el usuario dio «Permitir» y activó las notificaciones
   en Ajustes. Tocar la notificación abre la app en su destino. */
self.addEventListener('push', event => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; }
  catch (e) { data = { body: event.data ? event.data.text() : '' }; }
  const title = data.title || 'MO2 Social';
  const options = {
    body: data.body || '',
    icon: 'icon-192.png',
    badge: 'icon-192.png',
    tag: data.tag || 'mo2-social',
    renotify: true,
    vibrate: [120, 60, 120],
    data: {
      url: data.url || './index.html',
      view: data.view || '',
      target: data.target || ''
    }
  };
  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const d = event.notification.data || {};
  const targetUrl = new URL(d.url || './index.html', self.location.href).href;
  event.waitUntil((async () => {
    const clients = await self.clients.matchAll({
      type: 'window', includeUncontrolled: true
    });
    for (const client of clients) {
      if (client.url.startsWith(self.location.origin)) {
        await client.focus();
        client.postMessage({
          type: 'mo2-push-nav', view: d.view || '', target: d.target || ''
        });
        return;
      }
    }
    await self.clients.openWindow(targetUrl);
  })());
});

/* Si el navegador rota la suscripción, re-suscribir con la misma llave
   y avisar a la app abierta para que la re-registre en la cuenta. */
self.addEventListener('pushsubscriptionchange', event => {
  event.waitUntil((async () => {
    try {
      const opts = event.oldSubscription && event.oldSubscription.options;
      const sub = await self.registration.pushManager.subscribe(
        opts || { userVisibleOnly: true });
      const clients = await self.clients.matchAll({ type: 'window' });
      clients.forEach(c => c.postMessage({
        type: 'mo2-push-resubscribe',
        subscription: sub ? sub.toJSON() : null
      }));
    } catch (e) { /* la app lo reintenta al abrir si hay permiso */ }
  })());
});
