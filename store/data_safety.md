# Kriya (Kriya Code) — Play Console Data Safety

Every answer below reflects the codebase (`com.kriya.editor`, targetSdk 36,
version 1.0.0+10). If you change network or storage behaviour, update this file
in the same commit: an inaccurate Data Safety form is a policy violation, not a
documentation nit.

## Does the app collect or share user data? — **Yes (AdMob & License Check)**

Kriya has no analytics or crash-upload backend: source code, terminal output,
and crash logs are never uploaded to the developer.

However, data is transmitted in the following cases:

| Data | Destination | When | Encryption in transit |
|---|---|---|---|
| Advertising ID, IP, ad interaction data | Google AdMob (`google_mobile_ads`) | Free tier (rewarded ads & MREC banners, subject to UMP consent in EEA/UK) | TLS |
| `device_id` | Activation bot (`/api/license/status`) | `LicenseStatusService` license revocation check (fails open offline) | TLS |
| GitHub OAuth token | `github.com`, `api.github.com` | Device-flow sign-in, then every GitHub API call | TLS, issuing-CA pinned |
| Repository contents | `github.com` (libgit2 clone/push/fetch) | Clone, push, pull, commit | TLS (system trust store) |
| AI prompts & selected code context | Gemini, Groq, OpenRouter, GitHub Models, OpenAI, or Anthropic | Only when user configures BYOK API key and uses Kriya AI | TLS |

Files, terminal output, run output, and crash logs are never uploaded
automatically.

## Network destinations — the complete list

Six HTTPS destination groups:

| Host | Purpose | Trigger | Pinning |
|---|---|---|---|
| `github.com` | OAuth device flow (code + token exchange), verification page | *GitHub → Continue with GitHub* | `lib/core/pinned_http.dart` (issuing CA) |
| `api.github.com` | List repos/branches/commits, revoke token | Sign-in, repo browsing, sign-out | same |
| `github.com` via libgit2 | clone / push / fetch | *Clone to Workspace*, *Push*, *Pull* | system CAs (git2dart's own TLS stack) |
| `packages.termux.dev` | Runtime `.deb` packages + SHA-256 index | *Runtimes → Download* | same (`PinnedHttpClient`) |
| `raw.githubusercontent.com` | Official extension index (`extensions-index/index.json`) | Opening *Extensions → Community* | system CAs |
| `<any https host the user types>` | Third-party extension index or `.bcext` package | User adds a source or installs from URL | none by design (user's choice of host) |
| Google AdMob SDK (`google_mobile_ads`) | Rewarded ads, MREC banners, and UMP consent (`EEA/UK`) | Free-tier ad initialization & display | Google Play Services / SDK TLS |
| Activation bot (`/api/license/status`) | `LicenseStatusService` revocation check (`device_id`) | App startup / license check (fails open offline) | TLS |
| AI Providers (Gemini, Groq, OpenRouter, GitHub Models, OpenAI, Anthropic) | Kriya AI chat & code assistance | Only when user configures an API key and invokes Kriya AI | TLS (system CAs) |

Two more are local only and never leave the device:

- `127.0.0.1` — the preview and live-reload servers bind loopback with an
  ephemeral port and a per-session token
  (`lib/editor/preview/live_server.dart`, `preview_server.dart`).
- `127.0.0.1` — the terminal's own PTY, and the `ServerMonitor` port probe.

`NetworkHelper.isOnline` resolves `github.com` for a reachability check; it
sends no request body and no identifier.

## Per-question answers (Play form)

**Does your app collect or share any of the required user data types?**
Yes — Device or other IDs (`Advertising ID` via Google AdMob SDK on the free
tier, and pseudonymous `device_id` sent by `LicenseStatusService` to
`/api/license/status`).

**Is all of the collected user data encrypted in transit?**
Yes — everything sent over the network uses HTTPS/TLS, and the trust-relevant
channels (GitHub OAuth/API, the Termux package host) additionally pin the
issuing CA. Exceptions outside the app's control:

- `libgit2` (clone/push/fetch) uses its own TLS stack and the system trust
  store. It is encrypted, but not pinned.
- Extension sources and `.bcext` downloads use plain `http.Client` with default
  validation, because the host is whatever the user typed.

**Do you provide a way for users to request that their data is deleted?**
Yes. *GitHub → Sign out* revokes the OAuth grant at GitHub
(`GitHubApiClient.revokeToken`) and deletes the local token. *Settings → Report
a Bug → clear log* deletes the local crash log. Uninstalling removes all local
files and keys. AdMob advertising data is governed by Google's ad settings and
UMP consent controls.

**Does the app collect data from children?**
No. Kriya targets **13+ (Teens & Adults)** and is not directed at children under
13 (COPPA / GDPR-K compliant).

## What is stored on the device

| Data | Location | Lifetime |
|---|---|---|
| Code files | `app_flutter/projects` (app-private) | Until the user deletes them |
| GitHub OAuth token | `EncryptedSharedPreferences` (AES-256-GCM, key in Android Keystore) | Until sign-out |
| AI provider API keys | Local encrypted storage (BYOK) | Until removed or uninstalled |
| Crash log | `app_flutter/crash.log`, capped 100 KB with rotation | Until cleared or uninstalled |
| Settings, extension sources | `shared_prefs/FlutterSharedPreferences.xml` | Until uninstalled |
| Downloaded runtimes | `files/runtimes/<id>` | Until removed in *Runtimes* |

`android:allowBackup="false"`, `fullBackupContent="false"`, and
`dataExtractionRules` that exclude every domain, so none of the above leaves the
device through Google backup or device-to-device transfer.

## Crash log — local only

`lib/core/crash_reporter.dart` writes exception type, message and stack to
`app_flutter/crash.log`. It is never uploaded automatically by the app.

- The *Settings → Report a Bug* dialog builds a `mailto:` draft containing the
  device model, Android version, app version and the last 4 KB of that log.
  Nothing is sent until the user presses send in their own mail app.
- Redaction before writing: `ghp_`/`gho_`/`ghs_`/`ghu_`/`ghr_` tokens,
  `github_pat_` tokens, `Bearer …`, `Basic …`, JWTs, `client_secret=` and
  `access_token=` (see `test/crash_reporter_redaction_test.dart`).
- *Settings → Write crash log* turns writing off. Turning it off leaves the
  existing file untouched and readable.

## Permissions

| Permission | Why |
|---|---|
| `INTERNET` | GitHub, git transport, runtime downloads, extension index, AdMob, license check, AI providers |
| `com.termux.permission.RUN_COMMAND` | Only if the user installs Termux and opts in; Termux enforces its own grant |
| `com.google.android.gms.permission.AD_ID` | Merged by `google_mobile_ads` for AdMob |

No storage, camera, microphone, contacts, location, phone or notification
permission. There is no `READ_MEDIA_IMAGES`; the bug-report attachment picker
uses the Android photo picker, which grants a single chosen image and needs no
permission. `MANAGE_EXTERNAL_STORAGE` was removed deliberately.

## Ads

**Does the app contain ads?** **Yes.** Kriya uses Google AdMob
(`google_mobile_ads`) for rewarded ads and MREC banners on the free tier, with
a Google UMP consent check for EEA/UK users. AdMob collects Advertising ID, IP
address, and ad interaction data. Upgrading to Kriya Pro removes ads.

## App access

All core functionality is available without signing in. GitHub features require a
GitHub account; Kriya AI requires a user-supplied API key (BYOK); local editing
and execution work offline with no account at all. Play Console *App access*
answer: **All functionality is available without special access**, with a note
that GitHub sign-in uses GitHub's own device flow.

## Content rating questionnaire

Category: **Tools / Developer tools** (not a game).

| Question | Answer |
|---|---|
| Violence (cartoon, realistic, sexual, references to) | None |
| Sexual content (suggestive, nudity, explicit) | None |
| Profanity or crude humour | None |
| Drugs, alcohol, tobacco, gambling | None |
| Horror, fear, scary content | None |
| User-generated content shared with other users | No. There is no feed, chat, comment or public profile. The only "sharing" is a git push to the user's own repository, under their own credentials. |
| User interaction between users | No |
| Sharing of user-generated content | No (see above) |
| Location, personal data, or ID sharing | No (except AdMob Advertising ID / `device_id` for license check) |
| In-app purchases | No on Google Play yet; see Financial features below |
| Unrestricted web access / in-app browser | No. The preview WebView is confined to `127.0.0.1` (see below). |
| Ads | Yes (Google AdMob) |

The one item a reviewer will notice is arbitrary code execution: the terminal
and the Run button execute code the user wrote or downloaded. That is the
product, not incidental content — it does not change any answer above, but it
is the reason the listing should keep saying "developer tools" rather than
"learn to code".

## WebView hardening (why "unrestricted web access" is No)

`lib/editor/preview/preview_page.dart` blocks `file`, `content`, `data`,
`intent`, `javascript`, `ftp`, `ws` and `wss` navigation, allows only the
loopback origin, and disables `allowFileAccess` / `allowContentAccess`.

## Financial features

- **Kriya Pro (₹49 / 6 Months Semester Pass via UPI):** Used for free-to-deploy
  app stores and direct APK distribution.
- **Google Play Billing note:** Google Play Billing will be used if/when Kriya
  is published on Google Play, and Play's in-app purchases declaration should be
  enabled for that release.
- **Refund policy:** Full refund within 7 days if license activation fails or a
  technical issue persists (user emails `adityagusain273@gmail.com` with their
  12-digit UPI UTR).
- Real-money gambling, loot boxes, contests: none.

## Target audience and content

- Target age groups: **13+ (Teens & Adults)**. Do NOT select any under-13 age
  group: the app is not directed at children under 13 (COPPA / GDPR-K
  compliant).
- Appeals to children: no.
- News / health / finance / government / regulated category: none.
