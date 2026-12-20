import { DurableObject } from "cloudflare:workers";

/**
 * Natlu Maglis Production Edge Signaling Relay
 * - Isolated Durable Object per room code (O(1) peer lookup, sub-10ms edge distribution)
 * - WebSocket Hibernation API (zero idle compute cost)
 * - Memory bounds (max 64 KB message size, max 10 subscriptions per peer)
 * - Rate limiting (max 60 msgs/sec per peer)
 */
export class MaglisRelay extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.ctx = ctx;
    this.rateLimits = new WeakMap();
  }

  async fetch(request) {
    const webSocketPair = new WebSocketPair();
    const [client, server] = Object.values(webSocketPair);

    // Accept server socket using Hibernation API
    this.ctx.acceptWebSocket(server);
    server.serializeAttachment({ subs: {} });

    return new Response(null, {
      status: 101,
      webSocket: client,
    });
  }

  _allowMessage(ws) {
    const now = Date.now();
    let rl = this.rateLimits.get(ws);
    if (!rl || now - rl.lastReset > 1000) {
      rl = { count: 1, lastReset: now };
      this.rateLimits.set(ws, rl);
      return true;
    }
    rl.count++;
    return rl.count <= 60;
  }

  async webSocketMessage(ws, message) {
    try {
      // 1. Guard payload size against memory/DoS attacks (max 64 KB)
      if (typeof message !== "string" || message.length > 65536) {
        if (typeof message === "string") {
          try { ws.close(1009, "Payload too large"); } catch (_) {}
        }
        return;
      }

      // 2. Sliding rate limiting (max 60 messages/sec per connection)
      if (!this._allowMessage(ws)) {
        return; // Drop excess packets silently
      }

      const data = JSON.parse(message);
      if (!Array.isArray(data) || data.length < 2) return;

      const type = data[0];
      const attachment = ws.deserializeAttachment() || { subs: {} };

      if (type === "REQ") {
        const subId = String(data[1]).substring(0, 48);
        const filter = data[2] || {};
        const tags = filter["#t"];

        // Heartbeat probes (`{ limit: 0 }`) don't need to be persisted in subs.
        // Cap active subscriptions per socket to 10 while allowing updates to an existing subId.
        if (
          tags !== undefined &&
          (subId in attachment.subs || Object.keys(attachment.subs).length < 10)
        ) {
          attachment.subs[subId] = Array.isArray(tags)
            ? tags.map((t) => String(t).substring(0, 64))
            : [String(tags).substring(0, 64)];
          ws.serializeAttachment(attachment);
        }
        // NIP-01 EOSE confirms relay liveness to client heartbeats
        try { ws.send(JSON.stringify(["EOSE", subId])); } catch (_) {}
      } else if (type === "CLOSE") {
        const subId = String(data[1]).substring(0, 48);
        if (subId in attachment.subs) {
          delete attachment.subs[subId];
          ws.serializeAttachment(attachment);
        }
      } else if (type === "EVENT") {
        const event = data[1];
        if (!event || !Array.isArray(event.tags)) return;

        // Extract #t tags
        const eventTags = new Set(
          event.tags
            .filter((t) => Array.isArray(t) && t[0] === "t")
            .map((t) => t[1])
        );
        if (eventTags.size === 0) return;

        // Broadcast ONLY within this room's isolated peer pool (2-4 peers)
        for (const peer of this.ctx.getWebSockets()) {
          const isOpen = peer.readyState === 1 ||
            (typeof WebSocket !== "undefined" && peer.readyState === WebSocket.OPEN);
          if (peer === ws || !isOpen) {
            continue;
          }
          const peerAttachment = peer.deserializeAttachment();
          if (!peerAttachment?.subs) continue;

          for (const [subId, subscribedTags] of Object.entries(
            peerAttachment.subs
          )) {
            if (subscribedTags.some((t) => eventTags.has(t))) {
              try {
                peer.send(JSON.stringify(["EVENT", subId, event]));
              } catch (_) {}
              break;
            }
          }
        }
      }
    } catch (_) {}
  }

  async webSocketClose(ws, code, reason, wasClean) {
    this.rateLimits.delete(ws);
    try { ws.close(); } catch (_) {}
  }

  async webSocketError(ws, error) {
    this.rateLimits.delete(ws);
    try { ws.close(1011, "WebSocket error"); } catch (_) {}
  }
}

const FLEET_CONFIG = {
  version: 6,
  updated_at: "2026-11-02",
  relays: [
    "wss://quran-maglis.recitequrankarem.workers.dev",
    "wss://relay.damus.io",
    "wss://relay.primal.net",
    "wss://relay.snort.social",
  ],
  iceServers: [
    { urls: "stun:stun.l.google.com:19302" },
    { urls: "stun:stun1.l.google.com:19302" },
    { urls: "stun:stun.cloudflare.com:3478" },
    { urls: "stun:stun.relay.metered.ca:80" },
    { urls: "stun:free.expressturn.com:3478" },
    {
      urls: "turn:global.relay.metered.ca:80",
      username: "44f9116bb80fac8c92b6bd6c",
      credential: "YunizT++uS0H1GRg",
    },
    {
      urls: "turn:global.relay.metered.ca:80?transport=tcp",
      username: "44f9116bb80fac8c92b6bd6c",
      credential: "YunizT++uS0H1GRg",
    },
    {
      urls: "turn:global.relay.metered.ca:443",
      username: "44f9116bb80fac8c92b6bd6c",
      credential: "YunizT++uS0H1GRg",
    },
    {
      urls: "turns:global.relay.metered.ca:443?transport=tcp",
      username: "44f9116bb80fac8c92b6bd6c",
      credential: "YunizT++uS0H1GRg",
    },
    {
      urls: "turn:free.expressturn.com:3478",
      username: "000000002109057653",
      credential: "mtGI2hInpxcwhvd4+cP1mdqXcSo=",
    },
    {
      urls: "turn:free.expressturn.com:3478?transport=tcp",
      username: "000000002109057653",
      credential: "mtGI2hInpxcwhvd4+cP1mdqXcSo=",
    },
  ],
};

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === "/config") {
      return new Response(JSON.stringify(FLEET_CONFIG), {
        headers: {
          "Content-Type": "application/json",
          "Access-Control-Allow-Origin": "*",
          "Cache-Control": "public, max-age=300",
        },
      });
    }

    if (request.headers.get("Upgrade") === "websocket") {
      // Extract room identifier from query param ?room=12345 or path /room/12345
      let room = url.searchParams.get("room");
      if (!room) {
        const segments = url.pathname.split("/").filter(Boolean);
        if (segments.length >= 2 && segments[0] === "room") {
          room = segments[1];
        }
      }

      const cleanRoom = (room || "default")
        .trim()
        .toLowerCase()
        .substring(0, 48);

      // Route to an isolated Durable Object per room code
      const id = env.RELAY.idFromName(`maglis_room_${cleanRoom}`);
      const stub = env.RELAY.get(id);
      return stub.fetch(request);
    }

    return new Response(
      JSON.stringify({
        status: "online",
        relay: "Quran Maglis Production Edge Relay",
        version: "2.1.0",
        timestamp: Date.now(),
      }),
      {
        headers: {
          "Content-Type": "application/json",
          "Access-Control-Allow-Origin": "*",
        },
      }
    );
  },
};
