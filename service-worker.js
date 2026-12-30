/* DRE Michelon — notificações push
   Este arquivo precisa ficar na MESMA pasta do index.html no GitHub.
   Ele não guarda o aplicativo em cache de propósito: assim, cada nova
   versão publicada no GitHub é carregada sem ficar presa numa versão antiga. */

self.addEventListener('install', (event) => {
  event.waitUntil(self.skipWaiting());
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (e) {
    try {
      data = { body: event.data ? event.data.text() : '' };
    } catch (err) {
      data = {};
    }
  }

  const title = data.title || '🔔 Michelon — Nova cotação recebida!';
  const options = {
    body: data.body || 'Um cliente pediu uma cotação de viagem. Toque para revisar.',
    icon: data.icon || './icon-192.png',
    badge: data.badge || './icon-192.png',
    tag: data.tag || 'michelon-nova-cotacao',
    renotify: true,
    requireInteraction: true,
    vibrate: [300, 120, 300, 120, 500],
    timestamp: Date.now(),
    data: {
      url: data.url || './?abrir=cotacao'
    }
  };

  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = (event.notification.data && event.notification.data.url) || './?abrir=cotacao';
  const targetUrl = new URL(target, self.registration.scope).href;

  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const client of windows) {
      if ('focus' in client) {
        await client.focus();
        client.postMessage({ type: 'dre-open-cotacao' });
        return;
      }
    }
    if (self.clients.openWindow) {
      await self.clients.openWindow(targetUrl);
    }
  })());
});
