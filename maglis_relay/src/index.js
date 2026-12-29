import { DurableObject } from "cloudflare:workers";
export { CommunityBoard } from "./community.js";

const TEXT_ENCODER = new TextEncoder();
const MAX_PAYLOAD_BYTES = 65536;
const MAX_SUBS_PER_SOCKET = 4;
const MAX_TAGS_PER_SUB = 6;
const MAX_TAG_LENGTH = 48;
const MAX_EVENT_TAGS = 10;

/**
 * Natlu Maglis Production Edge Signaling Relay
 * - Isolated Durable Object per 5-digit room code (O(1) peer lookup, sub-10ms edge distribution)
 * - WebSocket Hibernation API (zero idle compute cost)
 * - Memory bounds (max 64 KB UTF-8 payload, max 4 subscriptions / 6 tags per peer)
 * - Rate limiting (max 60 msgs/sec per peer)
 */
export class MaglisRelay extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.ctx = ctx;
    this.rateLimits = new WeakMap();
    // Edge-level keepalive: answers "ping" with "pong" without waking the
    // hibernating Durable Object (0 billed requests, 0 compute duration).
    this.ctx.setWebSocketAutoResponse(
      new WebSocketRequestResponsePair("ping", "pong")
    );
  }

  async fetch(request) {
    // Count only OPEN sockets so stale CLOSING sockets during Wi-Fi switches
    // can never block a legitimate peer from rejoining.
    let openCount = 0;
    for (const peer of this.ctx.getWebSockets()) {
      const isOpen = peer.readyState === 1 ||
        (typeof WebSocket !== "undefined" && peer.readyState === WebSocket.OPEN);
      if (isOpen) openCount++;
    }
    if (openCount >= 12) {
      return new Response("Room relay busy", { status: 429 });
    }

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
      // 1. Guard payload size against memory/DoS attacks (max 64 KB UTF-8 bytes)
      if (typeof message !== "string") {
        return;
      }
      if (
        message.length > MAX_PAYLOAD_BYTES ||
        TEXT_ENCODER.encode(message).byteLength > MAX_PAYLOAD_BYTES
      ) {
        try { ws.close(1009, "Payload too large"); } catch (_) {}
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
        const filter =
          data[2] && typeof data[2] === "object" && !Array.isArray(data[2])
            ? data[2]
            : {};
        const tags = filter["#t"];

        // Heartbeat probes (`{ limit: 0 }`) don't need to be persisted in subs.
        // Cap active subscriptions and #t tags so ws.serializeAttachment()
        // stays strictly below Cloudflare's 2,048-byte hard limit.
        if (
          tags !== undefined &&
          (subId in attachment.subs ||
            Object.keys(attachment.subs).length < MAX_SUBS_PER_SOCKET)
        ) {
          const rawTags = Array.isArray(tags) ? tags : [tags];
          const cleanTags = rawTags
            .slice(0, MAX_TAGS_PER_SUB)
            .map((t) => String(t).substring(0, MAX_TAG_LENGTH))
            .filter((t) => t.length > 0);
          if (cleanTags.length > 0) {
            attachment.subs[subId] = cleanTags;
            ws.serializeAttachment(attachment);
          }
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
        if (
          !event ||
          typeof event !== "object" ||
          Array.isArray(event) ||
          event.kind !== 20000 ||
          typeof event.content !== "string" ||
          typeof event.id !== "string" ||
          event.id.length !== 64 ||
          typeof event.pubkey !== "string" ||
          event.pubkey.length !== 64 ||
          typeof event.sig !== "string" ||
          event.sig.length !== 128 ||
          typeof event.created_at !== "number" ||
          !Number.isFinite(event.created_at) ||
          !Array.isArray(event.tags) ||
          event.tags.length === 0 ||
          event.tags.length > MAX_EVENT_TAGS
        ) {
          return;
        }

        // Drop stale or far-future events: the fleet already ignores old
        // events client-side, so relaying them only wastes bandwidth and
        // lets a spammer replay captured traffic into the room. The 15 min
        // future allowance matches the blinded-tag rotation window.
        const eventAgeSec = Math.floor(Date.now() / 1000) - event.created_at;
        if (eventAgeSec > 600 || eventAgeSec < -900) {
          return;
        }

        // Extract #t tags
        const eventTags = new Set(
          event.tags
            .filter(
              (t) =>
                Array.isArray(t) &&
                t[0] === "t" &&
                typeof t[1] === "string" &&
                t[1].length > 0 &&
                t[1].length <= MAX_TAG_LENGTH
            )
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
    try {
      const isValidCloseCode =
        typeof code === "number" &&
        code >= 1000 &&
        code < 5000 &&
        code !== 1004 &&
        code !== 1005 &&
        code !== 1006 &&
        code !== 1015;
      if (isValidCloseCode) {
        ws.close(code, typeof reason === "string" ? reason : "");
      } else {
        ws.close(1000, "");
      }
    } catch (_) {
      try { ws.close(); } catch (_) {}
    }
  }

  async webSocketError(ws, error) {
    this.rateLimits.delete(ws);
    try { ws.close(1011, "WebSocket error"); } catch (_) {}
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if ((request.headers.get("Upgrade") || "").toLowerCase() === "websocket") {
      // Extract room identifier from query param ?room=12345 or path /room/12345
      let room = url.searchParams.get("room");
      if (!room) {
        const segments = url.pathname.split("/").filter(Boolean);
        if (segments.length >= 2 && segments[0] === "room") {
          room = segments[1];
        }
      }

      const cleanRoom = (room || "").trim();
      // Enforce strict 5-digit room codes so random/malicious URLs cannot
      // spawn unbounded SQLite-backed Durable Objects.
      if (!/^\d{5}$/.test(cleanRoom)) {
        return new Response("Invalid room code", { status: 400 });
      }

      // Route to an isolated Durable Object per room code
      const id = env.RELAY.idFromName(`maglis_room_${cleanRoom}`);
      const stub = env.RELAY.get(id);
      return stub.fetch(request);
    }

    if (url.pathname.startsWith("/community/")) {
      const m = request.method;
      if (m !== "GET" && m !== "POST" && m !== "DELETE" && m !== "OPTIONS") {
        return new Response(JSON.stringify({ error: "method_not_allowed" }), {
          status: 405,
          headers: {
            "Content-Type": "application/json",
            "Access-Control-Allow-Origin": "*",
            "Allow": "GET, POST, DELETE, OPTIONS",
          },
        });
      }
      const p = url.pathname;
      const validCommunityPath =
        p === "/community/posts" ||
        p === "/community/report" ||
        p === "/community/admin/reports" ||
        p === "/community/admin/bans" ||
        p === "/community/admin/ban" ||
        /^\/community\/admin\/bans\/[a-zA-Z0-9_-]{6,64}$/.test(p) ||
        /^\/community\/admin\/(posts|comments)\/[a-zA-Z0-9_-]{6,64}\/unhide$/.test(p) ||
        /^\/community\/posts\/[a-zA-Z0-9_-]{6,64}(\/comments)?$/.test(p) ||
        /^\/community\/comments\/[a-zA-Z0-9_-]{6,64}$/.test(p);
      if (!validCommunityPath) {
        return new Response(JSON.stringify({ error: "not_found" }), {
          status: 404,
          headers: {
            "Content-Type": "application/json",
            "Access-Control-Allow-Origin": "*",
          },
        });
      }
      return env.COMMUNITY.get(env.COMMUNITY.idFromName("global")).fetch(request);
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
