/* MO2 Social — service worker básico (PWA instalable).
   HTML: network-first para no quedarse con una versión vieja.
   Estáticos propios: cache-first. Supabase/externos: solo red. */
const CACHE = 'mo2-social-v7';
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
   en Ajustes. Tocar la notificación abre la app en su destino.
   v69: send-push solo envía push de MENSAJES (message/message_reply);
   lo demás vive solo dentro de la app. */
/* ===== Marca en el icono de la app instalada (Badging API) =====
   Contador compartido con la app en IndexedDB 'mo2-badge' (store
   'contador', clave 'total'). Cada push que llega con la app cerrada
   suma 1 a ese contador y pone la marca sobre el icono instalado.
   Al abrir la app, esta recalcula el total real (notificaciones no
   leídas + mensajes no leídos), lo escribe en el mismo contador y
   corrige la marca (o la limpia si ya no hay nada pendiente).
   Si el navegador no soporta setAppBadge, no pasa nada. */
function swBadgeDbOpen(){
  return new Promise(resolve => {
    try{
      const req = indexedDB.open('mo2-badge', 1);
      req.onupgradeneeded = () => { try{ req.result.createObjectStore('contador'); }catch(e){} };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
    }catch(e){ resolve(null); }
  });
}
async function swBadgeBump(){
  let total = 1;
  try{
    const db = await swBadgeDbOpen();
    if(db){
      total = await new Promise(resolve => {
        try{
          const tx = db.transaction('contador', 'readwrite');
          const store = tx.objectStore('contador');
          const get = store.get('total');
          get.onsuccess = () => {
            const next = (Number(get.result) || 0) + 1;
            try{ store.put(next, 'total'); }catch(e){}
            tx.oncomplete = () => resolve(next);
            tx.onerror = () => resolve(next);
            tx.onabort = () => resolve(next);
          };
          get.onerror = () => resolve(1);
        }catch(e){ resolve(1); }
      });
      try{ db.close(); }catch(e){}
    }
  }catch(e){ /* sin IndexedDB: la marca usa 1 y la app corrige al abrir */ }
  try{
    if(self.navigator && 'setAppBadge' in self.navigator)
      await self.navigator.setAppBadge(total);
  }catch(e){ /* sin Badging API en este navegador: sin marca, sin error */ }
  return total;
}
/* v69: send-push manda badge_count con los mensajes NO leídos reales
   del usuario. Ese número MANDA sobre el +1 local: se guarda tal cual
   en el contador compartido y se pone en el icono; si es 0 se limpia
   la marca (clearAppBadge). Al abrir la app, esta recalcula y corrige
   igual que siempre. El color/lo rojo lo pone el sistema (Android/
   Chrome) — la Badging API solo controla el número. */
async function swBadgeSet(total){
  total = Math.max(0, Math.floor(Number(total) || 0));
  try{
    const db = await swBadgeDbOpen();
    if(db){
      await new Promise(resolve => {
        try{
          const tx = db.transaction('contador', 'readwrite');
          tx.objectStore('contador').put(total, 'total');
          tx.oncomplete = () => resolve();
          tx.onerror = () => resolve();
          tx.onabort = () => resolve();
        }catch(e){ resolve(); }
      });
      try{ db.close(); }catch(e){}
    }
  }catch(e){ /* sin IndexedDB: se pone la marca igual */ }
  try{
    if(self.navigator && 'setAppBadge' in self.navigator){
      if(total > 0) await self.navigator.setAppBadge(total);
      else if('clearAppBadge' in self.navigator) await self.navigator.clearAppBadge();
      else await self.navigator.setAppBadge(0);
    }
  }catch(e){ /* sin Badging API en este navegador: sin marca, sin error */ }
  return total;
}

/* Diseño de la notificación: logo de la app como icono pequeño.
   Imagen grande (v61): SOLO si send-push la manda en el payload, y eso
   solo pasa cuando el aviso es de un mensaje de chat con foto (manda
   la URL de ESA foto). Sin image en el payload NO se pone ninguna:
   al desplegar la notificación se ve solo el texto del mensaje, sin
   la imagen grande del logo que ponía v59 como respaldo. */
const PUSH_ICON = 'https://botitas-sp.github.io/mo2-social/icon-192.png';

self.addEventListener('push', event => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; }
  catch (e) { data = { body: event.data ? event.data.text() : '' }; }
  const title = data.title || 'MO2 Social';
  const options = {
    body: data.body || '',
    icon: data.icon || PUSH_ICON,
    badge: (typeof data.badge === 'string' && data.badge.startsWith('https://')) ? data.badge : PUSH_ICON,
    tag: data.tag || 'mo2-social',
    renotify: true,
    vibrate: [120, 60, 120],
    data: {
      url: data.url || './index.html',
      view: data.view || '',
      target: data.target || ''
    }
  };
  // Imagen grande solo si el payload trae una URL válida (foto de chat)
  if (typeof data.image === 'string' && data.image.startsWith('https://'))
    options.image = data.image;
  event.waitUntil((async () => {
    // v69: si el payload trae badge_count (mensajes no leídos reales),
    // ese número se pone en el icono; si no trae, se suma 1 como antes.
    if (typeof data.badge_count === 'number' && isFinite(data.badge_count))
      await swBadgeSet(data.badge_count);
    else
      await swBadgeBump(); // +1 en el icono instalado antes de mostrar el aviso
    await self.registration.showNotification(title, options);
  })());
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
