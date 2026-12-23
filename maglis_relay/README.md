# Quran Maglis — Edge Signaling Relay & Dynamic Fleet Config

This directory contains the private Cloudflare Worker signaling relay and dynamic fleet configuration for **Natlu Maglis P2P Quran Recitation Sessions**.

---

## How it is used

The app's meetings are peer-to-peer: voice and highlights travel directly between phones. Relays only introduce the phones to each other.

* **Free public Nostr relays do the talking.** Every phone connects to all of them.
* **This Worker is the reserve**, for somebody whose network blocks the Nostr relays. One person per room keeps a silent connection open here.

### What a meeting costs of the 100,000 free requests a day

| | Requests |
|---|---|
| Normal meeting, any length, 2-4 people | 1 connection + 2 messages (the first person) |
| Every person who cannot reach Nostr | 1 more connection + fewer than 25 messages |
| The first person leaves | 1 more connection + 2 messages (somebody else takes over) |
| Typing a code that does not exist | 1 connection + 2 messages |
| Keeping connections open, receiving | nothing (WebSocket protocol pings and hibernation) |
| `/config` | nothing (a static file never runs the Worker) |

If the limit is ever used up, meetings go on through Nostr.

---

## Files

```text
maglis_relay/
├── src/index.js         # The WebSocket relay: one Durable Object per room
├── maglis_config.json   # Relays and STUN/TURN servers: the only place to edit
├── public/_headers      # Headers of the static /config file
├── wrangler.jsonc       # Deployment; copies maglis_config.json to public/config
└── package.json
```

---

## Changing relays or STUN/TURN servers

No app update is needed.

1. Edit `maglis_config.json` and **raise `version`**; the app ignores anything older than it has.
   * The first four relays are used as public relays. The `workers.dev` address is the reserve, wherever it stands.
   * The first two STUN and the first six TURN entries are used.
   * Include both UDP and TCP (`?transport=tcp`) TURN addresses: mobile networks that block UDP fall back to TCP on port 443.
2. Copy the same values to `_builtIn` in `lib/maglis/network/maglis_config.dart` for new installs.
3. Commit and push it to the branch `quran` of `Recite-Quran/Natlu`, the one the app reads. (Apps released before December 2026 read `Natlu-الحمدلله`.) It asks jsDelivr first, then GitHub itself, and Cloudflare only if neither answers. jsDelivr can keep an old copy for 12 hours; opening this refreshes it at once:
   `https://purge.jsdelivr.net/gh/Recite-Quran/Natlu@quran/maglis_relay/maglis_config.json`
4. Deploy, for `/config`, the last source:
   ```bash
   cd maglis_relay
   npm install
   npx wrangler login    # first time only
   npx wrangler deploy
   ```
5. Check it: `curl https://quran-maglis.recitequrankarem.workers.dev/config`

The app looks for a new version once a day, or at once when it cannot reach any relay, and uses it from the next meeting on.
