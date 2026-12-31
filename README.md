# S256 Coin Web-Wallet

<p align="center">
  <picture><img src="assets/s256_brand.png" alt="S256 Web-Wallet" width="128"></picture>
</p>

<p align="center">
  <strong>The Official Web-Wallet for SHA256coin (S256)</strong><br>
  Self-custodial: keys are made and kept in your browser, and transactions are signed there.
</p>

<p align="center">
  <a href="CHANGELOG.MD"><img src="https://img.shields.io/badge/release-v3.3.0-1f6feb" alt="Release 3.3.0"></a>
  <a href="https://github.com/sha256coin/web-wallet/actions/workflows/deploy.yml"><img src="https://github.com/sha256coin/web-wallet/actions/workflows/deploy.yml/badge.svg" alt="Deploy"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"></a>
  <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-3.50-02569B?logo=flutter&logoColor=white" alt="Flutter 3.50"></a>
  <picture><img src="https://img.shields.io/badge/platform-web-orange" alt="Platform: web"></picture>
  <picture><img src="https://img.shields.io/badge/keys-never%20leave%20your%20browser-success" alt="Keys never leave your browser"></picture>
</p>

<p align="center">
  <a href="https://sha256coin.eu/web-wallet/"><img src="https://img.shields.io/badge/open-web%20wallet-f5a524" alt="Open the web wallet"></a>
  <a href="https://sha256coin.eu"><img src="https://img.shields.io/badge/website-sha256coin.eu-f5a524" alt="Website"></a>
  <a href="https://explorer.sha256coin.eu"><img src="https://img.shields.io/badge/explorer-S256-f5a524" alt="Block explorer"></a>
  <a href="https://play.google.com/store/apps/details?id=eu.sha256coin.s256_wallet"><img src="https://img.shields.io/badge/Android-wallet-3DDC84?logo=android&logoColor=white" alt="Android wallet"></a>
</p>

## Release Highlights (v3.3.0)

- **Amounts:** a comma is read as the decimal sign, so "1,25" is 1.25. An amount with two separators, such as "1,250.50", is refused with a clear message.
- **Payments with a lost reply:** when the connection drops while sending, the wallet looks the payment up, can send the same payment again or cancel it, and never pays twice.
- **Balance:** a failed request keeps the last known balance instead of showing 0.
- **Remembered wallet:** a stored copy that cannot be read is never deleted or replaced without asking.

Earlier releases are described in [CHANGELOG.MD](CHANGELOG.MD).

---

## Security Architecture

- **Client-Side Signing:** Transactions are signed locally in the browser; private keys and seed phrases are never sent to RPC endpoints.
- **Zero-Trust Broadcast:** The node receives signed transaction hex only.
- **Session Safety:** nothing is stored by default. "Remember Wallet On This Device" is optional and locked with your password (see [Trust model](#trust-model)).

## Technical Stack

- **Derivation:** BIP39 mnemonic seed and BIP44 paths.
- **Cryptography:** PointyCastle (SHA-256, RIPEMD-160, secp256k1) for keys and signing; the browser's Web Crypto (PBKDF2, AES-GCM) for the remembered wallet.
- **Frontend:** Flutter Web.
- **Transport:** JSON-RPC over HTTPS.

## Features

- **Seed Phrase Wallet:** 12/24-word recovery phrase support.
- **Legacy WIF Wallet:** compatibility with existing private keys.
- **Send/Receive:** standard transfer support with multiple address formats.
- **On-Chain Messages:** attach an optional public note (up to 80 bytes) to a send via OP_RETURN.
- **Coin Control:** manual UTXO selection for fee/privacy tuning.
- **Address Book & Payment Requests:** saved contacts (`.s256` import/export) and `sha256coin:` request QR codes and links.
- **Server Connection:** use the default RPC proxy or your own.
- **Remember with a password:** optionally keep the wallet in this browser, locked with a password.
- **Network Visibility:** integrated network info and health metrics.
- **Balance Chart:** stepped balance history with transaction markers and a hover/touch readout.
- **Price Tracking:** in-app S256/USD price display, from the explorer.

## Security Warning

Web wallets are designed for convenience, not long-term high-value storage.

- Verify you are on the correct URL: `https://sha256coin.eu`.
- Keep seed phrase/private keys offline and backed up securely.
- Treat browser environments as potentially exposed.
- Prefer hardware or offline signing workflows for larger holdings.

## Development

Run locally:

```bash
flutter run -d chrome
```

or

```bash
flutter run -d web-server --web-port 8080
```

## Build for Deployment

```bash
NEW_ADDRESSES=false bash build.sh
```

`NEW_ADDRESSES` has no default. `false`: the wallet shows and uses only its first address, but still finds and spends coins on the others. `true`: seed phrase wallets use new addresses. The deploy takes the value from `.github/workflows/deploy.yml` and stops when it is missing.

## Trust model

The wallet is a client-side app that runs in your browser.

- **Keys stay on your device.** Seed phrases and private keys are created and used in the browser, and transactions are signed there.
- **Nothing is stored unless you ask.** With "Remember Wallet On This Device" on, the seed phrase or private key is kept in the browser's local storage, encrypted with AES-256-GCM under a key made from your password (PBKDF2-SHA256, 600,000 rounds, random salt). The password and that key are never stored or sent; logging out, five wrong passwords or 7 days without opening it delete the copy. A copy that is damaged or was saved by a newer version stays until you delete or replace it. Someone who copies the browser's data can still try to guess the password offline, so use a long one, and don't turn it on on a shared computer.
- **It reads the chain through an RPC server.** The wallet asks an RPC proxy for chain data (balances, unspent coins, fees, network information) and sends it signed transactions to broadcast.
- **The server never receives your keys or seed phrase.** It does see the addresses the wallet looks up, the signed transactions, and your IP address.
- **The server is not trusted.** A dishonest server can show wrong balances or refuse to relay a transaction, but it cannot sign for you. The wallet also refuses fees above fixed limits, whatever the server reports (see [Fee limits](#fee-limits)).
- **The default server is the project's proxy**, `https://sha256coin.eu/rpc`. You can replace it with any server you trust or run yourself.

## Choosing a server

Open **Server connection** on the start screen, or in **Settings** after loading a wallet. Enter the address of the server and press **Save**. **Reset to default** is always available, and a **Custom server** badge is shown while a non-default server is in use. The setting is stored in your browser, separately from your wallet data, and can only be changed on this screen: not from links, query parameters or the URL hash.

**Address rules**

- `https://` only. The one exception is `http://localhost` and `http://127.0.0.1` (any port), for people running their own node. Safari may block plain `http://localhost` from a secure page.
- No user name or password in the address, and nothing after a `?` or `#`. Trailing slashes are removed.

**Checks before saving.** The wallet asks the server for `getblockchaininfo` and for the hash of block 0, which must be the S256 genesis block (`00000000abe2a78ceb00eca81258804d59fe4ad45345e1750e705139e6da7297`). If any check fails, your previous setting is kept and the message says why (unreachable, timed out, request refused, not a node, wrong network, or blocked by CORS).

**Not affected by this setting.** Transaction history and the pending-transaction fallback use the project's explorer (`explorer.sha256coin.eu`, `sha256coin.eu/api/mempool`), so your address is sent there even with a custom server. The price also comes from the explorer (`explorer.sha256coin.eu/api/price`, which reads LiveCoinWatch with its own key) and sends no address.

### Fee limits

Whatever the server reports, the wallet will not send a transaction if the fee rate is above 0.01 S256/kvB, or if it is above 0.0004 S256/kvB and the fee is more than 10% of the amount sent. If the server reports a rate above the limit, automatic fees are treated as unavailable and you can enter a manual fee instead; manual fees are checked against the same limits before signing.

## Backup and portability

- Back up your 12- or 24-word seed phrase, or your private key (WIF), offline. Anyone who has it controls the funds, and nobody can recover it for you.
- Your keys are not tied to this website. The private key (WIF) can be imported into S256 Core: see [IMPORT_KEY_INTO_CORE.md](IMPORT_KEY_INTO_CORE.md). Seed phrase wallets here use the first address of the BIP44 path `m/44'/0'/0'/0/0` (a native SegWit `s21...` address), which is worth knowing when you restore elsewhere.

## Running your own server

A server that works with the wallet must serve HTTPS (or be used at `http://localhost`), answer the JSON-RPC calls the wallet makes and forward only those (never expose wallet or administrative methods, or a node's raw RPC port), and allow the wallet's origin with CORS: answer the `OPTIONS` preflight, allow `POST` and the `Content-Type` header, and send exactly one `Access-Control-Allow-Origin` header matching the origin the wallet is loaded from. The methods used are `scantxoutset`, `getblockcount`, `getrawmempool`, `getrawtransaction`, `gettxout`, `estimatesmartfee`, `getnetworkinfo`, `getmempoolinfo`, `getblockchaininfo`, `getmininginfo`, `validateaddress`, `sendrawtransaction`, plus `getblockhash` for block 0 when saving a server.

## Tests

```bash
flutter test                                        # unit tests

node tool/mock_rpc_server.mjs &                     # local mock node on 127.0.0.1:19911
flutter test --platform chrome test/browser         # browser tests (needs Chrome or Chromium)
```

The browser tests only talk to the local mock node.

## License

MIT License.
