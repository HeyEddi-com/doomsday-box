# Appliance update strategy

**Last updated:** 2026-08-13  
**Status:** locked (product) — implementation follows golden USB path  
**Audience:** factory bake, on-box Updates UI, host OS policy

## Goals

1. **Flash → power → hub works offline** with a tested, pinned stack (no surprise pulls).
2. **Operator control** — the box does not silently rewrite the app stack.
3. **HeyEddi owns the bits customers run** — digests we tested, not floating upstream `latest`.
4. **Host OS stays boring** — Debian security/point within one major; major jumps are gated goldens.

## Locked choices (2026-08-13)

| Decision | Choice |
|----------|--------|
| USB / first boot | **Baked images only** (pre-pulled digests in the golden). Hub starts with zero network. |
| “Use newest from internet” | **Optional later** in Settings → Updates — never the default factory path. |
| Compose / our apps | **Notify + one-click apply** within the active channel. No silent auto-apply. |
| Debian packages | **Auto security (+ point)** via `unattended-upgrades` **within the same major** only. |
| Debian major (e.g. 12 → 13) | **Gated** — new golden + full retest; never unattended. |
| USB size target | **≥ 16 GiB** content-ok; **≥ 32 GiB** recommended for full raw disk flash. Lab measured ~6.8 GiB used (2026-08-13). |

## Layers

```
┌─────────────────────────────────────────────────────────┐
│  Release manifest (channel + digests)  ← HeyEddi publishes │
└───────────────────────┬─────────────────────────────────┘
                        │ optional pull (operator confirms)
┌───────────────────────▼─────────────────────────────────┐
│  Compose apps (api, dashboard, gateway, webtop, …)        │
│  Primary update surface — pin by digest in bake + channel │
└───────────────────────┬─────────────────────────────────┘
                        │
┌───────────────────────▼─────────────────────────────────┐
│  Debian host (bookworm LTS-shaped)                        │
│  unattended-upgrades: security within major               │
│  major → new golden image only                            │
└─────────────────────────────────────────────────────────┘
```

## Bake (factory / USB / clone)

- Image includes **all** runtime images needed for core hub + remote-desktop profile (pre-pulled).
- Digests recorded in an on-image **bake manifest** (path TBD under `/opt/doombox` or `/var/lib/doombox`).
- Claim state empty; first boot mints identity (`GOLDEN.md`).
- Artifacts (`.img` / `.img.gz`) stay **off git**.

## Runtime: release manifest

HeyEddi publishes a small JSON (or YAML) manifest per **channel** (`stable`, later `beta`):

```json
{
  "channel": "stable",
  "schema": 1,
  "released_at": "2026-08-13T00:00:00Z",
  "min_host_major": 12,
  "services": {
    "api": { "image": "heyeddi/doombox-api@sha256:…", "version": "0.3.0" },
    "dashboard": { "image": "heyeddi/doombox-dashboard@sha256:…", "version": "0.3.0" },
    "gateway": { "image": "nginx@sha256:…", "version": "1.27-alpine" },
    "remote-desktop": { "image": "heyeddi/doombox-webtop@sha256:…", "version": "debian-xfce-synaptic" }
  }
}
```

**Box behavior (planned):**

1. Settings → Updates → **Check** fetches the channel manifest (when online).
2. Diff vs bake / currently running digests.
3. Operator taps **Apply** → pull listed digests → recreate services → health gate.
4. Offline boxes keep running the bake forever; no phone-home required.

Upstream bases (webtop, nginx, later Nextcloud/Ollama) may change upstream tags; **customers only ever pull what we re-pin into the manifest**.

## Host OS policy

| Kind | Policy |
|------|--------|
| Security updates (same Debian major) | Auto (`unattended-upgrades`) |
| Non-security point packages | Prefer security-only origin; avoid surprise feature churn |
| Kernel / reboot-needed | Explicit reboot prompt in dashboard when flagged |
| Debian major | Ship new USB/golden; document migration; do not `dist-upgrade` in place by default |

## Channels

| Channel | Who | Auto-apply apps? |
|---------|-----|------------------|
| `stable` | Shipping / friend-seed | No — notify + confirm |
| `beta` (later) | Insiders | No — notify + confirm (faster cadence) |

“Auto within channel” in older notes means **we may promote builds into the channel automatically on our side** — not that the appliance silently applies them.

## Non-goals

- Floating `latest` on customer boxes
- Silent compose pulls overnight without operator consent
- Shipping Arch/CachyOS rolling as the appliance OS
- Requiring internet for first claim after USB flash

## Implementation backlog (engineering)

1. Bake records digests + `release-manifest.baked.json` on image.  
2. API + Settings → Updates: check / apply / rollback-to-bake.  
3. Host: confirm `unattended-upgrades` in bootstrap; surface reboot-needed.  
4. CI promotes digests into `stable` only after software + VM golden smoke.  
5. Document flash size + USB procedure in `box/host/GOLDEN.md`.

## Related

- `box-architecture.md` — stack overview  
- `box/host/GOLDEN.md` — bake / VM / USB  
- `remote-desktop.md` — webtop profile  
