# Architecture — public-inject-proxy

## End-to-end data flow

```
Public phone (no Tailscale) --HTTPS via Tailscale Funnel (DERP relay)--> ts-<host> proxy pod (tailscale ns)
  --> public-inject-proxy (nginx)  [injects Umami <script>; serves /_umami/script.js + /_umami/api/send]
       |-- seeni-photos.stoat-perch.ts.net --> immich-public-proxy:3000 --> immich-server:2283  (Immich public share links only)
       |-- seeni-chores.stoat-perch.ts.net --> chores-frontend:80  (+ /api,/actuator --> chores-backend:8080)

  Private (NOT through nginx, NOT tracked):  chores.stoat-perch.ts.net, immich.stoat-perch.ts.net --> straight to the app
  Dashboard (tailnet-only, never Funnel'd):  umami.stoat-perch.ts.net --> umami:3000
```

## Hop-by-hop explanation

### 1. Tailscale Funnel (DERP relay)

A public phone with no Tailscale client connects over plain HTTPS. Tailscale routes the
connection through a DERP relay server to the `ts-seeni-photos` or `ts-seeni-chores` proxy
pod in the `tailscale` namespace. These pods hold the Let's Encrypt TLS cert and terminate
HTTPS. They then forward plain HTTP to `public-inject-proxy` inside the cluster.

### 2. public-inject-proxy (nginx)

nginx routes by `Host` header:

- `seeni-photos.stoat-perch.ts.net` → `immich-public-proxy.homelab.svc.cluster.local:3000`
- `seeni-chores.stoat-perch.ts.net` → `chores-frontend.homelab.svc.cluster.local:80`
  (with `/api` and `/actuator` routed to `chores-backend.homelab.svc.cluster.local:8080`)

For every HTML response nginx uses `sub_filter` to splice an Umami `<script>` tag just
before `</head>`:

```nginx
sub_filter '</head>'
  '<script defer src="/_umami/script.js" data-website-id="<id>" data-host-url="/_umami"></script></head>';
sub_filter_types text/html;
```

`proxy_set_header Accept-Encoding ""` forces backends to return uncompressed HTML so
`sub_filter` can match inside the response body. `proxy_buffering off` is kept for
immich-public-proxy to preserve 206 Partial Content (video streaming).

### 3. Umami collection path (/_umami/)

The injected script uses `data-host-url="/_umami"`. The browser sends:

- `GET  /_umami/script.js`  — fetch the tracker JS
- `POST /_umami/api/send`   — send pageview/event data

nginx strips the `/_umami/` prefix and proxies to `umami.homelab.svc.cluster.local:3000`.
These two exact-match `location =` rules are the ONLY `/_umami/*` routes exposed:

```nginx
location = /_umami/script.js { proxy_pass http://umami/script.js; }
location = /_umami/api/send  { proxy_pass http://umami/api/send;  }
location ^~ /_umami/         { return 404; }   # everything else → 404
```

The Umami admin UI (`/`, `/login`, `/settings`, `/dashboard`) is never reachable via the
public hostname. The dashboard is only accessible on the tailnet at `umami.stoat-perch.ts.net`.

### 4. Why private/tailnet paths bypass nginx and are untracked

The private `chores` and `immich` Tailscale Ingresses point **directly** to
`chores-frontend`/`chores-backend` and `immich-server` respectively — they never touch
`public-inject-proxy`. Since `sub_filter` only runs inside nginx, private tailnet visitors
receive unmodified HTML with no Umami script injected. Only the public Funnel path is tracked.

## Umami website ID wiring

The website-ids are stored as environment variables (`UMAMI_SEENI_PHOTOS_ID`,
`UMAMI_SEENI_CHORES_ID`) in `.env` (gitignored). `deploy.sh` uses a scoped `envsubst`
allow-list to substitute only these vars plus `$NAMESPACE` into the configmap — all
nginx `$variable` references remain literal.

See [README.md](README.md) for the current live IDs and `.env.example` for the template.
