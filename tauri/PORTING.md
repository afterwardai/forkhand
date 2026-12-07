# Porting forkhand from SwiftUI to Rust + Tauri

Goal: full feature parity with the Swift app in this repository (`../Sources`, `../Tests`), running on macOS, Linux and Windows.
The Swift source is the specification. It is read only: change nothing outside `tauri/` except CI workflows.

## Layout

| Path | Port of |
| --- | --- |
| `crates/core` | `Sources/ForkhandCore` and `Tests/ForkhandCoreTests`. Pure Rust, no Tauri. |
| `src-tauri` | The state and side effects in `Sources/Forkhand` (`*State.swift`, `AppState.swift`, Keychain, notifications, updates). Exposed as Tauri commands and events. |
| `src` | The SwiftUI views, as React + TypeScript. |

## Rules

- One Rust module per Swift file, snake_case name (`PRRisk.swift` -> `pr_risk.rs`). A pure function stays a pure function with the same inputs and results.
- Port the tests with the code. A Swift test for a module becomes a `#[cfg(test)]` test of the same behaviour. Never weaken an assertion to make it pass.
- Types that cross to the UI derive `serde::Serialize` (and `Deserialize` when sent back) with `#[serde(rename_all = "camelCase")]`.
- Files the app persists keep the Swift JSON format and keys, so both apps can read the same data. Check the Swift `Codable` shape, including date encoding.
- Processes: arguments as a list, never a shell string. Find `git`, `gh`, `claude` and other tools on all three platforms (`.exe`/`.cmd` on Windows, login-shell PATH on macOS).
- Paths: `std::path`, platform data and config directories. No hard-coded `/` or `~/Library`.
- Platform-only features (Keychain, MetricKit, Sparkle) use a cross-platform equivalent (`keyring`, log file, Tauri updater).
- Toolchain is rustc 1.91. Do not upgrade it. `.cargo/config.toml` makes the resolver pick compatible versions.
- Colours come from CSS variables generated from the palettes. No hex values in components. `../design-system` holds the design rules.
- UI copy is the same as the Swift app's.

## Status

Each porting pass appends what it ported and what it left out, with the reason. An unported feature must be listed here.

### Pass 1: core foundation (`crates/core`)

Ported with their tests (`cargo test -p forkhand-core`: 118 tests; clippy clean; built and tested on macOS only):
`process`, `models`, `git_repository`, `pull_request`, `github_client`, `diff_parser`, `agent_detector`, `palette`, `forkhand_themes`,
`app_info`, `pr_detail`, `model_pricing`, `model_maker`, `model_catalog`, `model_options`, `syntax_highlighter`, `file_tree`,
`graph_layout`, `markdown_blocks`, `save_coalescer`, `trail`, `code_excerpt`, `avatar_source`, `stack_detector`, `legacy_migration`,
and `risk` (all of `Risk.swift`, needed by `pr_detail` and `file_tree`). `text` has no Swift file: Foundation path and sort helpers.

The modules this pass left partly ported, and their waiting tests, were completed in pass 3.

Using the foundation:

- Add methods with `impl GitRepository` / `impl GitHubClient` in the new module, on top of `.git(args)` and `.gh(args)`.
- `Shell::run`, `Shell::capture`, `Shell::stream` are async and need a Tokio runtime. Options are `CaptureOptions`
  (stdin, timeout, env, `CancelToken`). Cancel with the token to keep the output; dropping the future also stops the process group.
- On Windows `claude` and `gh` may resolve to `.cmd` files, and Rust refuses some batch-file arguments (newlines among them):
  send prompts and bodies on stdin.
- `search_path()` asks the login shell once and can block for a few seconds: call it from a background thread at app start.
- Swift default arguments are explicit parameters here; the doc comments give the Swift default.
- `chrono` dates serialise as RFC 3339. A persisted type must reproduce Swift's `Date` encoding itself.
- Computed properties (`health`, `shortHash`, `isStaged`, `name`, `hunks`, `title`...) are methods, so they are not in the JSON.
  The command layer or the UI has to supply them.

Differences from Swift:

- Character offsets (syntax and intraline ranges) count Unicode scalar values, not grapheme clusters. In TypeScript index `Array.from(line)`.
- Diffs with CRLF line endings are split into lines (Swift treats `\r\n` as one character and does not split there); the `\r` stays in the text.
- Stopping a command signals its whole process group, then kills it after 2 s. Every command gets the same augmented `PATH`.
- `localizedStandardCompare` is approximated by `text::localized_standard_compare`.
- URLs are `String`s. `AppInfo` takes a `BundleInfo` instead of the Info.plist dictionary and names the running OS instead of always "macOS".
- `SaveCoalescer`'s default timer runs `perform` on its own thread, not the main queue.
- `LegacyMigration` works on a JSON settings map. `src-tauri` still has to choose where settings live, and on macOS read the Swift app's
  `UserDefaults` (current and `co.architect.bettergit`) into it.

### Pass 2: agents, jobs and the factory (`crates/core`)

Ported with their tests (`cargo test -p forkhand-core`: 306 tests, both passes; clippy clean; built and tested on macOS only):
`jobs`, `job_templates`, `jobs_write`, `agent_choice`, `agent_permissions`, `agent_roster`, `agent_scan`, `agent_templates`, `chat`,
`tasks`, `goals`, `goal_presets`, `team`, `team_templates`, `fleet`, `sessions`, `session_analysis`, `session_indexer`, `listeners`,
`board_mirror`, `work_board`, `shift_log`, `run_ledger`, `run_preview`, `run_tally`, `run_trend`, `decisions`, `harness`,
`factory_config`, `skill_packs`, `pipeline_stage`, `views_list`, `local_work`. `swift_json` has no Swift file: Swift's date encodings,
data and cache folders, atomic writes.

The Linux and Windows branches (process scan, PowerShell hand-off script, Windows path matching) have not been compiled for or run on
those systems. The non-macOS process scan was type-checked on macOS.

`JobRunner::execute`, `jobContext` and the tests that waited for other modules were ported in pass 3.

Using it:

- Stores take an optional base folder; `None` is the Swift app's own (`<data dir>/forkhand/...`).
- The listeners file (`<data dir>/forkhand/listeners/<SessionIndexer::encode(repo)>.json`, ISO 8601) is read and written by `src-tauri`.
- `AgentSession` serialises as the Swift cache does: dates are seconds since 2001-01-01 (add 978307200 for Unix time).
- `ScanProvider` holds the API key and is not serialisable. Build it in `src-tauri` from the keyring and settings.
- Opening the terminal window for a hand-off, and finding installed apps, is `src-tauri`'s job: `Harness::detect`, `Harness::script` with
  `ScriptKind::current()`, and `Harness.launcher` where there are no app bundles.
- Calendar functions take `now` and a time zone (`chrono::Local` in the app).

Differences from Swift:

- Windows: the `claude` prompt goes on stdin; permission rules write paths as `//c/...`; task file names also replace `\` and `:`;
  paths are compared without regard to case or separator; session file lists use `/`; arguments to a batch-file `vercel` lose line breaks.
- Running agents: macOS uses `lsof` and `ps` as before; Linux and Windows read the process table. Windows shows only the working
  folder of processes the user may open.
- The hand-off script is zsh on macOS, bash on Linux and PowerShell on Windows. The PowerShell one tells the tool to read the task file
  instead of passing the task as an argument.
- Skill packs never follow links: a skill whose folder or `SKILL.md` is a link is ignored.
- Skill files are read only up to their first 4000 bytes.
- Date decoders accept both Swift encodings. JSON key order can differ from Swift's sorted output.
- Ties that Swift leaves to dictionary order (stack names, report findings, permission decisions) are deterministic.

### Pass 3: review, pull requests, reports and wiki (`crates/core` complete)

Ported with their tests (`cargo test -p forkhand-core`: 440 tests, all passes; clippy clean; built and tested on macOS only; not yet
compiled for Linux or Windows):
`activity`, `architecture_report`, `commit_actions`, `conflict_radar`, `feedback`, `git_adviser`, `inbox`, `insights`, `live_sync`,
`owner_grouping`, `pr_action`, `pr_commits`, `pr_link`, `pr_report`, `pr_risk`, `pr_status_brief`, `preview_post`, `pull_preview`,
`readiness`, `report_kit`, `review_inline`, `review_post`, `review_report`, `wiki_build`, `wiki_deep`, `wiki_markdown_html`,
`wiki_site`, `wiki_vault`, `working_changes`, and `JobRunner::execute` in `jobs`.

Every file in `Sources/ForkhandCore` now has a module. Nothing in core is left out. Long CSS, script and prompt text is in
`crates/core/assets`, filled in with `text::fill`.

Review and wiki HTML and markdown, prompts, and architecture and PR reports were compared with the Swift output on the same inputs.
They matched apart from the date format and the order of ties noted below.

Using it:

- `JobRunner::execute(kind, &context, &Execution)` returns `Finished` or `JobError`. `Execution` carries the repository, provider,
  budget, note, `CancelToken` and event sink. A cancelled wiki build ends with `Failed("Cancelled.")`.
- Calendar functions in `activity` and `insights` take the time zone and the first day of the week.
- Names that differ from Swift: `create_branch_at`, `commit_selected`, `StashEntry.reference`, `post_review_with_comments`,
  `count_category`, `ReviewLane::all()`, `WikiSite::html_themed`, `wiki_deep::Checked` (result of `WikiMarkdown::process`), and
  `GitHubClient::gh_with_stdin` (Swift's `gh` closure property).

Differences from Swift:

- Report and wiki dates are always "Jan 15, 2027" style in local time, not formatted for the system locale.
- Ties that Swift leaves to dictionary order (languages, wiki areas, short paths in inline comments) are deterministic.
- `reply_to_thread` sends the body on stdin (`-F body=@-`).
- `Readiness::scan` and the wiki vault read walk folders in sorted order and do not follow linked folders.

Swift behaviour kept on purpose, to fix in both apps if wanted:

- The pages `WikiStructure.fillGaps` adds name entry points and code files, not each area's sample files (Swift's type inference drops
  them).
- Wiki citation checks (`WikiStructure.ground`, `WikiMarkdown`) trim a leading ".", so paths in dot folders such as `.github/` are dropped.

### Pass 4: state, commands and the frontend foundation (`src-tauri`, `src`)

Checked on macOS only: `cargo build`, `cargo clippy --all-targets`, `cargo test`, `pnpm build`, `pnpm test`. A debug app opened on a
temporary repository with `FORKHAND_HOME` loaded the window, read the snapshot and called back; `--capture` drew a page. The shell
was looked at in a browser with the Rust snapshot and stand-in answers for the other commands. Nothing was compiled for Linux or
Windows. No agent was started, nothing was posted and no real key, settings or repository were used.

`src-tauri` (one module per state file, plus `snapshot`, `pure`, `commands`, `report`, `menu`, `capture`, `diagnostics`, `updates`,
`settings`, `keys`, `paths`, `host`):

- Every action of `AppState` and the `*State.swift` files, run sessions, listeners, live sync, hand-off, wiki vault, line notes,
  push and pull previews, notifications, diagnostics, updates, keyring, and import of the Swift app's `UserDefaults` on macOS.
- State goes to the window as slices (`state` events and `snapshot`); failures reject with `Failure`. A new command must be added
  to the list in `commands::handler()`.
- `FORKHAND_HOME=<folder>` keeps everything under that folder and skips the keyring and the settings import.

`src` foundation: typed commands, events and slices (`lib`), theme variables for all ten themes (`theme/palettes.css`, generated:
`UPDATE_THEMES=1 cargo test -p forkhand themes`), shared components (controls, patterns, avatars, model marks, Markdown with
Mermaid, diffs with line notes, sandboxed report frame), and the shell: top bar, branch search, sidebar, path bar, Views menu,
command palette, shortcuts, failure and new-branch sheets, toasts and notifications, menu events and the keys for systems without
a menu bar.

The screens were ported next (pass 5).

Left out:

- The development flags `--wiki-plan`, `--wiki-deep-html`, `--wiki-html`, `--visualize-html`, `--review-html` and `--snapshot`
  (only `--capture` exists), and `Bench`, `Snapshot` and `WebWarmup`.
- Auto-update works only once `plugins.updater` (endpoint and public key) is set in `tauri.conf.json`; it is not set. Until then
  "Check for Updates" is not in the menu.

Differences from Swift:

- The native menu is macOS only; on Windows and Linux the window binds the same keys with Ctrl (sidebar: Ctrl+Alt+S).
- Settings is a page, not a second window. Icons are Lucide, looked up by SF Symbol name.
- State belonging to a repository is reset when the main worktree changes. Late updates from the previous repository's runs and
  chats still go to its files.
- Model-written HTML is served from `report://` into a sandboxed frame. Capturing it uses an offscreen WKWebView on macOS and a
  headless Chromium or Edge elsewhere (needs one installed).
- Activity weeks start on Sunday.
- `@tauri-apps/api` and `@tauri-apps/cli` are held at 2.12 to match the `tauri` crate that rustc 1.91 resolves to.

### Pass 5: the screens (`src/work`, `src/runs`, `src/review`, `src/repo`)

Every screen and sheet listed in `src/VIEWS.md` is ported. View-only rules live beside the views (`logic.ts`, `util.ts`) with vitest
tests; they mirror private helpers of the Swift views.

### Pass 6: gaps and integration

Added commands and slice data so the window no longer copies these rules: PR risk files, live-sync note, review body for ticked
comments, readiness level and next steps, work-attention text, wiki page bodies, a question's remaining text, the board narrowed to a
goal, permission rules of denials, fresh risk verdicts, pushed state of a worktree, HEAD's log, changed built-in agents. Added
commands for retrying a failed scan, clearing models, opening and saving reports and the wiki, editing chat messages, checking unsaved
board values and opening a file with its program. Fixed: Activity not re-reading git, reading a key not updating Settings, built-in
agent templates missing from the window, theme swatches, tab scrollbar, missing icons, submenus, Mac-only wording on other systems,
and some layout faults (jobs table, chart labels, new-task form).

Checked on macOS only: `cargo build`, `cargo clippy --all-targets -- -D warnings`, `cargo test`, `pnpm build`, `pnpm test`,
`pnpm tauri build` (`.app` and `.dmg`), and a start of `pnpm tauri dev`. The screens were walked in a debug bundle with
`FORKHAND_HOME`, a temporary repository and stand-in `gh` and `claude` programs, in the dark and light themes, using a temporary
snapshot hook that was removed afterwards. One commit was made in the temporary repository from the Changes page.

Not verified:

- Linux and Windows: nothing was compiled or run for them (no targets installed locally). `.github/workflows/tauri.yml` builds and
  tests all three, and has not run yet.
- Anything that starts an agent, streams a chat reply, hands off to another tool or writes to GitHub.
- Native menus and file dialogs, notifications, updates, "Open in browser", "Save HTML…", "Save image…", drag to resize, and most
  keyboard shortcuts. Clicks in the walk were scripted, so hover and outside-click behaviour was not exercised.
- Light and dark were looked at; the other eight themes only as swatches.
- Screens were not compared side by side with the running Swift app. A search for the Swift views' button, label and help text found
  no missing text in reachable views; that does not prove behaviour matches.

Differences from Swift, besides those listed for earlier passes:

- Editing or removing a chat message saves the thread at once, and does nothing while a reply is arriving.
- "Open with Default Program" works only for files that exist inside the repository.
- "Open in browser" writes the page to a temporary file first.
- Charts, menus, popovers and context menus are drawn by the app, not by the system.
- On Windows and Linux the system title bar sits above the app's top bar.
- The bundles are not signed or notarised, and there is no update feed.
- It uses the Swift app's data folders, so running both at once on one repository can overwrite each other's runs, tasks and chats.
- Some rules still exist twice, in Rust or the Swift view and in TypeScript (for example the commit summary placeholder).

### Pass 7: upstream commit `e30e499`

Ported the later Swift commit `e30e499`: following the system's
light or dark setting, window buttons at the left of the top bar and a right side that gives way in steps, the Overview's "Recent
agent runs" and "Recent actions" (`activity_feed.rs`, with its four tests), six conflicts shown open, a smaller empty "cleared" card,
the "Agent session" heading, and wrapped lines in the Agents "Now" column. Seen in a debug bundle on macOS: the two new panels, the
setting switching themes at start and when turned on, and the narrow top bar (by narrowing the bar, not the window).

Not verified for this commit: a change of the system's appearance while the app runs, where the window buttons land, the "Now"
column with a working agent, and the "Agent session" heading.

Differences: with the setting on, the window itself follows the system (so the system can be read), even if a theme of the other
shade is picked. In the narrowest top bar the branch button may shrink below the Swift app's minimum width so nothing is cut off.

The porting run was stopped before a final full check: tests, clippy and the release bundle were not re-run on the pushed state.
