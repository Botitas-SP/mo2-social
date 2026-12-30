/* MO2 Social — service worker básico (PWA instalable).
   HTML: network-first para no quedarse con una versión vieja.
   Estáticos propios: cache-first. Supabase/externos: solo red. */
const CACHE = 'mo2-social-v1';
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
