# Kriya (Kriya Code) — Privacy Policy

_Last updated: 2026-12-03 · App version 1.0.0_

**Kriya (Kriya Code)** (`com.kriya.editor`) is a mobile code editor and IDE for
Android. It executes your code locally on your device and, at your request,
synchronizes with your GitHub account or connects to third-party AI providers.

## Data we store (on your device only)

- **Your code files** — stored in the app's private storage. Never uploaded to
  our servers.
- **GitHub OAuth token** — if you connect GitHub, the token is stored in
  `EncryptedSharedPreferences` with its key held in the Android Keystore. It is
  sent only to `api.github.com` and `github.com`. You can revoke it anytime via
  *GitHub → Sign out* (which also revokes the grant on github.com) or directly at
  github.com/settings/tokens.
- **AI provider API keys** — if you configure Kriya AI (BYOK), your API keys are
  stored locally in encrypted storage on your device and never sent to us.
- **Crash log** — stack traces and errors are written to a local file. They are
  never automatically transmitted anywhere. Redaction of bearer tokens and API
  secrets is applied before they are written.
- **App settings** — font size, theme, autosave, and extension-install flags
  (local preferences storage).

## Data sent over the network

Code execution is local. There is **no cloud code execution**:

- **Google AdMob (`google_mobile_ads`)** — the free tier displays rewarded ads
  and MREC banners. AdMob collects your Advertising ID, IP address, device
  information, and ad interaction data. For EEA/UK users, a Google User
  Messaging Platform (UMP) consent check is presented to manage ad
  personalization preferences. Upgrading to Kriya Pro removes ads.
- **License revocation check (`LicenseStatusService`)** — sends a pseudonymous
  `device_id` to the activation server (`/api/license/status`) to verify Kriya
  Pro license status and check for revocations. Fails open when offline.
- **GitHub API (`api.github.com`, `github.com`)** — only when you use GitHub
  features. Uses OAuth Device Flow for sign-in, repo browsing, clone/push/fetch,
  and sign-out token revocation.
- **Termux package repository (`packages.termux.dev`)** — only when you choose
  to download a runtime. The app verifies the SHA-256 of every package against
  the published index before installing it.
- **Extension indexes (`raw.githubusercontent.com` and user-added sources)** —
  only when you open Extensions or install a package from a URL.
- **AI Providers (Kriya AI)** — only when you configure an API key and use Kriya
  AI features. Prompts and selected code context are sent directly to your
  selected provider: Gemini, Groq, OpenRouter, GitHub Models, OpenAI, or
  Anthropic.

## What we do not do

- We do not collect or upload your source code, terminal output, or crash logs
  automatically.
- We do not request broad storage permissions (`MANAGE_EXTERNAL_STORAGE`). The
  workspace is app-private.
- We do not request permissions beyond `INTERNET`, `AD_ID` (via AdMob), and
  optionally Termux's `RUN_COMMAND` (only if you install and authorize Termux).

## Target audience & children's privacy

Kriya is intended for users aged **13 and older** (Teens & Adults) and is **not
directed at children under 13** (COPPA and GDPR-K compliant). We do not
knowingly collect personal data from children under 13.

## Changes

Material changes to this policy will be reflected in app release notes and this
document.

The authoritative copy served at the store listing URL is
`https://adityagusain273.github.io/kriya-code/privacy_policy.html`.

Contact: [adityagusain273@gmail.com](mailto:adityagusain273@gmail.com) · Issues:
[https://github.com/adityagusain273/kriya-code/issues](https://github.com/adityagusain273/kriya-code/issues)
