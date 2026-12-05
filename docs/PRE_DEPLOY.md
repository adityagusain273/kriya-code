# Pre-deploy plan — what to close before launch

Companion to [ACODE_COMPARISON.md](ACODE_COMPARISON.md). That document argues
*why* these gaps matter; this one is the execution order, the current state of
each item, and the acceptance test that closes it.

Rules that apply to every task below: no new paid service, no new backend, no
new dependency unless the task cannot be done with what is installed, and
`flutter analyze` + `flutter test` stay clean.

## Status at a glance

| # | Item | Closes | State today |
|---|---|---|---|
| 1 | Extension loop: preview, unload, official index | Ecosystem, distribution | Done — preview, immediate unload, official index published and verified on device |
| 2 | First-run path to a successful Run | Execution promise | Done — onboarding offers Python download with live size/version; editor Run opens download sheet; verified end-to-end on device |
| 3 | Store compliance | Launch | Done (docs + screenshots); the upload itself is still the gate — see below |
| 4 | Crash and startup budget | Low-end devices | Partial — cold start, PSS and idle pass; scroll is 75 → 40–52 ms worst frame, still above 32 ms |
| 5 | Workspace backup/export | Retention | Done — Export project (include/skip .git) round-trips on device |
| 6 | LSP-lite for Python and JS | IDE intelligence | Done — outline, go-to-definition and inline diagnostics, no language server |
| 7 | Git safety: branch, stash, conflicts | Git depth | Done — branch list/create/switch, stash save/pop, divergence-aware pull with merge, conflict list |

## 1. Finish the extension loop

**Why it blocks launch.** A user installs a package and sees nothing change
until they open the right file; a user removes one and is told to restart. Both
read as broken. And with no default source, the Community tab is empty on a
fresh install, which looks like the feature does not exist.

**Work.**

1. *Preview before install.* `ExtensionInstaller` already extracts a package
   into a temporary `.incoming-*` directory and validates the manifest before
   moving it into place — today that move happens without asking, and the UI
   activates it immediately afterwards. Split it: `stage` (extract + validate +
   parse, keep the temp directory) and `commit` (move into `rootDir`), then show
   a preview with `displayName`, `version`, `author`, `description`, the
   languages and their file extensions, snippet and theme counts, and the
   README when present, with an explicit **Install** button. Cancel deletes the
   staged copy.
2. *Unload without restart.* `HighlightEngine`, `SnippetService` and
   `SyntaxThemes` only have registration. Add the inverse of each, keyed by
   extension id, and have `ExtensionLoader` record what it registered so removal
   undoes exactly that — never a bundled pack. Bundled languages and themes are
   not installed packages, so removal can only reach the ids it registered.
3. *Official index.* Create the `bcode-extensions` repo with an `index.json`
   and the three or four packages we ship as examples. Add its raw URL as a
   default source in `ExtensionSourceService` (a default, not a hard-coded
   fetch: the user can remove it). Keep the file small enough to stay under the
   existing parse cap.

**Acceptance.**

- Fresh install → Community tab → Get on an example package → preview shows
  exactly what it adds → Install → open a matching file → highlighting applies.
- Remove it → the file loses the grammar and falls back to plain text in the
  same session, with no restart prompt.
- Update path still works against the official index.

## 2. First-run path to a successful Run

**Why it blocks launch.** The product promise is "the editor that runs your
code". If the first Run tap produces a wall of runtime choices, a 40 MB
download with no progress, or a missing download button, the promise is broken
at the first minute.

**Work.**

1. Onboarding ends by creating a runnable file (it already writes a Python
   Hello World) **and** offering "Download Python runtime (≈X MB)" as the final
   step, with size and version shown before the tap.
2. Runtime download must be cancellable, resumable, and honest about progress
   and failures — recheck `RuntimeDownloadService` against a flaky connection
   and a mid-download cancel.
3. If the user skips the download, the Run tap on that file opens the
   runtime download sheet rather than a generic error.

**Acceptance.** Fresh install on a clean device → onboarding → download Python
→ back in the editor → Run → `Hello from B Code!` in the console, with no
Termux installed and no second trip to Settings. *(Verified on device Realme C25
Android 11: both Flow A via onboarding download and Flow B via editor Play button sheet
run and output `Hello from B Code!` in the console panel).*

## 3. Store compliance

**Work.** `store/privacy_policy.html`, `store/data_safety.md` and
`store/listing.md` exist. What was missing:

- A hosted HTTPS URL for the policy (live at
  `https://adityagusain273.github.io/b-code/privacy_policy.html`) and a support
  email that someone reads.
- Data-safety answers that match the code: see `store/data_safety.md` (files
  stay on device, GitHub token & BYOK AI keys are stored encrypted, no automatic
  crash upload, AdMob + UMP consent on free tier, and `LicenseStatusService`
  revocation check).
- Screenshots that show the three claims in order: edit → run → GitHub.
- The content rating must account for the terminal and GitHub capabilities.
- The 16 KB page-size situation in `store/16kb.md` is launch debt: the first
  internal-testing upload either passes or it does not. Do that upload before
  promising a Play date, and fall back to a GitHub Release APK if it is
  rejected.

**Acceptance.** Internal-testing upload accepted; listing text, policy URL and
support email resolve; every screenshot matches the build being uploaded.

**Where it stands (2026-11-13).**

Written, all checked against the code in this tree:

- `store/data_safety.md` — the Data Safety form answers, the complete list of
  network destinations (six rows, not the three the old draft claimed), the
  crash-log behaviour, permissions, ads, and the content-rating answers with
  their reasoning.
- `store/screenshots/README.md` — what each of the three screenshots must show,
  and why the capture script drives by UI text rather than coordinates.
- `store/listing.md` — the privacy-policy and support URLs pointed at
  `adityagusain273/b-code-app`, which is private, so both 404'd. They now point
  at the GitHub Pages site and the public `b-code` repo.

Captured from the device (Realme C25, 1.0.0+10) with
`tool/capture_screenshots.sh`: `store/screenshots/01_edit.png` and
`02_run.png` are real captures. `03_github.png` is deliberately absent — the
device build has no `GITHUB_CLIENT_ID`, so sign-in reports itself unavailable
and the script exits with a SKIP rather than writing a screenshot of the
sign-in prompt.

Two things the audit found and fixed while writing the form:

- *Settings → Send crash reports* was a no-op: `setCollectionEnabled` was an
  empty method, so the toggle never stopped anything. It is now gated in
  `CrashReporter._log`, relabelled *Write crash log*, and covered by a test.
- `android/settings.gradle.kts` declared the `google-services` and
  `firebase-crashlytics` plugins with `apply false`, and the manifest carried
  a `firebase_crashlytics_collection_enabled` meta-data flag. Neither was
  applied, but a reviewer reading the tree could reasonably conclude Firebase
  was in the app. Both are gone; there is no `google-services.json`.

Two things are still open, neither of which is a code change:

1. **The public privacy-policy page is stale.** `store/privacy_policy.html` was
   updated (extension index disclosure, the crash-log toggle's real behaviour,
   the issue URL) but the push to `adityagusain273/b-code` was rejected: the
   `gh` token has read but not write access to that repo. Publish with an
   account that can push, or the form still points at a policy that omits
   extension downloads.
2. **`store/16kb.md` is the upload gate**, not this item. The first
   internal-testing upload either passes or it does not; do it before promising
   a Play date, and fall back to a GitHub Release APK if it is rejected.

**Not verified, and worth doing before the upload:** the GitHub screenshot on a
build with a real client id, and the whole listing read end to end in the
Console preview. Neither can be done from this machine, which has no write
access to the OAuth app's client id.

## 4. Crash and startup budget

**Work.**

- Get a 3 GB RAM Android 10–12 device (or constrain the emulator to 3 GB and
  4 cores; it is a proxy, not proof).
- Measure cold start with `adb shell am start -W -n com.bcode.editor/.MainActivity`
  and time-to-first-keystroke by typing immediately after the window appears.
- Build a profile APK and watch `adb logcat` for GC pauses, skipped frames, and
  the first-file load on a 5k-line file.
- Targets: cold start under 3 s, no frame over 32 ms while scrolling a 2k-line
  file, under 250 MB PSS at idle with three tabs open.
- If a target is missed, fix in this order: lazy-load the language grammars,
  move whole-file work off the main isolate, trim the startup work in
  `main.dart` before it renders.

**Acceptance.** Numbers written into `docs/MANUAL_QA.md` with the device model
and build hash, and no new crash cluster in the first week.

**Where it stands (2026-11-13).** Profiled on the device instead of guessing:
the per-frame cost is proportional to the number of *lines in the file*, and the
line-number column was half of it. `flutter_code_editor` builds that column as a
`Table` with one row per line, so a 2001-line file walked ~8000 widgets on every
repaint. `lib/editor/line_number_gutter.dart` replaces it with a `CustomPainter`
that lays out the ~25 numbers a viewport can show. Worst frame went from 75 ms to
40–52 ms; average UI build from 32.0 ms to 15.3 ms. Tokenization and the bracket
pass in `BCodeController.buildTextSpan` were ruled out — that method is not
called at all while scrolling (0 calls per frame).

The remaining ~13.5 ms is `RenderEditable` painting the whole-file paragraph;
only a windowed line renderer removes it. That is tracked as its own item, not
silently absorbed here: closing this one to ≤ 32 ms means replacing the single
`TextField` with a virtualized editor, which is a rewrite of the text surface
(find, selection, IME, autocompletion) rather than a fix to it.

## 5. Workspace backup/export

**Work.** One obvious path, not a settings maze: "Export project" in the file
explorer / workspace menu zips the workspace to SAF via the existing
`DeviceImportService.exportFile`, excluding `.git`-heavy paths if the user
chooses. Import already exists ("Unzip Project") — make the pair discoverable
next to each other.

**Acceptance.** Export → uninstall → reinstall → import → every file and
subdirectory intact, including a repo with a `.git` directory, and the editor
opens the restored project without a restart.

## 6. LSP-lite for Python and JavaScript

**Scope.** Three features only: symbol outline, go-to-definition, and inline
diagnostics for the obvious errors. No language server process, no protocol
implementation, no completion rewrite.

**Work.** `lib/lsp/` already holds the completion engine. Add:

- An outline parser per language (indentation blocks for Python, `function`/
  `class`/`const` patterns for JS) feeding a symbol panel or the existing
  symbol index.
- Go-to-definition by resolving the symbol index within the open workspace.
- Diagnostics that are cheap and trustworthy: unbalanced brackets, unterminated
  strings, Python indentation errors, unresolved imports. Anything that needs a
  real parser waits.

**Acceptance.** On a 500-line Python file and a 500-line JS file: outline
matches the file structure, tapping a symbol jumps to the definition, and a
deliberately broken bracket shows one inline diagnostic that clears on fix.

**Where it stands (2026-11-14).** Done, in `lib/lsp/` plus two thin widgets.
No language server, no protocol, no new dependency.

- `source_scan.dart` is the shared pass: comments, string bodies, regex literals
  and line starts are masked out of the source while keeping every offset
  1:1, so a `def` inside a docstring and a bracket inside a string are both
  invisible to the checks below. `visualIndent` (tab = next multiple of 8) is
  shared so a symbol and its diagnostic land on the same column.
- `outline_parser.dart` builds a tree of declarations: Python by indentation
  (`class`/`def`, nested methods attached to their class, a block ending before
  the next declaration at the same or a shallower level), JavaScript by `class`,
  `function`, and top-level `const`/`let`/`var` (arrow and `function` right-hand
  sides become functions, a block ends on its closing brace). Anything the
  patterns do not recognise yields no symbols rather than an exception.
- `diagnostics.dart` runs four cheap rules: unbalanced brackets (one diagnostic
  per line, a mismatched opener dropped so one stray closer is one error, not a
  cascade), unterminated string literals, and Python indentation — mixed tabs and
  spaces, an indent with no block above it, an unindent that matches no outer
  level, and a block opener with no body. Continuation lines are excluded: a line
  inside brackets, after a trailing backslash, or following the closing quotes of
  a multi-line literal may be indented by anything, and treating those as new
  statements is what produced false positives.
- `definition_provider.dart` resolves the word under the caret nearest-first: the
  active buffer, then the other open tabs, then `WorkspaceSymbolIndex` — a
  lazily built, 30-second cache of declarations under the workspace root, capped
  at 400 files and 256 KB per file, skipping `node_modules`/`build`/`.git`-style
  directories. A definition in an open tab wins over the same name on disk,
  because an unsaved buffer is the newer copy.
- UI: `SymbolOutlineSheet` (a searchable, indented sheet opened from the
  command palette → *Go to Symbol*), `DiagnosticsBar` (one row per problem,
  capped at three with a count, tap to jump), and a red marker in the
  `LineNumberGutter` for lines with a diagnostic. Go to definition is a palette
  entry; it opens the file and puts the caret on the declaration.

Checked for false positives rather than only for the happy path: 517 Python
files from the 3.12 standard library (2.6k-line `argparse.py` included) and 400
JavaScript/TypeScript files from two real repositories produce **zero**
diagnostics. A 200k-line minified bundle parses without throwing. On a 2013-line
Python file the full diagnostics pass is ~13 ms and the outline ~5 ms, so the
400 ms debounce is not on the typing path.

Deliberately out: anything that needs a real parse (type errors, unresolved
names, unused imports), completion, and hover. The scope said diagnostics must be
trustworthy, and every one of those needs symbol resolution this deliberately
does not do.

Tests: 35 in `test/lsp_lite_test.dart` — outline extraction and nesting on a
500-line Python file and a 500-line JS file, definition resolution within the
file / another open tab / the workspace index, and diagnostics emitted and
cleared on a deliberately broken bracket, plus the four real-world indentation
shapes that were false positives before they were fixed.

## 7. Git safety

**Work.** `GitService.pull` is fetch + fast-forward, and it refuses to rewind a
branch with unpushed commits — correct, but it reads as broken. Add:

- Branch list, create and switch (with the dirty-tree check the pull path
  already uses).
- Stash: save and restore the working tree.
- A pull that, when fast-forward is impossible, explains the divergence and
  offers merge or rebase instead of a bare refusal.
- Conflict handling can stop at "these files conflict, here is the list, your
  changes are intact" — a conflict editor is not required for launch.

**Acceptance.** On a repo with an upstream change and a local commit: pull
explains the divergence, merge resolves when the files do not overlap, and
stash/restore returns the working tree byte-for-byte.

**Where it stands (2026-11-13).** `lib/github/git_service.dart` (there is no
`lib/git/`) now covers all four bullets, and `git_workspace_page.dart` exposes
them: a branch button lists local and remote branches, creates from HEAD and
switches (refusing when tracked files are modified), a stash button saves and
restores, and a diverged pull is answered with a merge dialog.

- `divergence()` returns ahead/behind against `origin/<branch>`. `pull` fetches
  first, then refuses a diverged or ahead-only branch with both counts and
  changes nothing; only a clean fast-forward reaches `reset --hard`.
- `mergeBranch()` computes the merge in memory (`Merge.commits`) and reports
  the conflicting paths before the working tree is touched. A clean merge is
  written as a two-parent commit, so no merge state is left behind.
- Stash save is tracked-only (no `-u`); untracked files stay put. `pop`/`apply`
  keep the entry when the working tree would be overwritten. A merge that would
  overwrite an untracked file is refused before it starts, because libgit2's
  safe checkout replaces untracked files without asking.
- Rebase is deliberately not offered: a conflict cannot be predicted without
  replaying commits, which is exactly the destructive path this item avoids.

Tests: 26 in `test/git_service_test.dart`, including a pull against a local
bare remote that diverges by one commit on each side, and a merge whose files
overlap (HEAD, worktree and index all unchanged afterwards).

## Language choice: should any of this be rewritten in Rust?

**Verdict: no. Do not rewrite the app, or any part of it, in Rust for v1.**
The measurements below are from the current release APK, not estimates.

### What the app actually ships

Release APK is 42.3 MB because it carries three ABIs. Native libraries are
36.4 MB of that and are stored uncompressed (required for page alignment).

| Component | Size (arm64 slice) | Already native? |
|---|---|---|
| `libflutter.so` — engine, Skia/Impeller, text shaping, GC | 11.2 MB | Yes, C++ |
| `libapp.so` — Dart AOT snapshot, machine code | 6.9 MB | Yes, compiled |
| libgit2 + libssh2 + OpenSSL (`git2dart_binaries`) | 6.4 MB | Yes, C |
| `classes.dex` — Android/Kotlin glue | 1.0 MB in the APK | — |
| Desktop `zstd-jni` natives (`win/`, `darwin/`) | 1.6 MB in the APK | **Dead weight, never loadable on Android** |

The entire Dart source is 1.1 MB across 114 files. Rewriting all of it would
not move a 24.6 MB arm64 slice; a Rust library would *add* 0.3–1 MB per ABI
plus a cross-compile toolchain, and it would not remove a single byte of the
engine, the AOT snapshot, or the git stack.

### Why speed is not the argument either

- Dart release builds are ahead-of-time compiled to machine code. There is no
  interpreter to delete.
- Text layout, raster, image decode and the GC are inside the engine, already
  native. Rust would replace the glue around them, not the work.
- The felt jank on a 3 GB phone comes from memory and main-isolate work:
  whole-file strings, tokenization on the UI isolate, cold-start work in
  `main.dart`, image decoding. All of those have Dart-side fixes (isolates,
  streaming, lazy loads) that cost days, not quarters.
- Every native library we add inherits the 16 KB page-alignment problem we are
  already carrying for `git2dart_binaries` (`store/16kb.md`). Rust binaries
  would need the same flag and the same CI verification.

### What to do instead (cheap, measured)

1. Exclude the `win/**` and `darwin/**` zstd-jni natives in
   `android/app/build.gradle.kts`. They are plain Java resources inside the
   `zstd-jni` jar, not `jniLibs`, so use `packagingOptions.resources.excludes`
   (or `ignoreAssetsPattern`), not `jniLibs.excludes` — the latter will not
   match them. Measured: 1.6 MB in the current APK.
2. Produce per-ABI APKs (`--split-per-abi`) for direct distribution so an
   arm64 phone downloads ~24 MB, not 42 MB. Play already splits the bundle;
   verify the delivered size from the internal-testing track.
3. Re-run the startup/memory measurements in item 4 before optimizing anything.
4. Revisit native code only when a profile shows a specific hotspot that
   isolates cannot fix, and only for that function — full-text search over very
   large trees, diff/merge, or tree-sitter parsing for real LSP later. Tree-
   sitter is C, not Rust; the language matters less than the measured win.

### Rule for future sessions

Do not rewrite working Dart in Rust, C or C++ to "make it fast" or "make it
small". Ship the measurement first. The only native code we own should be code
a profiler demanded.

## Suggested order

1 → 5 → 4 → 2 → 3 → 7 → 6. The extension loop and backup are small and stop
review damage; the startup numbers decide whether anything else needs to move;
first-run and store work gate the upload; git and LSP-lite are the visible
Acode gaps and can follow the internal-testing build.

## Next-session prompt

```text
Continue the pre-deploy work on B Code, a Flutter Android code editor in
/home/advaiti/Desktop/b_code (package com.bcode.editor, Flutter 3.47.1 stable,
Dart 3.13.1).

Read first: AGENTS.md, docs/PRE_DEPLOY.md (status table, sections 1, 4 and 5),
docs/EXTENSIONS.md, docs/ACODE_COMPARISON.md. The working tree already contains
uncommitted extension-package work (lib/plugins/packages/, the extensions page,
tests). Build on it; do not revert or rewrite it.

Session goal, in this order: finish the extension loop, add workspace export,
then measure startup and memory. Nothing else.

Constraints:
- Zero cost. No paid service, no backend, no marketplace, no new dependency
  unless the task is impossible without one.
- Match the existing style. No comments unless they explain a non-obvious why.
- Do not rewrite Dart in Rust/C/C++. Performance work waits for a profile.
- Do not run device UI tests. Build, install, and describe what the user should
  test by hand.
- Builds are offline-cached: never run flutter upgrade/channel, sdkmanager, or
  flutter clean. Prefer CI (push -> GitHub Actions) for release builds; use
  tool/dev.sh only for hot-reload iteration.
- Finish with `flutter analyze` (0 issues) and `flutter test` (all pass).

Task 1 - extension loop (PRE_DEPLOY.md section 1)
a. Split ExtensionInstaller.installArchive / installUrl / installDirectory into
   stage (extract into .incoming-*, validate the manifest, parse, keep it) and
   commit (move into rootDir). Show a preview dialog before commit:
   displayName, version, author, description, every language with its file
   extensions, snippet and theme counts, and the README when present. Cancel
   deletes the staged copy. A failed commit leaves no half-installed directory.
b. Add unregistration to HighlightEngine, SnippetService and SyntaxThemes,
   keyed by extension id. Have ExtensionLoader record exactly what each package
   registered so removal undoes only that and never a bundled pack. Drop the
   "restart to unload" snackbar once removal takes effect immediately.
c. Add the official static index as a default source: create
   extensions-index/index.json in this repo (publishable on GitHub Pages) with
   the example packages, and register its URL in ExtensionSourceService as a
   removable default. It must appear exactly once on a fresh install.
d. Tests: stage -> preview -> cancel leaves nothing installed; install -> remove
   reverts the grammar in the same session; a package cannot override a bundled
   language; the default source appears exactly once.

Task 2 - workspace export (PRE_DEPLOY.md section 5)
Add "Export project" beside the existing "Unzip Project" flow. Zip the workspace
with the ZipEncoder already used by ExtensionInstaller, write through
DeviceImportService.exportFile (SAF), and keep the import/export pair
discoverable in the same place. Test the archive builder with a nested
directory, an empty directory, and a file above 1 MB.

Task 3 - measurements, report only (PRE_DEPLOY.md section 4)
If a device or emulator is already running: cold start with
`adb shell am start -W -n com.bcode.editor/.MainActivity`, idle PSS with three
tabs open, and worst frame while scrolling a 2000-line file in a profile build.
Write the device model, build hash and numbers into docs/MANUAL_QA.md. If
nothing is running, say so and skip; do not start an emulator unless asked.

Also confirm from android/app/build.gradle.kts whether the win/** and darwin/**
zstd-jni resources are still packaged. If they are, add
packagingOptions.resources.excludes for them (they are jar resources, not
jniLibs) and report the APK size before and after.

Do not touch: the first-run runtime download flow, store listing, LSP-lite, or
git branch/stash/conflict work. Those are later sessions.

Report back with: files changed, what the tests prove, the analyze and test
output, any APK size delta, and the manual steps the user should try on device.
```
