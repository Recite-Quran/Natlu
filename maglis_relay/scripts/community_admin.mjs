#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEV_VARS_PATH = path.resolve(__dirname, "..", ".dev.vars");

function loadDevVars() {
  if (!fs.existsSync(DEV_VARS_PATH)) return {};
  const vars = {};
  const text = fs.readFileSync(DEV_VARS_PATH, "utf8");
  for (const rawLine of text.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq <= 0) continue;
    const key = line.slice(0, eq).trim();
    let val = line.slice(eq + 1).trim();
    if (
      (val.startsWith('"') && val.endsWith('"')) ||
      (val.startsWith("'") && val.endsWith("'"))
    ) {
      val = val.slice(1, -1);
    }
    vars[key] = val;
  }
  return vars;
}

const devVars = loadDevVars();
const BASE_URL = (
  process.env.COMMUNITY_BASE_URL ||
  devVars.COMMUNITY_BASE_URL ||
  "https://quran-maglis.recitequrankarem.workers.dev"
).replace(/\/+$/, "");
const ADMIN_KEY =
  process.env.COMMUNITY_ADMIN_KEY || devVars.COMMUNITY_ADMIN_KEY || "";

const args = process.argv.slice(2);
const jsonMode = args.includes("--json");
const deleteFlag = args.includes("--delete") || args.includes("--purge");
const ipFlag = args.includes("--ip");

let hours = null;
const positional = [];
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === "--json" || a === "--delete" || a === "--purge" || a === "--ip") {
    continue;
  }
  if (a === "--hours") {
    const rawHours = args[++i];
    const n = Number(rawHours);
    if (!Number.isFinite(n) || n <= 0) {
      console.error("Invalid --hours value. Example: --hours 24");
      process.exit(1);
    }
    hours = n;
    continue;
  }
  positional.push(a);
}

const [cmd, target, ...rest] = positional;
const reason = rest.join(" ").trim();

function printUsage() {
  console.log(`Natlu Community Admin CLI

Usage (from maglis_relay/):
  npm run admin -- posts [limit]
  npm run admin -- comments <postId> [limit]
  npm run admin -- reports [limit]
  npm run admin -- delete-post <postId>
  npm run admin -- delete-comment <commentId>
  npm run admin -- ban-post <postId> [reason] [--delete] [--hours N] [--ip]
  npm run admin -- ban-comment <commentId> [reason] [--delete] [--hours N] [--ip]
  npm run admin -- ban-tag <authorTag> [reason] [--hours N] [--ip]
  npm run admin -- bans
  npm run admin -- unban <banId|authorTag>
  npm run admin -- unhide-post <postId>
  npm run admin -- unhide-comment <commentId>

Flags:
  --delete / --purge   Also delete the post/comment when banning
  --hours N            Temporary ban duration in hours (omit for permanent)
  --ip                 Also ban the saved IP hash (use carefully on shared Wi-Fi)
  --json               Print raw JSON response

Key setup (one-time, never committed):
  Put COMMUNITY_ADMIN_KEY=your_key in maglis_relay/.dev.vars (gitignored)
  OR set in PowerShell: $env:COMMUNITY_ADMIN_KEY = "your_key"`);
}

if (!cmd || cmd === "help" || cmd === "--help" || cmd === "-h") {
  printUsage();
  process.exit(0);
}

const PUBLIC_COMMANDS = new Set(["posts", "comments"]);
if (!PUBLIC_COMMANDS.has(cmd) && !ADMIN_KEY) {
  console.error("Missing COMMUNITY_ADMIN_KEY.");
  console.error('Set $env:COMMUNITY_ADMIN_KEY = "your_key" or add it to maglis_relay/.dev.vars (gitignored).');
  process.exit(1);
}

function fmtDate(ms) {
  if (!ms) return "never";
  return new Date(ms).toISOString().replace("T", " ").slice(0, 16) + "Z";
}

function oneLine(text, max = 100) {
  const s = String(text || "").replace(/\s+/g, " ").trim();
  return s.length > max ? s.slice(0, max - 1) + "…" : s;
}

async function call(apiPath, method = "GET", body = null, useAdmin = true) {
  const headers = {};
  if (useAdmin && ADMIN_KEY) headers["X-Admin-Key"] = ADMIN_KEY;
  if (body !== null) headers["Content-Type"] = "application/json";
  const res = await fetch(`${BASE_URL}${apiPath}`, {
    method,
    headers,
    body: body !== null ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  if (!res.ok) {
    console.error(`HTTP ${res.status}: ${text}`);
    process.exit(1);
  }
  return text ? JSON.parse(text) : {};
}

function clampListLimit(raw, fallback = 20) {
  const n = Number.parseInt(raw || "", 10);
  if (!Number.isFinite(n) || n < 1) return fallback;
  return Math.min(n, 50);
}

if (cmd === "posts") {
  const limit = clampListLimit(target, 20);
  const data = await call(`/community/posts?limit=${limit}`, "GET", null, false);
  if (jsonMode) {
    console.log(JSON.stringify(data, null, 2));
  } else if (!data.posts?.length) {
    console.log("No posts.");
  } else {
    for (const p of data.posts) {
      const tag = p.authorTag ? ` #${p.authorTag}` : "";
      console.log(`[${p.id}] ${p.authorName}${tag} | ${p.commentCount} replies | ${fmtDate(p.createdAt)}`);
      console.log(`  ${oneLine(p.body)}`);
    }
  }
} else if (cmd === "comments" && target) {
  const limit = clampListLimit(rest[0], 50);
  const data = await call(
    `/community/posts/${encodeURIComponent(target)}/comments?limit=${limit}`,
    "GET",
    null,
    false
  );
  if (jsonMode) {
    console.log(JSON.stringify(data, null, 2));
  } else if (!data.comments?.length) {
    console.log("No replies.");
  } else {
    for (const c of data.comments) {
      const tag = c.authorTag ? ` #${c.authorTag}` : "";
      console.log(`[${c.id}] ${c.authorName}${tag} | ${fmtDate(c.createdAt)}`);
      console.log(`  ${oneLine(c.body)}`);
    }
  }
} else if (cmd === "reports") {
  const limit = clampListLimit(target, 50);
  const data = await call(`/community/admin/reports?limit=${limit}`, "GET");
  if (jsonMode) {
    console.log(JSON.stringify(data, null, 2));
  } else if (!data.reports?.length) {
    console.log("No reports.");
  } else {
    for (const r of data.reports) {
      const hidden = r.hidden ? " [HIDDEN]" : "";
      const tag = r.authorTag ? ` #${r.authorTag}` : "";
      console.log(
        `[${r.targetType}:${r.targetId}]${hidden} ${r.authorName}${tag} | reason: ${r.reason} | ${fmtDate(r.createdAt)}`
      );
      console.log(`  ${oneLine(r.bodyPreview)}`);
    }
  }
} else if (cmd === "delete-post" && target) {
  const data = await call(`/community/posts/${encodeURIComponent(target)}`, "DELETE");
  console.log(jsonMode ? JSON.stringify(data, null, 2) : `Deleted post ${data.deletedPostId}`);
} else if (cmd === "delete-comment" && target) {
  const data = await call(`/community/comments/${encodeURIComponent(target)}`, "DELETE");
  console.log(
    jsonMode
      ? JSON.stringify(data, null, 2)
      : `Deleted comment ${data.deletedCommentId} (post ${data.postId}, ${data.commentCount} replies left)`
  );
} else if ((cmd === "ban-post" || cmd === "ban-comment" || cmd === "ban-tag") && target) {
  const payload = {
    ...(cmd === "ban-post" ? { postId: target } : {}),
    ...(cmd === "ban-comment" ? { commentId: target } : {}),
    ...(cmd === "ban-tag" ? { authorTag: target.replace(/^#/, "") } : {}),
    ...(reason ? { reason } : {}),
    ...(hours !== null ? { hours } : {}),
    includeIp: ipFlag,
    purge: deleteFlag,
  };
  const data = await call("/community/admin/ban", "POST", payload);
  if (jsonMode) {
    console.log(JSON.stringify(data, null, 2));
  } else {
    const b = data.ban;
    const tag = b.authorTag ? `#${b.authorTag}` : "(no tag)";
    const scope = b.hasIpBan ? "device+ip" : "device";
    const exp = b.expiresAt ? `until ${fmtDate(b.expiresAt)}` : "permanent";
    const purged = data.purged ? " | target deleted" : "";
    console.log(`Banned ${tag} [banId: ${b.id}] (${scope}, ${exp})${purged}`);
    if (ipFlag && !b.hasIpBan) {
      console.log("Note: No IP hash was saved on that record, so only the device was banned.");
    }
  }
} else if (cmd === "bans") {
  const data = await call("/community/admin/bans", "GET");
  if (jsonMode) {
    console.log(JSON.stringify(data, null, 2));
  } else if (!data.bans?.length) {
    console.log("No active bans.");
  } else {
    for (const b of data.bans) {
      const tag = b.authorTag ? `#${b.authorTag}` : "(no tag)";
      const scope = b.hasIpBan ? "device+ip" : "device";
      const exp = b.expiresAt ? `until ${fmtDate(b.expiresAt)}` : "permanent";
      console.log(`[${b.id}] ${tag} | ${scope} | ${exp} | reason: ${b.reason}`);
    }
  }
} else if (cmd === "unban" && target) {
  const clean = target.replace(/^#/, "");
  const data = await call(`/community/admin/bans/${encodeURIComponent(clean)}`, "DELETE");
  console.log(jsonMode ? JSON.stringify(data, null, 2) : `Unbanned (${data.removed} removed)`);
} else if (cmd === "unhide-post" && target) {
  const data = await call(`/community/admin/posts/${encodeURIComponent(target)}/unhide`, "POST");
  console.log(jsonMode ? JSON.stringify(data, null, 2) : `Unhid post ${data.postId} (reports cleared)`);
} else if (cmd === "unhide-comment" && target) {
  const data = await call(`/community/admin/comments/${encodeURIComponent(target)}/unhide`, "POST");
  console.log(jsonMode ? JSON.stringify(data, null, 2) : `Unhid comment ${data.commentId} (reports cleared)`);
} else {
  printUsage();
  process.exit(1);
}
