import webpush from "npm:web-push@3.6.7";
import { timingSafeEqual } from "node:crypto";

const base = Deno.env.get("SUPABASE_URL") + "/rest/v1/";
const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const headers = { apikey: key, Authorization: "Bearer " + key, "Content-Type": "application/json" };
const encoder = new TextEncoder();
const clock = new Intl.DateTimeFormat("pt-BR", {
  timeZone: "America/Sao_Paulo", dateStyle: "short", timeStyle: "short",
});

function allowedEndpoint(endpoint: string) {
  try {
    const url = new URL(endpoint);
    if (url.protocol !== "https:" || url.port || url.username || url.password) return false;
    return url.hostname === "fcm.googleapis.com"
      || url.hostname === "updates.push.services.mozilla.com"
      || url.hostname.endsWith(".push.apple.com")
      || url.hostname.endsWith(".notify.windows.com");
  } catch {
    return false;
  }
}

async function database(path: string, method = "POST", data?: unknown) {
  const response = await fetch(base + path, {
    method, headers, body: data === undefined ? undefined : JSON.stringify(data),
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) throw new Error("Database request failed: " + response.status);
  return response;
}

type Delivery = {
  user_id: string; endpoint: string; event_id: string; departure: string;
  lead_hours: number; claimed_at: string; p256dh: string; auth_key: string;
};

Deno.serve(async (request) => {
  if (request.method !== "POST") return new Response(null, { status: 405 });
  const token = request.headers.get("x-michelon-cron");
  if (!token || !/^[a-f0-9]{64}$/.test(token)) return new Response(null, { status: 401 });
  try {
    const config = await (await database("rpc/michelon_push_config")).json();
    if (!config || !timingSafeEqual(encoder.encode(token), encoder.encode(config.token))) {
      return new Response(null, { status: 401 });
    }
    const deliveries: Delivery[] = await (await database("rpc/michelon_push_claim")).json();
    async function send(item: Delivery) {
      const { user_id, endpoint, event_id, departure, lead_hours, claimed_at } = item;
      const device = new URLSearchParams({ user_id: "eq." + user_id, endpoint: "eq." + endpoint });
      if (!allowedEndpoint(endpoint)) return "unsupported";
      const notification = JSON.stringify({
        title: lead_hours === 24 ? "Viagem Michelon amanhã" : "Viagem Michelon em breve",
        body: "Saída agendada para " + clock.format(new Date(departure)),
        tag: event_id + "-" + departure + "-" + lead_hours,
      });
      try {
        await webpush.sendNotification(
          { endpoint, keys: { p256dh: item.p256dh, auth: item.auth_key } },
          notification,
          { TTL: Math.max(0, Math.min(3600, Math.floor((Date.parse(departure) - Date.now()) / 1000))),
            timeout: 5000, urgency: "high",
            vapidDetails: { subject: "https://andersonmichelon08-dev.github.io/dre-michelon/",
              publicKey: config.publicKey, privateKey: config.privateKey } },
        );
      } catch (error) {
        const status = (error as { statusCode?: number }).statusCode;
        if (status === 404 || status === 410) {
          device.set("p256dh", "eq." + item.p256dh);
          await database("michelon_push_devices?" + device, "DELETE");
          return "expired";
        }
        return "retry";
      }
      for (const [field, value] of Object.entries({ event_id, departure, lead_hours, claimed_at })) {
        device.set(field, "eq." + value);
      }
      await database("michelon_push_deliveries?" + device, "PATCH", { sent_at: new Date().toISOString() });
      return "sent";
    }
    const results = await Promise.allSettled(deliveries.map(send));
    const sent = results.filter(result => result.status === "fulfilled" && result.value === "sent").length;
    return Response.json({ attempted: deliveries.length, sent });
  } catch {
    return Response.json({ error: "Não foi possível processar os avisos." }, { status: 500 });
  }
});
