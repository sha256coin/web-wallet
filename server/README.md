# Web wallet server

The small server (in `server/` of the web wallet repo) that hosts the [S256 web wallet](https://sha256coin.eu/web-wallet/). It serves the Flutter
web build (built and copied to the server by this repo's CI) with the security headers a wallet needs,
and nothing else: no wallet data, no keys and no RPC credentials pass through it. The wallet runs entirely in
the visitor's browser.

## What it does

- Serves the static files of the build from `WEB_WALLET_PATH`, and falls back to `index.html` for app routes.
- Sends a strict Content-Security-Policy (the app needs `unsafe-eval` for WebAssembly, and `https:` in
  `connect-src` because users may choose their own RPC server), HSTS, nosniff and a Permissions-Policy.
- Revalidates `index.html` and the app's entry files (`flutter_bootstrap.js`, `main.dart.js`, ...) on every load,
  so a new release reaches users at once. Large assets (canvaskit, fonts, icons) are cached for a day.
- Refuses sensitive file names (`.env`, `.git`, keys, ...), and rate limits each IP.
- Listens on `127.0.0.1:WALLET_PORT` only. nginx proxies `/web-wallet/` to it.

## Run

```
cd server
npm install
cp .env.example .env     # WALLET_PORT, WEB_WALLET_PATH
npm start                # or: pm2 start ecosystem.config.js
npm test
```

## Layout

```
src/server.js        the server (createApp for tests, start for running)
test/                unit tests against a fake build folder
ecosystem.config.js  pm2 config (process name: web-wallet)
```

## Deployment

The wallet and this server deploy separately, so a wallet release never restarts the server:

- **The wallet** (everything outside `server/`): `.github/workflows/deploy.yml` builds the Flutter app and copies
  it into `WEB_WALLET_PATH` (`/home/janos/web-wallet`). The server serves new files at once, no restart needed.
- **This server** (`server/**` changes only): `.github/workflows/deploy-server.yml` runs the tests, then copies
  `server/` to `/home/janos/web-wallet-server` and restarts the `web-wallet` process. Its SSH key is restricted by
  a forced command (`~/bin/deploy-web-wallet-server`) to rsync into that folder and one fixed reload, with no
  shell. The server's host key is pinned in the workflow. Secrets: `VPS_IP`, `VPS_PORT`, `VPS_USER` (shared with
  the wallet workflow) and `SERVER_SSH_KEY`.

The `.env` on the server is not part of the deploy and is never overwritten.
