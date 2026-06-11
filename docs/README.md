# public-inject-proxy

nginx reverse proxy that injects Umami analytics into the two public Funnel apps
without exposing the Umami dashboard to the internet.

## Access

| Path | URL | Notes |
|------|-----|-------|
| In-cluster | `http://public-inject-proxy.homelab.svc.cluster.local:80` | nginx SVC DNS |
| Debug port-forward | `kubectl -n homelab port-forward svc/public-inject-proxy 8080:80` | then `http://localhost:8080` |
| Umami dashboard (private) | `https://umami.stoat-perch.ts.net` | tailnet-ONLY, admin/admin |
| seeni-photos public | `https://seeni-photos.stoat-perch.ts.net` | → immich-public-proxy via nginx |
| seeni-chores public | `https://seeni-chores.stoat-perch.ts.net` | → chores via nginx |

## Architecture

```
Internet → Tailscale Funnel → seeni-photos ingress → public-inject-proxy:80
                            → seeni-chores ingress → public-inject-proxy:80

public-inject-proxy (nginx, routes by Host header):
  seeni-photos.stoat-perch.ts.net:
    /_umami/* → umami.homelab.svc.cluster.local:3000  (strip /_umami/ prefix)
    /         → immich-public-proxy.homelab.svc.cluster.local:3000

  seeni-chores.stoat-perch.ts.net:
    /_umami/* → umami.homelab.svc.cluster.local:3000
    /api      → chores-backend.homelab.svc.cluster.local:8080
    /actuator → chores-backend.homelab.svc.cluster.local:8080
    /         → chores-frontend.homelab.svc.cluster.local:80

Private tailnet URLs bypass nginx entirely:
  chores.stoat-perch.ts.net  → chores ingress → chores-{frontend,backend} direct
  immich.stoat-perch.ts.net  → immich ingress → immich-server direct
  umami.stoat-perch.ts.net   → umami ingress  → umami direct (NO public Funnel)
```

### Why inject via nginx?

Umami tracking requires a `<script>` tag in each page's `<head>`. The apps
(Next.js frontend, immich-public-proxy) serve pre-built HTML; modifying them
to include Umami would couple analytics config to app builds.

nginx `sub_filter` patches `</head>` in HTML responses at the proxy layer:
1. `proxy_set_header Accept-Encoding ""` forces the backend to return
   uncompressed HTML (gzip would prevent sub_filter from matching).
2. `sub_filter_types text/html` limits patching to HTML only — binary/media
   responses (images, video) pass through untouched.
3. `proxy_buffering off` preserves 206 Partial Content streaming for video.

### Why /_umami/ collection path?

The injected script uses `data-host-url="/_umami"`. The browser sends:
- `GET /_umami/script.js`  — fetch the tracker JS
- `POST /_umami/api/send`  — send pageview/event data

nginx strips the `/_umami/` prefix and proxies to umami's root:
`/_umami/script.js` → `http://umami:3000/script.js`

This keeps the Umami port (3000) and admin routes unreachable from the internet.
The dashboard at `/`, `/login`, `/settings`, etc. is NOT proxied.

### Why the private tailnet URLs are untracked

The private `chores` and `immich` ingresses go **directly** to
`chores-frontend/chores-backend` and `immich-server` — they never pass through
nginx. Since nginx is the only place where sub_filter runs, private URLs serve
unmodified HTML with no Umami script.

## Umami website IDs

| Site | ID | Domain |
|------|----|--------|
| seeni-photos | `72cd9142-19dc-4814-bcb7-e72fc19d0c29` | seeni-photos.stoat-perch.ts.net |
| seeni-chores | `01505d29-3979-4ff8-9637-509f9fcaa369` | seeni-chores.stoat-perch.ts.net |

## Operations

### Redeploy after nginx config change

```bash
cd /Users/nila/Developer/apps/public-inject-proxy
cp .env.example .env
./deploy.sh
```

### View nginx access logs

```bash
kubectl -n homelab logs -l app=public-inject-proxy --tail=50 -f
```

### Rollback (no image to tag — config-only via ConfigMap)

Edit `k8s/10-configmap.yaml`, re-run `./deploy.sh`, then rolling-restart:
```bash
kubectl -n homelab rollout restart deployment/public-inject-proxy
```
