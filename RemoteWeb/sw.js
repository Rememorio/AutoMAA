// Only the static shell is available offline. The API always needs a live, authenticated connection.
// Bump when the static shell changes so installed apps replace the offline cache.
const version = 'automaa-shell-v3'
const shell = ['/', '/app.css', '/app.js', '/manifest.webmanifest', '/icon.png', '/icon-192.png', '/overview.png']

self.addEventListener('install', event => {
  event.waitUntil(caches.open(version).then(cache => cache.addAll(
    shell.map(path => new Request(path, { credentials: 'omit', cache: 'reload', redirect: 'error' }))
  )))
})

self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys
    .filter(key => key.startsWith('automaa-shell-') && key !== version)
    .map(key => caches.delete(key)))))
})

self.addEventListener('fetch', event => {
  const url = new URL(event.request.url)
  if (event.request.method !== 'GET' || url.origin !== self.location.origin ||
      url.search || !shell.includes(url.pathname)) return
  event.respondWith(fetch(event.request).catch(() => caches.match(url.pathname, { cacheName: version })))
})
