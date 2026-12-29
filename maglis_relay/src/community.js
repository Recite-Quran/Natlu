import { DurableObject } from "cloudflare:workers";

const MAX_NAME_LEN = 32;
const MAX_POST_LEN = 1000;
const MAX_COMMENT_LEN = 600;
const MAX_REASON_LEN = 200;
const MAX_BODY_BYTES = 16384;
const PREVIEW_LEN = 200;

const POST_COOLDOWN_MS = 15_000;
const COMMENT_COOLDOWN_MS = 5_000;
const COMMENT_GRACE_MS = 10_000; // Adapted from cloudflare/workers-chat-demo (BSD-3-style)
const REPORT_COOLDOWN_MS = 5_000;
const DUP_BODY_WINDOW_MS = 600_000;
const AUTO_HIDE_REPORTS = 5;
const MAX_URLS = 3;
// Adapted from Garrul/src/lib/spam/heuristics.ts (Apache-2.0) + www. coverage.
const URL_RE = /(?:https?:\/\/|www\.|mailto:)\S+/gi;

const IP_POST_LIMIT = { max: 6, windowMs: 60_000 };
const IP_POST_HOURLY_LIMIT = { max: 20, windowMs: 3_600_000 };
const IP_COMMENT_LIMIT = { max: 15, windowMs: 60_000 };
const IP_COMMENT_HOURLY_LIMIT = { max: 60, windowMs: 3_600_000 };
const IP_REPORT_LIMIT = { max: 10, windowMs: 3_600_000 };
const IP_DELETE_LIMIT = { max: 20, windowMs: 60_000 };
const DEV_DELETE_LIMIT = { max: 20, windowMs: 60_000 };
const IP_READ_LIMIT = { max: 120, windowMs: 60_000 };
const DEV_READ_LIMIT = { max: 120, windowMs: 60_000 };
const PRESENCE_LIMIT = { max: 30, windowMs: 60_000 };
// A user counts as online for this long after their last heartbeat.
const ONLINE_WINDOW_MS = 5 * 60_000;
// Presence rows older than this are pruned on write.
const PRESENCE_TTL_MS = 24 * 60 * 60_000;
const ADMIN_FAIL_LIMIT = { max: 10, windowMs: 600_000 };

const GLOBAL_DAILY_POSTS = 500;
const GLOBAL_DAILY_COMMENTS = 2000;
const GLOBAL_DAILY_REPORTS = 500;
const DAY_WINDOW_MS = 86_400_000;
const DEV_POST_DAILY_LIMIT = { max: 20, windowMs: DAY_WINDOW_MS, utcDay: true };
const DEV_COMMENT_DAILY_LIMIT = { max: 50, windowMs: DAY_WINDOW_MS, utcDay: true };
const IP_POST_DAILY_LIMIT = { max: 80, windowMs: DAY_WINDOW_MS, utcDay: true };
const IP_COMMENT_DAILY_LIMIT = { max: 240, windowMs: DAY_WINDOW_MS, utcDay: true };
const MAX_BAN_HOURS = 87_600;
const AUTHOR_TAG_RE = /^[0-9a-f]{4,16}$/i;

const DEFAULT_POST_LIMIT = 20;
const DEFAULT_COMMENT_LIMIT = 50;
const DEFAULT_REPORT_LIMIT = 50;
const MAX_BAN_LIST_LIMIT = 100;
const MAX_LIMIT = 50;

const DEVICE_ID_RE = /^[a-zA-Z0-9_-]{8,64}$/;
const TARGET_ID_RE = /^[a-zA-Z0-9_-]{6,64}$/;
const CURSOR_TIME_ID_RE = /^(\d+)_([a-zA-Z0-9_-]+)$/;
const CONTROL_AND_BIDI_RE = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]/g;
// Adapted from Garrul/src/lib/display-name.ts (Apache-2.0): strips invisible formatting
// and blank fillers while preserving ZWJ (U+200D) and ZWNJ (U+200C) for Persian/Indic/emoji.
const DISPLAY_NAME_INVISIBLE_RE =
  /[\u00AD\u061C\u115F\u1160\u180E\u200B\u200E\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\u2800\u3164\uFEFF\uFFA0]/g;
const INVISIBLE_FILLER_RE = /[\p{Cf}\p{Default_Ignorable_Code_Point}\u034F\u115F\u1160\u2800\u3164\uFFA0]/gu;
const BLANK_FILLER_RE = /[\u2800\u3164\uFFA0\u115F\u1160\u034F]/g;
const HAS_LETTER_OR_DIGIT_RE = /[\p{L}\p{N}]/u;
const STRIP_MARKS_RE = /[\p{Mn}\p{Cf}\p{Default_Ignorable_Code_Point}\u0640\u034F\u115F\u1160\u2800\u3164\uFFA0]/gu;
const DEFAULT_IGNORABLE_RE = /\p{Default_Ignorable_Code_Point}/gu;
const HEXTET_RE = /^[0-9a-f]{1,4}$/;
const TEXT_DECODER = new TextDecoder();

const CONFUSABLE_MAP = {
  // Cyrillic lookalikes
  "а": "a",
  "в": "b",
  "с": "c",
  "ԁ": "d",
  "е": "e",
  "ɡ": "g",
  "һ": "h",
  "н": "h",
  "і": "i",
  "ї": "i",
  "ј": "j",
  "к": "k",
  "м": "m",
  "о": "o",
  "р": "p",
  "ѕ": "s",
  "т": "t",
  "у": "y",
  "х": "x",
  // Greek lookalikes
  "α": "a",
  "β": "b",
  "ε": "e",
  "ι": "i",
  "κ": "k",
  "μ": "m",
  "ν": "v",
  "ο": "o",
  "ρ": "p",
  "τ": "t",
  "υ": "u",
  "χ": "x",
  // Arabic / Persian letter unification
  "أ": "ا",
  "إ": "ا",
  "آ": "ا",
  "ٱ": "ا",
  "ى": "ي",
  "ی": "ي",
  "ئ": "ي",
  "ک": "ك",
  "ة": "ه",
  "ؤ": "و",
};

const CONFUSABLE_RE = new RegExp(`[${Object.keys(CONFUSABLE_MAP).join("")}]`, "g");

const LEET_MAP = {
  "0": "o",
  "1": "i",
  "3": "e",
  "4": "a",
  "5": "s",
  "7": "t",
  "@": "a",
  "$": "s",
  "!": "i",
  "l": "i",
  "|": "i",
};

const LEET_RE = /[013457@$!l|]/g;

const RESERVED_EXACT_RAW = [
  "admin",
  "administrator",
  "moderator",
  "mod",
  "natlu",
  "official",
  "staff",
  "support",
  "team",
  "system",
  "owner",
  "developer",
  "dev",
  "مشرف",
  "ادمن",
  "الادمن",
  "اداره",
  "الاداره",
  "مدير",
  "رسمي",
  "دعم",
  "الدعم",
  "ناتلو",
  "المالك",
  "مطور",
  "المطور",
  "فريق",
];

const RESERVED_TOKENS_RAW = [
  "admin",
  "administrator",
  "moderator",
  "mod",
  "natlu",
  "official",
  "staff",
  "support",
  "system",
  "مشرف",
  "ادمن",
  "الادمن",
  "اداره",
  "الاداره",
  "مدير",
  "رسمي",
  "الدعم",
  "ناتلو",
];

const TEXT_ENCODER = new TextEncoder();

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, X-Admin-Key, X-Device-Id",
  "Access-Control-Expose-Headers": "Retry-After",
  "Cache-Control": "no-store",
};

function json(data, status = 200, extraHeaders = null) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      ...CORS_HEADERS,
      ...(extraHeaders || {}),
    },
  });
}

function rateLimited(retryAfter) {
  const wait = Math.max(1, Math.ceil(retryAfter));
  return json({ error: "rate_limited", retryAfter: wait }, 429, {
    "Retry-After": String(wait),
  });
}

function truncateCodePoints(str, maxLen) {
  return Array.from(str).slice(0, maxLen).join("");
}

function countUrls(text) {
  return (text.match(URL_RE) || []).length;
}

function expandIpv6(addr) {
  let s = addr;
  const v4 = s.match(/(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (v4) {
    const octets = [v4[1], v4[2], v4[3], v4[4]].map(Number);
    if (octets.some((o) => !Number.isInteger(o) || o > 255)) return null;
    const hi = ((octets[0] << 8) | octets[1]).toString(16);
    const lo = ((octets[2] << 8) | octets[3]).toString(16);
    s = `${s.slice(0, s.length - v4[0].length)}${hi}:${lo}`;
  }
  const halves = s.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  let parts;
  if (halves.length === 1) {
    if (head.length !== 8) return null;
    parts = head;
  } else {
    const fill = 8 - head.length - tail.length;
    if (fill < 1) return null;
    parts = [...head, ...Array(fill).fill("0"), ...tail];
  }
  if (parts.length !== 8 || !parts.every((h) => HEXTET_RE.test(h))) return null;
  return parts;
}

// Adapted from Garrul/src/lib/ip-hash.ts (Apache-2.0): normalize IPv6 to /64
// and unwrap IPv4-mapped IPv6 so one household cannot rotate 2^64 bucket keys.
function normalizeIpForHash(ip) {
  const raw = ip
    .trim()
    .toLowerCase()
    .replace(/^\[/, "")
    .replace(/\]$/, "")
    .split("%")[0] || "";
  if (!raw.includes(":")) return raw;
  const parts = expandIpv6(raw);
  if (!parts) return raw;
  if (parts.slice(0, 5).every((h) => h === "0") && parts[5] === "ffff") {
    const hi = Number.parseInt(parts[6], 16);
    const lo = Number.parseInt(parts[7], 16);
    return `${hi >> 8}.${hi & 0xff}.${lo >> 8}.${lo & 0xff}`;
  }
  return `${parts.slice(0, 4).map((h) => Number.parseInt(h, 16).toString(16)).join(":")}::/64`;
}

function cleanText(raw, maxLen, { singleLine = false, stripInvisible = false } = {}) {
  if (typeof raw !== "string") return "";
  let s = raw.replace(/\r\n?/g, "\n").normalize("NFC").replace(CONTROL_AND_BIDI_RE, "");
  s = stripInvisible ? s.replace(DISPLAY_NAME_INVISIBLE_RE, "") : s.replace(BLANK_FILLER_RE, "");
  s = singleLine
    ? s.replace(/[\n\t]+/g, " ").replace(/ {2,}/g, " ")
    : s.replace(/\n{3,}/g, "\n\n");
  return truncateCodePoints(s.trim(), maxLen);
}

function normalizeNameToken(s) {
  // Drop Default_Ignorable_Code_Point before NFKD (Garrul display-name.ts, Apache-2.0)
  // so joiners/variation selectors cannot block decomposition of lookalike accents.
  return s
    .replace(DEFAULT_IGNORABLE_RE, "")
    .normalize("NFKD")
    .toLowerCase()
    .replace(STRIP_MARKS_RE, "")
    .replace(CONFUSABLE_RE, (ch) => CONFUSABLE_MAP[ch] || ch);
}

function toLeetSkeleton(s) {
  return normalizeNameToken(s).replace(LEET_RE, (ch) => LEET_MAP[ch] || ch);
}

const RESERVED_EXACT = new Set(RESERVED_EXACT_RAW.map(normalizeNameToken));
const RESERVED_TOKENS = new Set(RESERVED_TOKENS_RAW.map(normalizeNameToken));
const RESERVED_EXACT_LEET = new Set(RESERVED_EXACT_RAW.map(toLeetSkeleton));
const RESERVED_TOKENS_LEET = new Set(RESERVED_TOKENS_RAW.map(toLeetSkeleton));

function isReservedName(name) {
  const normalized = normalizeNameToken(name);
  const compact = normalized.replace(/[\s._\-|/\\+*]+/g, "");
  if (RESERVED_EXACT.has(compact)) return true;
  const tokens = normalized.split(/[\s._\-|/\\+*]+/).filter(Boolean);
  if (tokens.some((t) => RESERVED_TOKENS.has(t))) return true;

  const leetNorm = toLeetSkeleton(name);
  const leetCompact = leetNorm.replace(/[\s._\-/\\+*]+/g, "");
  if (RESERVED_EXACT_LEET.has(leetCompact)) return true;
  const leetTokens = leetNorm.split(/[\s._\-/\\+*]+/).filter(Boolean);
  return leetTokens.some((t) => RESERVED_TOKENS_LEET.has(t));
}

function clampLimit(raw, fallback) {
  const n = Number.parseInt(raw || "", 10);
  if (!Number.isFinite(n) || n < 1) return fallback;
  return Math.min(n, MAX_LIMIT);
}

async function readJsonBody(request) {
  const cl = Number.parseInt(request.headers.get("content-length") || "0", 10);
  if (Number.isFinite(cl) && cl > MAX_BODY_BYTES) return { error: "payload_too_large" };

  // Stream-cap before parsing (inspired by Garrul/src/lib/body-limit.ts, Apache-2.0)
  // so chunked payloads without Content-Length abort as soon as they exceed MAX_BODY_BYTES.
  let text;
  if (request.body) {
    const reader = request.body.getReader();
    const chunks = [];
    let total = 0;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > MAX_BODY_BYTES) {
          await reader.cancel().catch(() => {});
          return { error: "payload_too_large" };
        }
        chunks.push(value);
      }
    } finally {
      reader.releaseLock();
    }
    const merged = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      merged.set(chunk, offset);
      offset += chunk.byteLength;
    }
    text = TEXT_DECODER.decode(merged);
  } else {
    text = await request.text();
    if (text.length > MAX_BODY_BYTES || TEXT_ENCODER.encode(text).byteLength > MAX_BODY_BYTES) {
      return { error: "payload_too_large" };
    }
  }
  try {
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return { error: "invalid_json" };
    }
    return { data: parsed };
  } catch {
    return { error: "invalid_json" };
  }
}

async function sha256Hex(input) {
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(input))
  );
  let out = "";
  for (let i = 0; i < digest.length; i++) {
    out += digest[i].toString(16).padStart(2, "0");
  }
  return out;
}

async function timingSafeEqual(a, b) {
  const ha = new Uint8Array(await crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(a)));
  const hb = new Uint8Array(await crypto.subtle.digest("SHA-256", TEXT_ENCODER.encode(b)));
  let diff = 0;
  for (let i = 0; i < ha.length; i++) diff |= ha[i] ^ hb[i];
  return diff === 0;
}

function newId() {
  return crypto.randomUUID().replace(/-/g, "").slice(0, 16);
}

function randomSalt() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

function utcDayKey(nowMs) {
  return new Date(nowMs).toISOString().slice(0, 10);
}

function nextUtcMidnightMs(nowMs) {
  const d = new Date(nowMs);
  return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate() + 1);
}

function toBan(row) {
  return {
    id: row.id,
    authorTag: row.author_tag || "",
    hasIpBan: Boolean(row.ip_hash),
    reason: row.reason || "",
    createdAt: row.created_at,
    expiresAt: row.expires_at ?? null,
  };
}

function toPost(row, isMine = false) {
  return {
    id: row.id,
    authorName: row.author_name,
    authorTag: row.author_tag || "",
    body: row.body,
    commentCount: row.comment_count,
    createdAt: row.created_at,
    isMine,
  };
}

function toComment(row, isMine = false) {
  return {
    id: row.id,
    postId: row.post_id,
    authorName: row.author_name,
    authorTag: row.author_tag || "",
    body: row.body,
    createdAt: row.created_at,
    isMine,
  };
}

/**
 * Isolated single-instance SQLite Durable Object for Natlu Community.
 */
export class CommunityBoard extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.ctx = ctx;
    this.env = env;
    this.sql = ctx.storage.sql;
    this.opsCount = 0;
    this.#initSchema();
    this.salt = this.#loadOrCreateSalt();
  }

  #initSchema() {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS author_tags (
        device_id TEXT PRIMARY KEY,
        tag TEXT NOT NULL UNIQUE
      );
      CREATE TABLE IF NOT EXISTS presence (
        device_id TEXT PRIMARY KEY,
        author_tag TEXT NOT NULL DEFAULT '',
        last_seen INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS presence_last_seen_idx ON presence (last_seen);
      CREATE TABLE IF NOT EXISTS posts (
        id TEXT PRIMARY KEY,
        author_name TEXT NOT NULL,
        author_tag TEXT NOT NULL DEFAULT '',
        device_id TEXT NOT NULL,
        ip_hash TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL,
        comment_count INTEGER NOT NULL DEFAULT 0,
        hidden INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS comments (
        id TEXT PRIMARY KEY,
        post_id TEXT NOT NULL,
        author_name TEXT NOT NULL,
        author_tag TEXT NOT NULL DEFAULT '',
        device_id TEXT NOT NULL,
        ip_hash TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL,
        hidden INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS bans (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        author_tag TEXT NOT NULL DEFAULT '',
        ip_hash TEXT NOT NULL DEFAULT '',
        reason TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        expires_at INTEGER
      );
      CREATE TABLE IF NOT EXISTS reports (
        id TEXT PRIMARY KEY,
        target_type TEXT NOT NULL,
        target_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        ip_hash TEXT NOT NULL DEFAULT '',
        reason TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS rate_limits (
        key TEXT PRIMARY KEY,
        expires_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS rate_windows (
        key TEXT PRIMARY KEY,
        count INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
    `);

    this.#ensureColumn("posts", "author_tag", "TEXT NOT NULL DEFAULT ''");
    this.#ensureColumn("comments", "author_tag", "TEXT NOT NULL DEFAULT ''");
    this.#ensureColumn("posts", "ip_hash", "TEXT NOT NULL DEFAULT ''");
    this.#ensureColumn("comments", "ip_hash", "TEXT NOT NULL DEFAULT ''");
    this.#ensureColumn("posts", "hidden", "INTEGER NOT NULL DEFAULT 0");
    this.#ensureColumn("comments", "hidden", "INTEGER NOT NULL DEFAULT 0");
    this.#ensureColumn("reports", "ip_hash", "TEXT NOT NULL DEFAULT ''");

    // Run legacy dedupe scan only once, before idx_reports_dedupe exists.
    const hasDedupeIndex = this.sql
      .exec(
        `SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'idx_reports_dedupe'`
      )
      .toArray().length > 0;
    if (!hasDedupeIndex) {
      this.sql.exec(`
        DELETE FROM reports WHERE rowid NOT IN (
          SELECT MIN(rowid) FROM reports GROUP BY target_type, target_id, device_id
        );
      `);
    }
    this.sql.exec(`
      CREATE INDEX IF NOT EXISTS idx_posts_new ON posts (created_at DESC, id DESC);
      CREATE INDEX IF NOT EXISTS idx_posts_device ON posts (device_id, created_at DESC, id DESC);
      CREATE INDEX IF NOT EXISTS idx_comments_post_cursor ON comments (post_id, created_at ASC, id ASC);
      CREATE UNIQUE INDEX IF NOT EXISTS idx_reports_dedupe ON reports (target_type, target_id, device_id);
      CREATE INDEX IF NOT EXISTS idx_reports_created ON reports (created_at DESC, id DESC);
      CREATE INDEX IF NOT EXISTS idx_rate_limits_exp ON rate_limits (expires_at);
      CREATE INDEX IF NOT EXISTS idx_rate_windows_exp ON rate_windows (expires_at);
      CREATE INDEX IF NOT EXISTS idx_bans_device ON bans (device_id);
      CREATE INDEX IF NOT EXISTS idx_bans_ip ON bans (ip_hash);
      CREATE INDEX IF NOT EXISTS idx_bans_exp ON bans (expires_at);
    `);
  }

  #ensureColumn(table, column, definition) {
    const cols = this.sql.exec(`PRAGMA table_info(${table})`).toArray();
    if (!cols.some((c) => c.name === column)) {
      this.sql.exec(`ALTER TABLE ${table} ADD COLUMN ${column} ${definition}`);
    }
  }

  #loadOrCreateSalt() {
    const existing = this.sql
      .exec(`SELECT value FROM meta WHERE key = 'hash_salt'`)
      .toArray();
    if (existing.length > 0 && existing[0].value) return existing[0].value;
    const salt = randomSalt();
    this.sql.exec(
      `INSERT OR IGNORE INTO meta (key, value) VALUES ('hash_salt', ?)`,
      salt
    );
    const saved = this.sql
      .exec(`SELECT value FROM meta WHERE key = 'hash_salt'`)
      .toArray();
    return saved.length > 0 ? saved[0].value : salt;
  }

  #maybePruneRateTables(now) {
    this.opsCount = (this.opsCount + 1) % 50;
    if (this.opsCount !== 0) return;
    this.sql.exec(`DELETE FROM rate_limits WHERE expires_at <= ?`, now);
    this.sql.exec(`DELETE FROM rate_windows WHERE expires_at <= ?`, now);
    this.sql.exec(
      `DELETE FROM bans WHERE expires_at IS NOT NULL AND expires_at <= ?`,
      now
    );
  }

  #isBanned(deviceId, ipHash, now = Date.now()) {
    if (deviceId) {
      const devRows = this.sql
        .exec(
          `SELECT 1 FROM bans
           WHERE device_id = ? AND (expires_at IS NULL OR expires_at > ?)
           LIMIT 1`,
          deviceId,
          now
        )
        .toArray();
      if (devRows.length > 0) return true;
    }
    if (ipHash) {
      const ipRows = this.sql
        .exec(
          `SELECT 1 FROM bans
           WHERE ip_hash = ? AND (expires_at IS NULL OR expires_at > ?)
           LIMIT 1`,
          ipHash,
          now
        )
        .toArray();
      if (ipRows.length > 0) return true;
    }
    return false;
  }

  #checkCooldown(key, windowMs, now = Date.now()) {
    this.#maybePruneRateTables(now);
    const rows = this.sql
      .exec(`SELECT expires_at FROM rate_limits WHERE key = ?`, key)
      .toArray();
    if (rows.length > 0 && rows[0].expires_at > now) {
      return Math.ceil((rows[0].expires_at - now) / 1000);
    }
    this.sql.exec(
      `INSERT INTO rate_limits (key, expires_at)
       VALUES (?, ?)
       ON CONFLICT(key) DO UPDATE SET expires_at = excluded.expires_at`,
      key,
      now + windowMs
    );
    return 0;
  }

  #peekWindow(key, maxCount, now = Date.now()) {
    const rows = this.sql
      .exec(`SELECT count, expires_at FROM rate_windows WHERE key = ?`, key)
      .toArray();
    if (rows.length === 0 || rows[0].expires_at <= now) return 0;
    if (rows[0].count >= maxCount) {
      return Math.ceil((rows[0].expires_at - now) / 1000);
    }
    return 0;
  }

  #consumeWindow(key, maxCount, windowMs, now = Date.now()) {
    this.#maybePruneRateTables(now);
    const rows = this.sql
      .exec(`SELECT count, expires_at FROM rate_windows WHERE key = ?`, key)
      .toArray();
    if (rows.length === 0 || rows[0].expires_at <= now) {
      this.sql.exec(
        `INSERT INTO rate_windows (key, count, expires_at)
         VALUES (?, 1, ?)
         ON CONFLICT(key) DO UPDATE SET count = 1, expires_at = excluded.expires_at`,
        key,
        now + windowMs
      );
      return 0;
    }
    if (rows[0].count >= maxCount) {
      return Math.ceil((rows[0].expires_at - now) / 1000);
    }
    this.sql.exec(
      `UPDATE rate_windows SET count = count + 1 WHERE key = ?`,
      key
    );
    return 0;
  }

  #clearWindow(key) {
    this.sql.exec(`DELETE FROM rate_windows WHERE key = ?`, key);
  }

  #peekCooldown(key, now = Date.now()) {
    const rows = this.sql
      .exec(`SELECT expires_at FROM rate_limits WHERE key = ?`, key)
      .toArray();
    if (rows.length > 0 && rows[0].expires_at > now) {
      return Math.ceil((rows[0].expires_at - now) / 1000);
    }
    return 0;
  }

  async #dupBodyKeys(scope, body, deviceId, ipHash) {
    const normalized = body
      .replace(INVISIBLE_FILLER_RE, "")
      .toLowerCase()
      .replace(/\s+/g, " ")
      .trim();
    const bodyHash = (await sha256Hex(`${this.salt}:dup:${scope}:${normalized}`)).slice(0, 24);
    const keys = [`dup:${scope}:dev:${deviceId}:${bodyHash}`];
    if (ipHash) keys.push(`dup:${scope}:ip:${ipHash}:${bodyHash}`);
    return keys;
  }

  async #authorTag(deviceId) {
    const existing = this.sql
      .exec(`SELECT tag FROM author_tags WHERE device_id = ?`, deviceId)
      .toArray();
    if (existing.length > 0 && existing[0].tag) return existing[0].tag;

    for (let attempt = 0; attempt < 64; attempt++) {
      const seed =
        attempt === 0
          ? `${this.salt}:tag:${deviceId}`
          : `${this.salt}:tag:${deviceId}:${attempt}`;
      const hex = await sha256Hex(seed);
      // Start at 6 hex chars (16.7M space) and grow if a collision streak occurs.
      // SQLite UNIQUE constraint guarantees zero collisions across all users.
      const len = Math.min(16, 6 + Math.floor(attempt / 4) * 2);
      const candidate = hex.slice(0, len);
      this.sql.exec(
        `INSERT OR IGNORE INTO author_tags (device_id, tag) VALUES (?, ?)`,
        deviceId,
        candidate
      );
      const saved = this.sql
        .exec(`SELECT tag FROM author_tags WHERE device_id = ?`, deviceId)
        .toArray();
      if (saved.length > 0 && saved[0].tag) return saved[0].tag;
    }
    throw new Error("author_tag_allocation_failed");
  }

  async #clientIpHash(request) {
    const ip = (request.headers.get("CF-Connecting-IP") || "").trim();
    if (!ip) return "";
    return (await sha256Hex(`${this.salt}:ip:${normalizeIpForHash(ip)}`)).slice(0, 32);
  }

  #enforceRateChecks({
    cooldownKey,
    cooldownMs,
    graceKey,
    graceCostMs,
    graceMs,
    ipKey,
    ipLimit,
    ipHourlyKey,
    ipHourlyLimit,
    ipDailyKey,
    ipDailyLimit,
    devWindowKey,
    devWindowLimit,
    globalPrefix,
    globalMax,
    now = Date.now(),
  }) {
    // Peek everything once before committing so a rejected request neither burns
    // looser quotas nor re-SELECTs the same SQLite rows.
    if (cooldownKey) {
      const rows = this.sql
        .exec(`SELECT expires_at FROM rate_limits WHERE key = ?`, cooldownKey)
        .toArray();
      if (rows.length > 0 && rows[0].expires_at > now) {
        return Math.ceil((rows[0].expires_at - now) / 1000);
      }
    }

    let graceNext = 0;
    if (graceKey) {
      const rows = this.sql
        .exec(`SELECT expires_at FROM rate_limits WHERE key = ?`, graceKey)
        .toArray();
      const current = rows.length > 0 ? Math.max(now, rows[0].expires_at) : now;
      graceNext = current + graceCostMs;
      const cooldownMsLeft = graceNext - now - graceMs;
      if (cooldownMsLeft > 0) return Math.ceil(cooldownMsLeft / 1000);
    }

    const dayKey = globalPrefix ? `global:${globalPrefix}:${utcDayKey(now)}` : null;
    const windows = [
      devWindowKey && devWindowLimit ? { key: devWindowKey, limit: devWindowLimit } : null,
      ipKey && ipLimit ? { key: ipKey, limit: ipLimit } : null,
      ipHourlyKey && ipHourlyLimit ? { key: ipHourlyKey, limit: ipHourlyLimit } : null,
      ipDailyKey && ipDailyLimit ? { key: ipDailyKey, limit: ipDailyLimit } : null,
      dayKey && globalMax
        ? { key: dayKey, limit: { max: globalMax, windowMs: DAY_WINDOW_MS, utcDay: true } }
        : null,
    ].filter(Boolean);

    for (const entry of windows) {
      const rows = this.sql
        .exec(`SELECT count, expires_at FROM rate_windows WHERE key = ?`, entry.key)
        .toArray();
      const row = rows.length > 0 && rows[0].expires_at > now ? rows[0] : null;
      if (row && row.count >= entry.limit.max) {
        return Math.ceil((row.expires_at - now) / 1000);
      }
      entry.row = row;
    }

    this.#maybePruneRateTables(now);
    if (cooldownKey) {
      this.sql.exec(
        `INSERT INTO rate_limits (key, expires_at)
         VALUES (?, ?)
         ON CONFLICT(key) DO UPDATE SET expires_at = excluded.expires_at`,
        cooldownKey,
        now + cooldownMs
      );
    }
    if (graceKey) {
      this.sql.exec(
        `INSERT INTO rate_limits (key, expires_at)
         VALUES (?, ?)
         ON CONFLICT(key) DO UPDATE SET expires_at = excluded.expires_at`,
        graceKey,
        graceNext
      );
    }
    for (const entry of windows) {
      if (!entry.row) {
        const expiresAt = entry.limit.utcDay
          ? nextUtcMidnightMs(now)
          : now + entry.limit.windowMs;
        this.sql.exec(
          `INSERT INTO rate_windows (key, count, expires_at)
           VALUES (?, 1, ?)
           ON CONFLICT(key) DO UPDATE SET count = 1, expires_at = excluded.expires_at`,
          entry.key,
          expiresAt
        );
      } else {
        this.sql.exec(
          `UPDATE rate_windows SET count = count + 1 WHERE key = ?`,
          entry.key
        );
      }
    }
    return 0;
  }

  // Device IDs travel in the X-Device-Id header only: URLs are logged by
  // proxies and CDNs, so a query parameter would leak them into access logs.
  #requestDeviceId(request) {
    const raw = (request.headers.get("X-Device-Id") || "").trim();
    return DEVICE_ID_RE.test(raw) ? raw : "";
  }

  // Allows admin deletion (X-Admin-Key, keeping brute-force throttle intact)
  // OR owner self-deletion (matching X-Device-Id header; adapted from twikoo, MIT).
  async #authorizeDelete(request, table, targetId) {
    if (request.headers.has("X-Admin-Key")) {
      const denied = await this.#requireAdmin(request);
      if (denied) return { denied };
      return { denied: null };
    }
    const deviceId = this.#requestDeviceId(request);
    if (!deviceId) {
      return { denied: json({ error: "invalid_device_id" }, 400) };
    }
    const ipHash = await this.#clientIpHash(request);
    const wait = this.#enforceRateChecks({
      devWindowKey: `delete:dev:${deviceId}`,
      devWindowLimit: DEV_DELETE_LIMIT,
      ipKey: ipHash ? `delete:ip:${ipHash}` : null,
      ipLimit: IP_DELETE_LIMIT,
    });
    if (wait > 0) return { denied: rateLimited(wait) };

    const rows = this.sql
      .exec(`SELECT device_id FROM ${table} WHERE id = ?`, targetId)
      .toArray();
    if (rows.length === 0) {
      return {
        denied: json(
          { error: table === "posts" ? "post_not_found" : "comment_not_found" },
          404
        ),
      };
    }
    if (!(await timingSafeEqual(rows[0].device_id, deviceId))) {
      return { denied: json({ error: "forbidden" }, 403) };
    }
    return { denied: null };
  }

  async #requireAdmin(request) {
    const configured = this.env.COMMUNITY_ADMIN_KEY;
    if (!configured || typeof configured !== "string") {
      return json({ error: "admin_not_configured" }, 503);
    }
    const ipHash = (await this.#clientIpHash(request)) || "noip";
    const failKey = `adminfail:ip:${ipHash}`;
    const blocked = this.#peekWindow(failKey, ADMIN_FAIL_LIMIT.max);
    if (blocked > 0) {
      return rateLimited(blocked);
    }

    const provided = request.headers.get("X-Admin-Key") || "";
    if (!provided || !(await timingSafeEqual(provided, configured))) {
      this.#consumeWindow(failKey, ADMIN_FAIL_LIMIT.max, ADMIN_FAIL_LIMIT.windowMs);
      return json({ error: "unauthorized" }, 401);
    }
    this.#clearWindow(failKey);
    return null;
  }

  async fetch(request) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    try {
      const url = new URL(request.url);
      const path = url.pathname;
      const method = request.method;

      if (path === "/community/posts" && method === "GET") {
        return await this.#listPosts(request, url);
      }
      if (path === "/community/posts" && method === "POST") {
        return await this.#createPost(request);
      }

      const commentsMatch = path.match(/^\/community\/posts\/([a-zA-Z0-9_-]{6,64})\/comments$/);
      if (commentsMatch) {
        const postId = commentsMatch[1];
        if (method === "GET") return await this.#listComments(request, postId, url);
        if (method === "POST") return await this.#createComment(postId, request);
      }

      if (path === "/community/report" && method === "POST") {
        return await this.#report(request);
      }

      if (path === "/community/presence" && method === "POST") {
        return await this.#heartbeat(request);
      }
      if (path === "/community/presence" && method === "GET") {
        return await this.#listPresence(request, url);
      }

      if (path === "/community/admin/reports" && method === "GET") {
        const denied = await this.#requireAdmin(request);
        if (denied) return denied;
        return this.#listReports(url);
      }

      if (path === "/community/admin/bans" && method === "GET") {
        const denied = await this.#requireAdmin(request);
        if (denied) return denied;
        return this.#listBans();
      }

      if (path === "/community/admin/ban" && method === "POST") {
        const denied = await this.#requireAdmin(request);
        if (denied) return denied;
        return await this.#banUser(request);
      }

      const unbanMatch = path.match(/^\/community\/admin\/bans\/([a-zA-Z0-9_-]{6,64})$/);
      if (unbanMatch && method === "DELETE") {
        const denied = await this.#requireAdmin(request);
        if (denied) return denied;
        return this.#unbanUser(unbanMatch[1]);
      }

      const unhideMatch = path.match(/^\/community\/admin\/(posts|comments)\/([a-zA-Z0-9_-]{6,64})\/unhide$/);
      if (unhideMatch && method === "POST") {
        const denied = await this.#requireAdmin(request);
        if (denied) return denied;
        return this.#unhideTarget(unhideMatch[1], unhideMatch[2]);
      }

      const delPostMatch = path.match(/^\/community\/posts\/([a-zA-Z0-9_-]{6,64})$/);
      if (delPostMatch && method === "DELETE") {
        const { denied } = await this.#authorizeDelete(request, "posts", delPostMatch[1]);
        if (denied) return denied;
        return this.#deletePost(delPostMatch[1]);
      }

      const delCommentMatch = path.match(/^\/community\/comments\/([a-zA-Z0-9_-]{6,64})$/);
      if (delCommentMatch && method === "DELETE") {
        const { denied } = await this.#authorizeDelete(request, "comments", delCommentMatch[1]);
        if (denied) return denied;
        return this.#deleteComment(delCommentMatch[1]);
      }

      return json({ error: "not_found" }, 404);
    } catch {
      return json({ error: "internal_error" }, 500);
    }
  }

  async #checkReadLimit(request, deviceId = "") {
    const ipHash = await this.#clientIpHash(request);
    if (ipHash) {
      const wait = this.#consumeWindow(`read:ip:${ipHash}`, IP_READ_LIMIT.max, IP_READ_LIMIT.windowMs);
      if (wait > 0) return rateLimited(wait);
    }
    // Clients whose IP is hidden (some proxies strip CF-Connecting-IP) still
    // get a device-keyed cap, so reads can never be unlimited.
    if (deviceId) {
      const wait = this.#consumeWindow(`read:dev:${deviceId}`, DEV_READ_LIMIT.max, DEV_READ_LIMIT.windowMs);
      if (wait > 0) return rateLimited(wait);
    }
    return null;
  }

  // Presence: a lightweight heartbeat so the app can show who is online.
  // Only the online COUNT and the status of tags the caller already knows
  // (post authors) are returned, never the full list of connected devices.
  async #heartbeat(request) {
    const deviceId = this.#requestDeviceId(request);
    if (!deviceId) return json({ error: "invalid_device_id" }, 400);

    const ipHash = await this.#clientIpHash(request);
    const ipWait = ipHash
      ? this.#consumeWindow(`presence:ip:${ipHash}`, PRESENCE_LIMIT.max, PRESENCE_LIMIT.windowMs)
      : 0;
    if (ipWait > 0) return rateLimited(ipWait);
    const devWait = this.#consumeWindow(`presence:dev:${deviceId}`, PRESENCE_LIMIT.max, PRESENCE_LIMIT.windowMs);
    if (devWait > 0) return rateLimited(devWait);

    const now = Date.now();
    let tag = "";
    try {
      tag = await this.#authorTag(deviceId);
    } catch {
      // A device with no tag yet is still present; it just shows no badge.
    }
    this.sql.exec(
      `INSERT INTO presence (device_id, author_tag, last_seen) VALUES (?, ?, ?)
       ON CONFLICT (device_id) DO UPDATE SET author_tag = excluded.author_tag, last_seen = excluded.last_seen`,
      deviceId,
      tag,
      now
    );
    this.sql.exec(`DELETE FROM presence WHERE last_seen < ?`, now - PRESENCE_TTL_MS);

    const row = this.sql.exec(`SELECT COUNT(*) AS c FROM presence`).toArray();
    return json({ ok: true, online: row[0]?.c ?? 0, windowMs: ONLINE_WINDOW_MS });
  }

  async #listPresence(request, url) {
    const deviceId = this.#requestDeviceId(request);
    const limited = await this.#checkReadLimit(request, deviceId);
    if (limited) return limited;

    const cutoff = Date.now() - ONLINE_WINDOW_MS;
    const rawTags = (url.searchParams.get("tags") || "").split(",");
    const wanted = [...new Set(rawTags.map((t) => t.trim().toLowerCase()))]
      .filter((t) => AUTHOR_TAG_RE.test(t))
      .slice(0, 50);

    const onlineTags = new Set();
    if (wanted.length > 0) {
      for (const row of this.sql
        .exec(`SELECT DISTINCT author_tag FROM presence WHERE last_seen >= ?`, cutoff)
        .toArray()) {
        if (row.author_tag) onlineTags.add(row.author_tag);
      }
    }
    const countRows = this.sql.exec(`SELECT COUNT(*) AS c FROM presence`).toArray();
    return json({
      online: wanted.filter((t) => onlineTags.has(t)),
      count: countRows[0]?.c ?? 0,
      windowMs: ONLINE_WINDOW_MS,
    });
  }

  async #listPosts(request, url) {
    const deviceId = this.#requestDeviceId(request, url);
    const limited = await this.#checkReadLimit(request, deviceId);
    if (limited) return limited;
    const mine = url.searchParams.get("mine") === "1";
    const limit = clampLimit(url.searchParams.get("limit"), DEFAULT_POST_LIMIT);
    const cursor = url.searchParams.get("cursor") || "";
    if (mine && !deviceId) return json({ error: "invalid_device_id" }, 400);
    const fetchCount = limit + 1;
    const m = cursor.match(CURSOR_TIME_ID_RE);

    let rows;
    if (mine) {
      if (m) {
        const ct = Number(m[1]);
        const cid = m[2];
        rows = this.sql
          .exec(
            `SELECT id, author_name, author_tag, device_id, body, comment_count, created_at
             FROM posts
             WHERE hidden = 0 AND device_id = ? AND (created_at < ? OR (created_at = ? AND id < ?))
             ORDER BY created_at DESC, id DESC
             LIMIT ?`,
            deviceId,
            ct,
            ct,
            cid,
            fetchCount
          )
          .toArray();
      } else {
        rows = this.sql
          .exec(
            `SELECT id, author_name, author_tag, device_id, body, comment_count, created_at
             FROM posts
             WHERE hidden = 0 AND device_id = ?
             ORDER BY created_at DESC, id DESC
             LIMIT ?`,
            deviceId,
            fetchCount
          )
          .toArray();
      }
    } else if (m) {
      const ct = Number(m[1]);
      const cid = m[2];
      rows = this.sql
        .exec(
          `SELECT id, author_name, author_tag, device_id, body, comment_count, created_at
           FROM posts
           WHERE hidden = 0 AND (created_at < ? OR (created_at = ? AND id < ?))
           ORDER BY created_at DESC, id DESC
           LIMIT ?`,
          ct,
          ct,
          cid,
          fetchCount
        )
        .toArray();
    } else {
      rows = this.sql
        .exec(
          `SELECT id, author_name, author_tag, device_id, body, comment_count, created_at
           FROM posts
           WHERE hidden = 0
           ORDER BY created_at DESC, id DESC
           LIMIT ?`,
          fetchCount
        )
        .toArray();
    }

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    let nextCursor = null;
    if (hasMore && page.length > 0) {
      const last = page[page.length - 1];
      nextCursor = `${last.created_at}_${last.id}`;
    }

    return json({
      posts: page.map((r) => toPost(r, Boolean(deviceId && r.device_id === deviceId))),
      nextCursor,
    });
  }

  async #createPost(request) {
    const parsed = await readJsonBody(request);
    if (parsed.error) return json({ error: parsed.error }, parsed.error === "payload_too_large" ? 413 : 400);

    const authorName = cleanText(parsed.data.authorName, MAX_NAME_LEN, {
      singleLine: true,
      stripInvisible: true,
    });
    const body = cleanText(parsed.data.body, MAX_POST_LEN);
    const deviceId = typeof parsed.data.deviceId === "string" ? parsed.data.deviceId.trim() : "";

    if (!DEVICE_ID_RE.test(deviceId)) return json({ error: "invalid_device_id" }, 400);
    if (!authorName || !HAS_LETTER_OR_DIGIT_RE.test(authorName)) {
      return json({ error: "name_required" }, 400);
    }
    if (isReservedName(authorName)) return json({ error: "reserved_name" }, 400);
    if (!body) return json({ error: "body_required" }, 400);
    if (countUrls(body) > MAX_URLS) return json({ error: "too_many_links" }, 400);

    const ipHash = await this.#clientIpHash(request);
    const now = Date.now();
    if (this.#isBanned(deviceId, ipHash, now)) {
      return json({ error: "banned" }, 403);
    }
    const dupKeys = await this.#dupBodyKeys("post", body, deviceId, ipHash);
    for (const k of dupKeys) {
      if (this.#peekCooldown(k, now) > 0) return json({ error: "duplicate_content" }, 409);
    }
    const day = utcDayKey(now);
    const wait = this.#enforceRateChecks({
      cooldownKey: `post:dev:${deviceId}`,
      cooldownMs: POST_COOLDOWN_MS,
      devWindowKey: `post:dev:day:${deviceId}:${day}`,
      devWindowLimit: DEV_POST_DAILY_LIMIT,
      ipKey: ipHash ? `post:ip:${ipHash}` : null,
      ipLimit: IP_POST_LIMIT,
      ipHourlyKey: ipHash ? `post:ip:hr:${ipHash}` : null,
      ipHourlyLimit: IP_POST_HOURLY_LIMIT,
      ipDailyKey: ipHash ? `post:ip:day:${ipHash}:${day}` : null,
      ipDailyLimit: IP_POST_DAILY_LIMIT,
      globalPrefix: "posts",
      globalMax: GLOBAL_DAILY_POSTS,
      now,
    });
    if (wait > 0) return rateLimited(wait);
    for (const k of dupKeys) this.#checkCooldown(k, DUP_BODY_WINDOW_MS, now);

    const id = newId();
    const createdAt = Date.now();
    const authorTag = await this.#authorTag(deviceId);
    this.sql.exec(
      `INSERT INTO posts (id, author_name, author_tag, device_id, ip_hash, body, comment_count, created_at)
       VALUES (?, ?, ?, ?, ?, ?, 0, ?)`,
      id,
      authorName,
      authorTag,
      deviceId,
      ipHash,
      body,
      createdAt
    );

    return json(
      {
        post: {
          id,
          authorName,
          authorTag,
          body,
          commentCount: 0,
          createdAt,
          isMine: true,
        },
      },
      201
    );
  }

  async #listComments(request, postId, url) {
    const deviceId = this.#requestDeviceId(request, url);
    const limited = await this.#checkReadLimit(request, deviceId);
    if (limited) return limited;
    const post = this.sql
      .exec(`SELECT id FROM posts WHERE id = ? AND hidden = 0`, postId)
      .toArray();
    if (post.length === 0) return json({ error: "post_not_found" }, 404);

    const limit = clampLimit(url.searchParams.get("limit"), DEFAULT_COMMENT_LIMIT);
    const cursor = url.searchParams.get("cursor") || "";
    const fetchCount = limit + 1;
    const m = cursor.match(CURSOR_TIME_ID_RE);

    const rows = m
      ? this.sql
          .exec(
            `SELECT id, post_id, author_name, author_tag, device_id, body, created_at
             FROM comments
             WHERE post_id = ? AND hidden = 0 AND (created_at > ? OR (created_at = ? AND id > ?))
             ORDER BY created_at ASC, id ASC
             LIMIT ?`,
            postId,
            Number(m[1]),
            Number(m[1]),
            m[2],
            fetchCount
          )
          .toArray()
      : this.sql
          .exec(
            `SELECT id, post_id, author_name, author_tag, device_id, body, created_at
             FROM comments
             WHERE post_id = ? AND hidden = 0
             ORDER BY created_at ASC, id ASC
             LIMIT ?`,
            postId,
            fetchCount
          )
          .toArray();

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    const last = hasMore && page.length > 0 ? page[page.length - 1] : null;
    const nextCursor = last ? `${last.created_at}_${last.id}` : null;

    return json({
      comments: page.map((r) => toComment(r, Boolean(deviceId && r.device_id === deviceId))),
      nextCursor,
    });
  }

  async #createComment(postId, request) {
    const parsed = await readJsonBody(request);
    if (parsed.error) return json({ error: parsed.error }, parsed.error === "payload_too_large" ? 413 : 400);

    const authorName = cleanText(parsed.data.authorName, MAX_NAME_LEN, {
      singleLine: true,
      stripInvisible: true,
    });
    const body = cleanText(parsed.data.body, MAX_COMMENT_LEN);
    const deviceId = typeof parsed.data.deviceId === "string" ? parsed.data.deviceId.trim() : "";

    if (!DEVICE_ID_RE.test(deviceId)) return json({ error: "invalid_device_id" }, 400);
    if (!authorName || !HAS_LETTER_OR_DIGIT_RE.test(authorName)) {
      return json({ error: "name_required" }, 400);
    }
    if (isReservedName(authorName)) return json({ error: "reserved_name" }, 400);
    if (!body) return json({ error: "body_required" }, 400);
    if (countUrls(body) > MAX_URLS) return json({ error: "too_many_links" }, 400);

    const ipHash = await this.#clientIpHash(request);
    const now = Date.now();
    if (this.#isBanned(deviceId, ipHash, now)) {
      return json({ error: "banned" }, 403);
    }
    const post = this.sql
      .exec(`SELECT id FROM posts WHERE id = ? AND hidden = 0`, postId)
      .toArray();
    if (post.length === 0) return json({ error: "post_not_found" }, 404);

    const dupKeys = await this.#dupBodyKeys(`comment:${postId}`, body, deviceId, ipHash);
    for (const k of dupKeys) {
      if (this.#peekCooldown(k, now) > 0) return json({ error: "duplicate_content" }, 409);
    }
    const day = utcDayKey(now);
    const wait = this.#enforceRateChecks({
      graceKey: `comment:dev:${deviceId}`,
      graceCostMs: COMMENT_COOLDOWN_MS,
      graceMs: COMMENT_GRACE_MS,
      devWindowKey: `comment:dev:day:${deviceId}:${day}`,
      devWindowLimit: DEV_COMMENT_DAILY_LIMIT,
      ipKey: ipHash ? `comment:ip:${ipHash}` : null,
      ipLimit: IP_COMMENT_LIMIT,
      ipHourlyKey: ipHash ? `comment:ip:hr:${ipHash}` : null,
      ipHourlyLimit: IP_COMMENT_HOURLY_LIMIT,
      ipDailyKey: ipHash ? `comment:ip:day:${ipHash}:${day}` : null,
      ipDailyLimit: IP_COMMENT_DAILY_LIMIT,
      globalPrefix: "comments",
      globalMax: GLOBAL_DAILY_COMMENTS,
      now,
    });
    if (wait > 0) return rateLimited(wait);
    for (const k of dupKeys) this.#checkCooldown(k, DUP_BODY_WINDOW_MS, now);

    const id = newId();
    const createdAt = Date.now();
    const authorTag = await this.#authorTag(deviceId);
    let commentCount = 0;
    let postGone = false;

    this.ctx.storage.transactionSync(() => {
      // Re-check inside the transaction in case the post was deleted/hidden during awaits.
      const currentPost = this.sql
        .exec(`SELECT id FROM posts WHERE id = ? AND hidden = 0`, postId)
        .toArray();
      if (currentPost.length === 0) {
        postGone = true;
        return;
      }
      this.sql.exec(
        `INSERT INTO comments (id, post_id, author_name, author_tag, device_id, ip_hash, body, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        id,
        postId,
        authorName,
        authorTag,
        deviceId,
        ipHash,
        body,
        createdAt
      );
      this.sql.exec(
        `UPDATE posts SET comment_count = comment_count + 1 WHERE id = ?`,
        postId
      );
      const updated = this.sql
        .exec(`SELECT comment_count FROM posts WHERE id = ?`, postId)
        .toArray();
      commentCount = updated.length > 0 ? updated[0].comment_count : 0;
    });
    if (postGone) return json({ error: "post_not_found" }, 404);

    return json(
      {
        comment: { id, postId, authorName, authorTag, body, createdAt, isMine: true },
        commentCount,
      },
      201
    );
  }

  async #report(request) {
    const parsed = await readJsonBody(request);
    if (parsed.error) return json({ error: parsed.error }, parsed.error === "payload_too_large" ? 413 : 400);

    const targetType = parsed.data.targetType === "comment" ? "comment" : parsed.data.targetType === "post" ? "post" : "";
    const targetId = typeof parsed.data.targetId === "string" ? parsed.data.targetId.trim() : "";
    const deviceId = typeof parsed.data.deviceId === "string" ? parsed.data.deviceId.trim() : "";
    const reason = cleanText(parsed.data.reason, MAX_REASON_LEN) || "inappropriate";

    if (!targetType) return json({ error: "invalid_target_type" }, 400);
    if (!TARGET_ID_RE.test(targetId)) return json({ error: "invalid_target_id" }, 400);
    if (!DEVICE_ID_RE.test(deviceId)) return json({ error: "invalid_device_id" }, 400);

    const ipHash = await this.#clientIpHash(request);
    const now = Date.now();
    if (this.#isBanned(deviceId, ipHash, now)) {
      return json({ error: "banned" }, 403);
    }

    const targetTable = targetType === "post" ? "posts" : "comments";
    const exists = this.sql.exec(`SELECT id FROM ${targetTable} WHERE id = ?`, targetId).toArray();
    if (exists.length === 0) {
      return json({ error: targetType === "post" ? "post_not_found" : "comment_not_found" }, 404);
    }

    const existingReport = this.sql
      .exec(
        `SELECT id FROM reports WHERE target_type = ? AND target_id = ? AND device_id = ?`,
        targetType,
        targetId,
        deviceId
      )
      .toArray();
    if (existingReport.length > 0) {
      return json({ ok: true, id: existingReport[0].id, duplicate: true });
    }

    const wait = this.#enforceRateChecks({
      cooldownKey: `report:dev:${deviceId}`,
      cooldownMs: REPORT_COOLDOWN_MS,
      ipKey: ipHash ? `report:ip:${ipHash}` : null,
      ipLimit: IP_REPORT_LIMIT,
      globalPrefix: "reports",
      globalMax: GLOBAL_DAILY_REPORTS,
      now,
    });
    if (wait > 0) return rateLimited(wait);

    const id = newId();
    let targetGone = false;
    let savedId = id;
    let duplicate = false;
    let autoHidden = false;
    this.ctx.storage.transactionSync(() => {
      // Re-check inside the transaction in case the target was deleted during awaits.
      const stillExists = this.sql
        .exec(`SELECT id FROM ${targetTable} WHERE id = ?`, targetId)
        .toArray();
      if (stillExists.length === 0) {
        targetGone = true;
        return;
      }
      this.sql.exec(
        `INSERT OR IGNORE INTO reports (id, target_type, target_id, device_id, ip_hash, reason, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        id,
        targetType,
        targetId,
        deviceId,
        ipHash,
        reason,
        Date.now()
      );
      const saved = this.sql
        .exec(
          `SELECT id FROM reports WHERE target_type = ? AND target_id = ? AND device_id = ?`,
          targetType,
          targetId,
          deviceId
        )
        .toArray();
      savedId = saved.length > 0 ? saved[0].id : id;
      if (savedId !== id) {
        duplicate = true;
        return;
      }
      // Auto-hide once enough distinct reporter IPs (or devices if no IP header) flag it.
      const distinctRows = this.sql
        .exec(
          `SELECT COUNT(DISTINCT COALESCE(NULLIF(ip_hash, ''), device_id)) AS n
           FROM reports WHERE target_type = ? AND target_id = ?`,
          targetType,
          targetId
        )
        .toArray();
      autoHidden = (distinctRows[0]?.n || 0) >= AUTO_HIDE_REPORTS;
      if (autoHidden) {
        this.sql.exec(`UPDATE ${targetTable} SET hidden = 1 WHERE id = ?`, targetId);
      }
    });
    if (targetGone) {
      return json({ error: targetType === "post" ? "post_not_found" : "comment_not_found" }, 404);
    }
    if (duplicate) {
      return json({ ok: true, id: savedId, duplicate: true });
    }
    return json({ ok: true, id: savedId, autoHidden }, 201);
  }

  #listReports(url) {
    const limit = clampLimit(url.searchParams.get("limit"), DEFAULT_REPORT_LIMIT);
    const cursor = url.searchParams.get("cursor") || "";
    const fetchCount = limit + 1;
    const m = cursor.match(CURSOR_TIME_ID_RE);

    const rows = m
      ? this.sql
          .exec(
            `SELECT r.id, r.target_type, r.target_id, r.reason, r.created_at,
                    COALESCE(p.author_name, c.author_name, '') AS author_name,
                    COALESCE(p.author_tag, c.author_tag, '') AS author_tag,
                    COALESCE(p.body, c.body, '') AS body,
                    COALESCE(p.hidden, c.hidden, 0) AS hidden,
                    c.post_id AS parent_post_id
             FROM reports r
             LEFT JOIN posts p ON r.target_type = 'post' AND r.target_id = p.id
             LEFT JOIN comments c ON r.target_type = 'comment' AND r.target_id = c.id
             WHERE r.created_at < ? OR (r.created_at = ? AND r.id < ?)
             ORDER BY r.created_at DESC, r.id DESC
             LIMIT ?`,
            Number(m[1]),
            Number(m[1]),
            m[2],
            fetchCount
          )
          .toArray()
      : this.sql
          .exec(
            `SELECT r.id, r.target_type, r.target_id, r.reason, r.created_at,
                    COALESCE(p.author_name, c.author_name, '') AS author_name,
                    COALESCE(p.author_tag, c.author_tag, '') AS author_tag,
                    COALESCE(p.body, c.body, '') AS body,
                    COALESCE(p.hidden, c.hidden, 0) AS hidden,
                    c.post_id AS parent_post_id
             FROM reports r
             LEFT JOIN posts p ON r.target_type = 'post' AND r.target_id = p.id
             LEFT JOIN comments c ON r.target_type = 'comment' AND r.target_id = c.id
             ORDER BY r.created_at DESC, r.id DESC
             LIMIT ?`,
            fetchCount
          )
          .toArray();

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    const last = hasMore && page.length > 0 ? page[page.length - 1] : null;
    const nextCursor = last ? `${last.created_at}_${last.id}` : null;

    return json({
      reports: page.map((r) => ({
        id: r.id,
        targetType: r.target_type,
        targetId: r.target_id,
        postId: r.parent_post_id || (r.target_type === "post" ? r.target_id : null),
        authorName: r.author_name,
        authorTag: r.author_tag,
        bodyPreview: truncateCodePoints(r.body || "", PREVIEW_LEN),
        hidden: Boolean(r.hidden),
        reason: r.reason,
        createdAt: r.created_at,
      })),
      nextCursor,
    });
  }

  #listBans() {
    const now = Date.now();
    const rows = this.sql
      .exec(
        `SELECT id, author_tag, ip_hash, reason, created_at, expires_at
         FROM bans
         WHERE expires_at IS NULL OR expires_at > ?
         ORDER BY created_at DESC, id DESC
         LIMIT ?`,
        now,
        MAX_BAN_LIST_LIMIT
      )
      .toArray();
    return json({ bans: rows.map(toBan) });
  }

  async #banUser(request) {
    const parsed = await readJsonBody(request);
    if (parsed.error) return json({ error: parsed.error }, parsed.error === "payload_too_large" ? 413 : 400);

    const postId = typeof parsed.data.postId === "string" ? parsed.data.postId.trim() : "";
    const commentId = typeof parsed.data.commentId === "string" ? parsed.data.commentId.trim() : "";
    const rawTag = typeof parsed.data.authorTag === "string" ? parsed.data.authorTag.trim().replace(/^#/, "") : "";
    const reason = cleanText(parsed.data.reason, MAX_REASON_LEN) || "moderation";
    const includeIp = parsed.data.includeIp === true;
    const purge = parsed.data.purge === true;

    let expiresAt = null;
    if (parsed.data.hours !== undefined && parsed.data.hours !== null && parsed.data.hours !== "") {
      const hours = Number(parsed.data.hours);
      if (!Number.isFinite(hours) || hours <= 0 || hours > MAX_BAN_HOURS) {
        return json({ error: "invalid_hours" }, 400);
      }
      expiresAt = Date.now() + Math.round(hours * 3_600_000);
    }

    const targets = [Boolean(postId), Boolean(commentId), Boolean(rawTag)].filter(Boolean).length;
    if (targets !== 1) return json({ error: "invalid_target" }, 400);

    let deviceId = "";
    let authorTag = "";
    let ipHash = "";

    if (postId) {
      if (!TARGET_ID_RE.test(postId)) return json({ error: "invalid_target_id" }, 400);
      const rows = this.sql
        .exec(`SELECT device_id, author_tag, ip_hash FROM posts WHERE id = ?`, postId)
        .toArray();
      if (rows.length === 0) return json({ error: "post_not_found" }, 404);
      deviceId = rows[0].device_id;
      authorTag = rows[0].author_tag || "";
      ipHash = rows[0].ip_hash || "";
    } else if (commentId) {
      if (!TARGET_ID_RE.test(commentId)) return json({ error: "invalid_target_id" }, 400);
      const rows = this.sql
        .exec(`SELECT device_id, author_tag, ip_hash FROM comments WHERE id = ?`, commentId)
        .toArray();
      if (rows.length === 0) return json({ error: "comment_not_found" }, 404);
      deviceId = rows[0].device_id;
      authorTag = rows[0].author_tag || "";
      ipHash = rows[0].ip_hash || "";
    } else {
      if (!AUTHOR_TAG_RE.test(rawTag)) return json({ error: "invalid_author_tag" }, 400);
      const tagLower = rawTag.toLowerCase();
      const rows = this.sql
        .exec(`SELECT device_id, tag FROM author_tags WHERE tag = ?`, tagLower)
        .toArray();
      if (rows.length === 0) return json({ error: "author_not_found" }, 404);
      deviceId = rows[0].device_id;
      authorTag = rows[0].tag;
      if (includeIp) {
        const lastIp = this.sql
          .exec(
            `SELECT ip_hash, created_at FROM (
               SELECT ip_hash, created_at FROM posts WHERE device_id = ? AND ip_hash != ''
               UNION ALL
               SELECT ip_hash, created_at FROM comments WHERE device_id = ? AND ip_hash != ''
             )
             ORDER BY created_at DESC
             LIMIT 1`,
            deviceId,
            deviceId
          )
          .toArray();
        ipHash = lastIp.length > 0 ? lastIp[0].ip_hash : "";
      }
    }

    const storedIpHash = includeIp ? ipHash : "";
    const now = Date.now();
    const banId = newId();
    let purged = false;

    this.ctx.storage.transactionSync(() => {
      this.sql.exec(`DELETE FROM bans WHERE device_id = ?`, deviceId);
      this.sql.exec(
        `INSERT INTO bans (id, device_id, author_tag, ip_hash, reason, created_at, expires_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        banId,
        deviceId,
        authorTag,
        storedIpHash,
        reason,
        now,
        expiresAt
      );
      if (purge && postId) {
        purged = this.#deletePostInTx(postId);
      } else if (purge && commentId) {
        purged = this.#deleteCommentInTx(commentId).deleted;
      }
    });

    return json(
      {
        ok: true,
        ban: {
          id: banId,
          authorTag,
          hasIpBan: Boolean(storedIpHash),
          reason,
          createdAt: now,
          expiresAt,
        },
        purged,
      },
      201
    );
  }

  #unbanUser(target) {
    const clean = target.trim().replace(/^#/, "").toLowerCase();
    const matched = this.sql
      .exec(
        `SELECT id FROM bans WHERE id = ? OR (author_tag != '' AND author_tag = ?)`,
        target.trim(),
        clean
      )
      .toArray();
    if (matched.length === 0) return json({ error: "ban_not_found" }, 404);
    this.sql.exec(
      `DELETE FROM bans WHERE id = ? OR (author_tag != '' AND author_tag = ?)`,
      target.trim(),
      clean
    );
    return json({ ok: true, removed: matched.length });
  }

  #unhideTarget(table, targetId) {
    const reportType = table === "posts" ? "post" : "comment";
    let found = false;
    this.ctx.storage.transactionSync(() => {
      const existing = this.sql.exec(`SELECT id FROM ${table} WHERE id = ?`, targetId).toArray();
      if (existing.length === 0) return;
      this.sql.exec(`UPDATE ${table} SET hidden = 0 WHERE id = ?`, targetId);
      // Clear previous reports so the restored item is not re-hidden by one new report.
      this.sql.exec(
        `DELETE FROM reports WHERE target_type = ? AND target_id = ?`,
        reportType,
        targetId
      );
      found = true;
    });
    if (!found) {
      return json(
        { error: table === "posts" ? "post_not_found" : "comment_not_found" },
        404
      );
    }
    return json(
      table === "posts"
        ? { ok: true, postId: targetId, hidden: false }
        : { ok: true, commentId: targetId, hidden: false }
    );
  }

  #deletePostInTx(postId) {
    const existing = this.sql.exec(`SELECT id FROM posts WHERE id = ?`, postId).toArray();
    if (existing.length === 0) return false;
    this.sql.exec(
      `DELETE FROM reports WHERE target_type = 'comment' AND target_id IN (SELECT id FROM comments WHERE post_id = ?)`,
      postId
    );
    this.sql.exec(`DELETE FROM comments WHERE post_id = ?`, postId);
    this.sql.exec(`DELETE FROM reports WHERE target_type = 'post' AND target_id = ?`, postId);
    this.sql.exec(`DELETE FROM posts WHERE id = ?`, postId);
    return true;
  }

  #deleteCommentInTx(commentId) {
    const existing = this.sql
      .exec(`SELECT post_id FROM comments WHERE id = ?`, commentId)
      .toArray();
    if (existing.length === 0) return { deleted: false, postId: null, commentCount: 0 };
    const postId = existing[0].post_id;
    this.sql.exec(`DELETE FROM comments WHERE id = ?`, commentId);
    this.sql.exec(`DELETE FROM reports WHERE target_type = 'comment' AND target_id = ?`, commentId);
    this.sql.exec(
      `UPDATE posts SET comment_count = MAX(0, comment_count - 1) WHERE id = ?`,
      postId
    );
    const updated = this.sql
      .exec(`SELECT comment_count FROM posts WHERE id = ?`, postId)
      .toArray();
    return {
      deleted: true,
      postId,
      commentCount: updated.length > 0 ? updated[0].comment_count : 0,
    };
  }

  #deletePost(postId) {
    let deleted = false;
    this.ctx.storage.transactionSync(() => {
      deleted = this.#deletePostInTx(postId);
    });
    if (!deleted) return json({ error: "post_not_found" }, 404);
    return json({ ok: true, deletedPostId: postId });
  }

  #deleteComment(commentId) {
    let res = { deleted: false, postId: null, commentCount: 0 };
    this.ctx.storage.transactionSync(() => {
      res = this.#deleteCommentInTx(commentId);
    });
    if (!res.deleted) return json({ error: "comment_not_found" }, 404);
    return json({
      ok: true,
      deletedCommentId: commentId,
      postId: res.postId,
      commentCount: res.commentCount,
    });
  }
}
