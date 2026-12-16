self.addEventListener('push', event => {
  const data = event.data?.json();
  if (!data) return;
  event.waitUntil(self.registration.showNotification(data.title, {
    body: data.body,
    tag: data.tag,
    icon: './agenda-icon-192.png'
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const destination = new URL('./', self.registration.scope).href;
  event.waitUntil((async () => {
    const tabs = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    const app = tabs.find(tab => tab.url.startsWith(destination));
    if (app) await app.focus();
    else await self.clients.openWindow(destination);
  })());
});
