# Decision log

This log records Pilcrow's design decisions and why they were made.
Entries are append-only, newest last. Keep earlier entries and their numbers,
and append a superseding entry when a decision changes.

Read it as history. Each entry's status was true when it was written, and a later
entry wins where they disagree. For example, D-22's clipboard-first Finish
replaced D-20's approval preview. Early entries were written while the app was
being built with AI coding agents. "User" is the maintainer, "Claude" and other
model names are the agents, and "Benji" is the maintainer's earlier private
project that some ideas came from. For current behaviour, see the
[user guide](using-pilcrow.md) and [Core contract](core.md).

---

### D-01 · Core holds identity, timing, geometry and message assembly; the App holds macOS APIs
- **When / who:** 2026-11-20 · Claude, from the Benji package split
- **Why:** Keeps everything that matters testable under `swift test` with no windows, microphone or permissions.
- **Status:** Active.

### D-02 · Toggle annotation with a configurable Carbon chord plus a menu command
- **When / who:** 2026-11-20 · Claude, from Benji D-28, D-41, D-42, D-139
- **Why:** `RegisterEventHotKey` needs no Input Monitoring or Accessibility. A toggle (not hold) leaves the drawing hand free. The menu command is the fallback if registration fails.
- **Status:** Proposed.

### D-03 · A mark gets a stable number at stroke start; undo removes its transcript reference too
- **When / who:** 2026-11-20 · Claude
- **Why:** Numbers are never recycled, so `[n]` in the words always matches the badge in the image.
- **Status:** Proposed.

### D-04 · Bind each mark to a timestamped frame and a display; burn red strokes and numbers into the exported pixels once
- **When / who:** 2026-11-20 · Claude, from Benji D-50, D-96
- **Why:** What the user saw and what the agent receives must match. Capture excludes the overlay, then Core Graphics draws the stored strokes onto the image.
- **Status:** Proposed.

### D-05 · Align pen events and audio on one monotonic session clock; insert `[n]` after the word being spoken at stroke-down
- **When / who:** 2026-11-20 · Claude
- **Why:** Deterministic and explainable. In silence the number goes between the adjacent words. Review lets the user move a misplaced number.
- **Status:** Proposed.

### D-06 · Evaluate on-device SpeechAnalyzer first; fall back to WhisperKit or FluidAudio against the same offline timing fixture
- **When / who:** 2026-11-20 · Claude
- **Why:** Per-word timestamps from SpeechAnalyzer are unverified. Decide on evidence, not assumption.
- **Status:** Open until the speech spike runs.

### D-07 · Preview one transcript-plus-images message; show "sent" only on confirmed delivery; clean up temp files after consumption or cancellation
- **When / who:** 2026-11-20 · Claude, from Benji D-30, D-99, D-100
- **Why:** Capture consent and handoff consent are separate. Cancel or timeout sends nothing.
- **Status:** Proposed.

### D-08 · Stable local signing identity for development; a separate owner-run Developer ID path for releases
- **When / who:** 2026-11-20 · Claude, from Benji D-53
- **Why:** Ad-hoc re-signing makes macOS drop granted permissions on every rebuild.
- **Status:** Proposed.

### D-09 · The project is called Pilcrow
- **When / who:** 2026-11-20 · User
- **Why:** The pilcrow (¶) is the proofreader's paragraph mark, which fits redlining. Namespace is acceptable: a small Swift iOS editor and an Android Markdown app use the name; no Mac product or Homebrew collision was found. Not legal clearance.
- **Alternatives:** Subpunct (cleanest namespace, awkward to say), Paragraphos (long), Bistre, Adscript, Dele. Rejected earlier: Gules, Nib, Scrim, Sanguine, Obelus, Caret, Stet and others, mostly for clashes with existing tools.
- **Status:** Active.

### D-10 · macOS 26 and later only for v1
- **When / who:** 2026-11-20 · User
- **Why:** Matches the maintainer's Mac and Apple's new SpeechAnalyzer. Smallest test matrix.
- **Status:** Active.

### D-11 · MIT license
- **When / who:** 2026-11-20 · Claude
- **Why:** Matches the small-app tone and the licenses of the candidate dependencies (KeyboardShortcuts, WhisperKit, FluidAudio). Avoid linking FluidAudio's text-to-speech target, which may pull in GPL-licensed eSpeak NG. `perfect-freehand-swift` has no license file, so it is not a dependency; reimplement the smoothing.
- **Status:** Active.

### D-12 · First end-to-end agent target: Codex CLI
- **When / who:** 2026-11-20 · Claude default; the maintainer has not chosen
- **Why:** Codex is the only agent with a documented image flag (`codex -i`), so delivery of the pixels can be verified. Other agents get the same prompt with absolute image paths.
- **Status:** Open. Confirm which agent the maintainer uses most.

### D-13 · Mark placement with overlapping words: after every word that has started
- **When / who:** 2026-11-20 · Claude, from an Opus 5.5 review finding
- **Decision:** A mark's slot is the number of words whose start is at or before the stroke's pen-down time. For non-overlapping words this is the same as D-05 (half-open `[start, end)`, gaps go after the earlier word). With overlapping words it keeps spoken order: a mark never lands before a word that had already ended. Words or strokes with non-finite times are handled as documented in `docs/core.md`.
- **Why:** The D-05 wording ("after the word being spoken") put a mark before a short word that ended before pen-down when a long word overlapped it.
- **Status:** Active. Refines D-05.

### D-14 · Model roles for building Pilcrow
- **When / who:** 2026-11-20 · User
- **Decision:** Claude Opus 5.5 orchestrates and reviews all code and docs. Development is delegated to Codex models: Sol 6.2 for the hardest AppKit and speech work, Sol 6.1 for substantial features, Terra for well-defined pieces, Luna for small or mechanical tasks (the tiering is Claude's proposal).
- **Why:** One strong reviewer over faster builders. Delegates skip their own review step; the Opus review replaces it.
- **Supersedes:** the earlier split (GPT-6.2 Astra for design, Grok 4.7 Fast for research and scaffolding), which built milestone 1.
- **Status:** Active.

### D-15 · No modal dialogs while the overlay is on screen
- **When / who:** 2026-11-20 · Claude, after the maintainer's first live test
- **Decision:** Nothing that blocks input (modal alerts, sheets) may appear while overlay panels are up. Screen Recording is checked (preflight only) when a session opens; if it is off, drawing works normally and the toolbar shows a non-blocking notice with "Enable…". "Enable…" ends the session first, then requests access; System Settings opens only if access was requested before and is still refused. Esc, the hotkey and Finish must work in every state.
- **Why:** In the live test on macOS 26 without Screen Recording, a modal alert appeared after the first stroke while the screen-saver-level canvas still covered every display and caught the mouse. Clicks were discarded and the hotkey and Esc were deferred or ignored, so the user was locked out of the mouse.
- **Supersedes:** the milestone 1 permission alert (built under D-07 and the review fixes).
- **Status:** Active. Fix in progress; needs a re-run of the live test.

### D-16 · Direction: redline review, not recording
- **When / who:** 2026-11-20 · User chose "differentiate" after an Opus 5.5 comparison with Scrawl
- **Context:** [Scrawl](https://github.com/kitlangton/scrawl) (MIT, by Kit Langton) is a more mature, video-first tool for showing an agent a problem: it records the screen, voice and ink, picks keyframes, builds a contact sheet, and hands off by paste, an agent skill and a CLI (natively to OpenCode).
- **Decision:** Pilcrow stays still-image and review-first: precise numbered marks tied to the spoken words, an approval gate before anything is sent, a per-mark fix list, direct delivery to coding agents, and a loop that verifies the agent's fix mark by mark. Pilcrow does not try to match Scrawl's recording features.
- **Alternatives:** contribute to Scrawl instead (good for small fixes, not for this thesis); fork Scrawl (would take on Rust + GPUI, against Pilcrow's Swift-only design).
- **Status:** Active.

### D-17 · Adopt Scrawl's lessons on permissions, packaging, overlay input and image legibility
- **When / who:** 2026-11-20 · Claude, from the Opus 5.5 comparison; follows the D-15 live-test failure
- **Decision:**
  1. **Start nothing until Screen Recording is granted.** The hotkey opens no overlay without it; it brings forward a normal (non-overlay) permissions window instead. Access is confirmed with a real one-frame capture, not only `CGPreflightScreenCaptureAccess` (which can be stale). Supersedes D-15's "drawing works without permission".
  2. **Signed `Pilcrow.app` now** (moves D-08 out of the backlog): a bundle with a stable ID and a stable local signing identity, so permissions attach to Pilcrow, not to Terminal, and survive rebuilds.
  3. **Overlay input model:** the canvas is click-through by default; it catches the mouse only while ⇧ is held (modifier flags are polled, which needs no permission). Esc finishes and ⌘Z undoes via Carbon hotkeys registered only while a session is open. No Accessibility or Input Monitoring. Marker/Pointer modes go away. The menu bar stays reachable.
  4. **When to take a new screenshot:** at the first stroke of the session, and again at the next stroke after the user clicked or scrolled the app underneath (seen with a global mouse monitor, which needs no permission).
  5. **Legible images for agents:** number badges at least 24 px tall in the exported image; images and crops capped at 1600 px long edge and about 1.56 MP (Scrawl's blind-reading results). Replaces the 1568 px / 1.15 MP placeholders.
  6. **Word timing:** SpeechAnalyzer's `SpeechTranscriber` with `.audioTimeRange` gives per-run timing (as Scrawl uses it); timings are treated as estimates and carried with an `estimated` flag. Narrows D-06.
- **Status:** Active.

### D-18 · Build order for the differentiators
- **When / who:** 2026-11-20 · User chose all four; Claude set the order
- **Decision:** Wave 1: App input/permission model (D-17.1, .3, .4), the `.app` bundle (D-17.2), and in Core the per-mark fix list plus the Core API cleanups. Wave 2: wire App to Core, approval preview, direct delivery to Codex and Claude Code (CLI + agent skill, MCP later), speech. Wave 3: the verify loop. Each step is reviewed by Opus 5.5 (D-14).
- **Status:** Active.

### D-19 · Local signing: Apple Development identity first, self-signed fallback
- **When / who:** 2026-11-20 · Claude, from the Opus 5.5 review of the packaging
- **Decision:** D-08 is now active through D-17.2. For local builds, sign with an existing Apple Development identity (`PILCROW_SIGN_IDENTITY=<SHA-1>`): its designated requirement is Apple-anchored and stable, and it needs no keychain writes. Contributors without an Apple account use the self-signed "Pilcrow Local Signing" identity (`tools/create-local-signing-identity.sh`, built with the system `/usr/bin/openssl`). Ad-hoc signing still works but resets permissions on every rebuild, and the build script warns. Developer ID with notarization remains the release path. Launch with `open build/Pilcrow.app` so permissions attach to Pilcrow, not Terminal.
- **Supersedes:** D-08's status "Proposed".
- **Status:** Active.

### D-20 · Delivery v1: approval preview, then clipboard, Codex CLI, Claude Code or MCP
- **When / who:** 2026-11-21 · User chose all four destinations; Claude set the mechanism (resolves D-12)
- **Decision:** After Finish, a normal Preview window shows the exact text and the images actually written; nothing leaves until Send. Destinations: Copy to clipboard (text with absolute image paths, plus the image files); Codex CLI and Claude Code run in Terminal in a remembered project folder through a generated `send.command` opened with `open -a Terminal` (no Automation permission); MCP through `pilcrow-mcp` (D-21). "Sent" is shown only after the step really succeeded. Details: [Architecture](architecture.md#delivery).
- **Why:** The approval gate is a core differentiator (D-16). A `.command` file avoids the Apple Events permission that scripting Terminal would need.
- **Supersedes:** D-12 (Codex CLI only, open).
- **Status:** Active.

### D-21 · Outbox and a read-only MCP server
- **When / who:** 2026-11-21 · User asked for MCP; Claude set the design
- **Decision:** On Send, approved messages are copied to `~/Library/Application Support/Pilcrow/Outbox/<id>/` with `manifest.json` (`OutboxManifest` v1 in Core). Items are kept 24 hours. `pilcrow-mcp`, bundled in the app, serves over stdio only items the user sent to MCP, read-only, with tools `pilcrow_latest`, `pilcrow_list` and `pilcrow_get`. It never writes, captures or uses the network.
- **Why:** Scrawl has no MCP server; serving only approved items keeps the approval gate intact.
- **Status:** Active.

### D-22 · Finish flow: clipboard first, a tiny HUD, review only on demand
- **When / who:** 2026-11-21 · User, after calling the approval preview window and its proposed redesign "pathetic"
- **Principle (user):** minimal input, maximum efficient and performant output. No forms.
- **Decision:** Finishing a session puts the message (words with `[n]` plus the images as files and paths) on the clipboard immediately and shows a small HUD next to the pill: a strip of numbered crops, the first line of what was said, and "⌘V into your agent". Nothing leaves the Mac until the user pastes, so the paste is the approval. A review window opens only on request from the HUD. Terminal launch (Claude Code, Codex) and MCP stay available as secondary actions, not the default.
- **Why:** The preview window put the raw agent text, file paths and controls in front of the user and asked for input on every session. Pasting into the agent the user already has open works with every agent (Claude Code, Codex, T3 Code, Conductor) and needs no extra permission.
- **Supersedes:** D-20's preview window as the default step (its destinations remain, as secondary actions).
- **Status:** Active; to be built after voice.

### D-23 · Voice: on-device SpeechAnalyzer with word timings
- **When / who:** 2026-11-21 · User asked whether Benji's local voice would do; Claude chose
- **Decision:** On-device `SpeechAnalyzer` with `SpeechTranscriber` (`.audioTimeRange`, volatile results), `DictationTranscriber` as fallback; microphone captured only during a session with `AVAudioEngine`, never stored or sent; model downloaded only when the user clicks. Microphone and model are not required to start a session; without them marks still work.
- **Why:** Benji's shipped path (`SFSpeechRecognizer`, text only) has no word timings, which Pilcrow needs to place `[n]`, and needs the Speech Recognition prompt; Benji's own D-161 already planned the move to SpeechAnalyzer, and Scrawl ships it. Benji's audio-capture robustness (device changes) is reused as a lesson.
- **Supersedes:** D-06 (open).
- **Status:** Active; in progress.

### D-24 · The HUD is one row; Review is buttons, not a form
- **When / who:** 2026-11-21 · Claude, from Opus 5.5 UX reviews against the maintainer's bar (minimal input, maximum output)
- **Decision:** The finish HUD is a single non-activating row (about 320 × 56 pt, bottom right of the screen the session ended on): a stacked crop thumbnail with a count, "Copied · ⌘V", and icon buttons for Review, the remembered agent and Discard (always last; Undo for 4 s). Review opens only on request: one-click Copy, Claude Code, Codex, MCP, Show in Finder and Discard, above a grid of numbered crops with the spoken words; no pop-ups, folder rows or raw text; a project folder is asked only on an agent's first use. A failed save keeps the capture and says so. Clipboard items are marked transient.
- **Refines:** D-22 (which described a crop strip plus the first spoken line).
- **Status:** Active. Open question for the live test: whether terminals such as iTerm2 and Ghostty paste only the image files instead of the text; if so, the clipboard becomes text-only (the text already holds the image paths).

### D-25 · Drawing: one gesture, automatic shapes, tidy only when confident
- **When / who:** 2026-11-21 · User chose the "middle" option after comparing Claude's tool-picker mockup with Fable 5.2's no-tools critique side by side
- **Decision:** There is no tool picker and no tool keys. Hold ⇧ and drag, as today; Pilcrow classifies each stroke at pen-up. A closed loop is an **area**: when it is confidently a rectangle or an ellipse it is redrawn as a clean shape at once; otherwise the ink stays as drawn. An open stroke that starts on an existing mark is an **arrow** linked to that mark: the ink stays and an arrowhead is added at the end. Any other open stroke (underline, cross-out, scribble) stays a plain **mark**. A ⇧-click without movement drops a numbered **pin**. One colour and one width. ⌘Z removes a wrong guess together with its mark. The mark's kind and link go into the agent message.
- **Why:** Minimal keys, UI and learning (user's bar). A picker is a mode on a tool whose point is no modes; ⇧1–4 would swallow `! @ # $` in the app underneath; hold-to-snap taxes every mark. The user still wanted clean rectangles and circles, so confident shapes are tidied.
- **Alternatives:** four-tool picker with ⇧1–4 and hold-to-snap (Claude's mockup); recognise but never change the ink (Fable 5.2).
- **Status:** Active; in progress.

### D-26 · Minimal pill, receipt HUD, two-key shortcuts the user can change
- **When / who:** 2026-11-21 · User, after a live test ("I don't like the ui/ux" of the pill and HUD; "allow for 2 max keys pressed and also allow user to update those keys"), choosing from Fable 5.2's critique
- **Decision:** While drawing, the pill is a mic dot and "esc" (click it to finish); a red ring at the pointer shows that ⇧ is drawing; a one-line hint sits by the pointer for the first few sessions only. No mark count, Undo, Clear pass or live caption; errors still show. After Finish the HUD is a receipt: thumbnail with count, "Copied · ⌘V", "click to review"; no icons; it fades on its own. Discard and agent sends live in Review and the ¶ menu. Shortcuts are at most two keys (one modifier other than ⇧ plus one key, or a single F-key): default ⌥D starts and finishes, Esc also finishes, ⌘Z undoes. ¶ → Shortcuts… opens a small window with two recorders (Start / finish, Undo mark).
- **Supersedes:** D-24's HUD icons; the previous three-modifier start default.
- **Status:** Active; in progress.

### D-27 · Clipboard keeps text and images; per-mark words follow the sentence
- **When / who:** 2026-11-21 · User chose to keep text + images after T3 Code pasted only the images; Claude set the word rule after the live transcript showed repeats and misassigned words
- **Decision:** The clipboard keeps the text and the image files (D-24's open question closed). The transcript keeps only finalized speech plus the current volatile tail, so no phrase appears twice. Each mark's words are the sentence spoken around it, each word belonging to one mark, with fillers and immediate repeats removed in the per-mark lines.
- **Status:** Active; in progress.

### D-28 · Forgiving shape recognition and arrowheads
- **When / who:** 2026-11-21 · User, after the round-3 live drawing test
- **Decision:** Tidy clear single loops using corners and straight runs for boxes, and curved outlines for ovals. Trim lead-ins and overshoots that return to the loop. Draw tidy shapes in the loop's frame-aligned bounds. A straight shaft can point from, to, or between pins and areas within a 20 pt margin. A short reverse hook on the same stroke or a following V can supply a hand-drawn head, including for an unlinked arrow. Pilcrow draws a clean head and keeps the original samples. A separate V uses the shaft's badge (see the amendment for undo).
- **Why:** The round-3 captures showed clear hand-drawn boxes and ovals keeping their wobbly ink, arrow shafts missing nearby marks, and a separate arrowhead getting its own number.
- **Supersedes:** D-25's strict outline fits and start-only arrow links. The original gestures and automatic pen-up classification still apply.
- **Status:** Implemented and covered by replay of the two round-3 captures.

**Amendment · 2026-11-21.** Compare box and oval fit errors and keep tails as freeform ink when they stray beyond the loop's margin. Arrows use straighter shafts and can link to areas or pins drawn later in the same frame. The tip can look ahead along the shaft to reach a nearby target. Longer drawn heads can work in one stroke, and a separate V or short barb can set the tip at either end. Absorbed gestures keep their original samples under hidden IDs and release their provisional badge numbers. Undo restores the shaft if the head changed it. If the shaft already looked the same, undo removes both. Export and the overlay paint ink before badges. Local stroke recordings use schema 3 and voice timing goes under `debug/`.

**Amendment · 2026-11-21, review re-check.** The tip look-ahead applies only to strokes that already show as arrows (a drawn head or a source link), so a plain line ending near a mark stays a line. Links to undone marks count as free ends, so a redrawn target takes them over. A head whose shaft was undone cannot absorb new ink. Two-barb contact precision, the start-end head rule, consistent undo grouping for multi-part heads and the start-end margin cliff are in the backlog.

**Amendment · 2026-11-23.** Scale box edge deviation with the edge chord, capped by the short side, and keep the drawn loop bounds. A V can set the head at either end. A single barb must touch the pen-up end within 6 pt. Two consecutive barbs can reach 14 pt when they open back on opposite sides, have similar lengths and meet the 3 s gesture windows. V legs use chord deviation to tolerate sample jitter. A stroke with a head or target can look back from its start by up to `min(40, 0.15 × chord)` pt. Undo handles all absorbed heads together and restores the shaft's pre-head shape and direction when they changed. It removes the shaft when the visible result was already the same. A restored shaft's head window also runs for 3 s after undo.


### D-29 · Mark badge icons
- **When / who:** 2026-11-22 · User chose the mark badge.
- **Decision:** Use a disc with a pilcrow cutout for the menu bar and app icon. The menu icon turns red during annotation; the app icon places the red badge on a light rounded plate.
- **Status:** Implemented.


### D-30 · Smaller menu and Story Settings
- **When / who:** 2026-11-22 · Owner approved direction A, "Story".
- **Decision:** The status menu has four actions: Start annotating (Finish annotating during a session, with the current start shortcut as a hint), Review last capture…, Settings… (⌘,) and Quit Pilcrow (⌘Q). A separator precedes Settings. Only transient shortcut/result warnings and Screen Recording needed… appear above them when relevant. Copy, Finder and Discard stay in Review. A single 440 pt Story Settings window replaces the Shortcuts and Permissions windows: the three-step reminder contains the editable shortcut keycaps, followed by agent setup commands and quiet access/capture footers. Settings uses the existing recorder validation, hotkey conflict handling and permission recovery paths. Agent setup copies a command for the running bundle's MCP executable; it makes no connection claim.
- **Why:** The owner found the menu cluttered and the previous settings mockup form-like. Story teaches the flow in the same lines that edit the shortcuts.
- **Supersedes:** D-26's separate Shortcuts window and menu Discard placement; the separate Permissions window.
- **Status:** Implemented; build, unit tests and offscreen previews cover the change. Human interaction and permission flows await a live run.


### D-31 · Words in images, automatic MCP access and user-scope setup
- **When / who:** 2026-11-22 · Owner approved all three delivery changes.
- **Decision:** Render each mark's D-27 cleaned per-mark words directly into its exported crop, with its numbered badge and grey kind label on a white strip below the screenshot. Frames get a panel listing spoken marks in mark order. Wordless marks get no strip; wordless frames retain the existing output. Use 16 px Helvetica body text, the on-screen badge renderer and a thin divider. Keep the final PNG within 1,600 px per edge and 1.56 MP, with badges at least 24 px tall. Shrink screenshot pixels while preserving the original source crop rectangle; never shrink the caption font. Limit a crop strip to eight text lines and a frame panel to 40% of final height; truncate with an ellipsis and grey “(full words in the message)”. Keep full words in the text message, the clipboard's text and files, and the v1 manifest. Only `message-for-agent.md` adds a short hint about image captions. Review uses the resulting PNGs.
- **Decision:** The read-only MCP server exposes every valid v1 outbox capture from the last 24 hours, regardless of destination. Remove Review's MCP button. Keep ownership, permissions, file-name, link-count, size and read-only checks; discarded and cleared items remain unavailable. Keep decoding the legacy `mcp` destination.
- **Decision:** Copy for Claude Code uses `claude mcp add --scope user --transport stdio pilcrow -- <quoted bundle path>`. Codex's existing `codex mcp add pilcrow -- <quoted bundle path>` already uses its user configuration by default and stays unchanged.
- **Why:** Image-only paste targets such as T3 Code drop clipboard text, losing the spoken instruction. Requiring an extra Review → MCP click made fetching a capture through MCP pointless. Folder-scoped Claude setup hid Pilcrow outside the setup folder.
- **Supersedes:** D-27's text-only location for per-mark words, D-21/D-22's explicit MCP publication gate, and D-30's folder-scoped Claude setup command. Clipboard representations and Core crop geometry stay as before.
- **Status:** Implemented with synthetic offscreen exports and automated tests. App, clipboard targets and real agent setup still need human live checks.


### D-32 · Badges keep clear of arrowheads
- **When / who:** 2026-11-22 · Owner flagged a live capture where oval [6], drawn around the tip of arrow [5] from [4], had its badge on top of [5]'s arrowhead.
- **Decision:** Draw all ink, then place badges in mark order. Each badge takes its first candidate spot that is not on another mark's arrowhead (padded by 6 pt) or an earlier badge. Ovals try the upper-left diagonal first, then the other diagonals, then the top, sides and bottom; boxes try the top-left corner first, then the other corners. An arrow that starts on a mark and points at another gets its badge beside the middle of the shaft rather than on the outline it leaves. Arrowheads are 13 pt long instead of 10 pt. If every spot is blocked, the badge keeps its first-choice position.
- **Why:** A badge covering a head made the arrow look as if it were labelled by the shape it points at; a badge on the leaving shape's outline was ambiguous.
- **Status:** Implemented, with a renderer test rebuilt from the capture.


### D-33 · Glass Settings and Pilcrow colour
- **When / who:** 2026-11-22 · Owner approved direction B, "Glass".
- **Decision:** Keep the 440 pt Story window and its inline shortcut recorders. Put the steps, agent setup, and colour picker in Liquid Glass groups over an accent wash. Use opaque group fills when Reduce Transparency is on. A red Screen Recording card with an Open Settings button leads the stack when access is off, and the step badges turn grey. Missing Microphone access gets a smaller Turn On… pill below the title. Both buttons use the existing recovery paths, with access rechecked when the window becomes key. When both permissions are on, a small green check line shows their status.
- **Decision:** Save one of seven swatches in UserDefaults. Coral is the default, followed by Amber, Green, Teal, Blue, Violet, and Red. The choice sets the active menu-bar glyph and the accents in Settings. Overlay ink and exported frames, crops, and caption badges use the swatch's fixed light sRGB value. Strokes and arrowheads get a 1.5 pt white halo, and numbered badges get a 1.5 pt white outline. Amber uses dark badge text and the other swatches use white. The idle menu-bar icon stays a template. The static app icon is coral.
- **Why:** The owner wanted clearer groups, a visible way to recover missing access, and a choice of ink and icon colour.
- **Supersedes:** D-29's red active and app icons, and D-30's plain styling and permission links in the footer.
- **Status:** Implemented with preference, renderer, and PNG export tests and offscreen previews. Live glass, Reduce Transparency, and the permission recovery controls await a human run.


### D-34 · No verify step in Pilcrow
- **When / who:** 2026-11-23 · Owner.
- **Decision:** Drop the planned "verify" wave: re-capturing each marked region after the agent reports done, showing before and after, and ticking off each `[n]`. Pilcrow stops at handing the agent the marks, words and images, by paste or MCP.
- **Why:** Checking its own fixes is the agent's job, with its own browser, screenshot and test tools. Keeping Pilcrow to capture keeps it small.
- **Supersedes:** The roadmap's Wave 3.
- **Status:** Recorded.


### D-35 · App/window provenance and bounded visible text
- **When / who:** 2026-11-23 · Owner requested cheap context clues for finding the code behind a screenshot, with no new UI or settings.
- **Decision:** At the first mark on a captured display, record the app name and window title from the normal window under that point, otherwise the frontmost normal window on that display, excluding Pilcrow. Use `CGWindowListCopyWindowInfo`; keep a cheap bundle ID, read no browser URLs and request no new permission. Store optional frame context and repeat it once in the text as a frame header.
- **Decision:** Run on-device accurate Vision OCR with language correction on each live mark's original screenshot region. Areas filter text inside their shape, arrows use the rendered tip, pins use the point, and plain lines follow their ink. Skip empty text and candidates below 0.6 confidence; collapse whitespace and cap at 80 characters with an ellipsis. Put it in the per-mark text only, separate from spoken words and D-31 image captions.
- **Decision:** Bound the entire background OCR collection to 600 ms, including queue time. Keep only results ready before the deadline; ignore late completion. Use one serial worker across captures so abandoned work cannot spawn concurrent Vision requests. Optional frame `context` and crop `visibleText` fields travel through v1 manifest attachments and existing MCP messages without new tools.
- **Why:** App/window names and visible labels give a coding agent useful search terms without asking the speaker to describe them. Clipboard-first Finish stays bounded, and existing captures still decode.
- **Status:** Implemented; automated synthetic Vision, formatting, timeout and compatibility tests cover delivery. Live window selection and Finish-to-HUD timing require the human checks in [Manual testing](manual-testing.md).


### Review fixes 2026-11-23

- **D-31.** Preserve the annotated frame when the caption panel cannot fit. The crops and full message keep their words. The README documents the 24-hour, cross-project scope for configured agents.
- **D-32.** Document badge positions as first choices subject to collision handling, including mid-shaft for arrows linked at both ends.
- **D-33.** Settings step numerals choose a dark foreground when white has below 3:1 contrast against the actual fill. The Microphone pill shows the current status and offers an action when available. The successful copy notice ends with its receipt (D-30).
- **D-35.** Cap the app name and window title at 120 characters each. Pad OCR crops, process smaller ones first and skip any above 1 million source pixels. Areas require whole words. Pins and arrow tips use one clear, fully visible label nearby. Skip OCR when there is no eligible work. A single-mark MCP fetch includes its frame header when present.

### D-36 · Live words beside the pill
- **When / who:** 2026-11-26 · User, after the Astra 6.2 / Fable 5.2 UX review.
- **Decision:** Show a one-line caption beside the pill while listening. Dim draft words. After at least 0.7 seconds without new words, show one instruction per pause. Choose the newest settled instruction using the same word assignment as Finish. Show up to three mark badges and a `+N` count for the rest. Clear the caption 1.5 seconds after its last update. Pen-down clears a settled instruction. Moving the pointer into the caption area hides it until you speak again with the pointer outside. Keep the pill's Finish target separate and exclude the caption from Pilcrow screenshots.
- **Why:** A glance shows what Pilcrow heard and which marks got the instruction.
- **Supersedes:** D-26's "no live caption".
- **Status:** Implemented with Core tests. Live behavior awaits the checks in [Manual testing](manual-testing.md#voice).

### D-37 · Tidy closed loops and keep the mouse with its original target
- **When / who:** 2026-11-26 · User, after a live test.
- **Decision:** Trim a long lead-in when the ink clearly returns to the loop. Allow rounded, tightly closed loops with a pointed end or shallow bow to become ovals. Keep deeper dents and long exits as ink. Start marks only on mouse-down delivered to the canvas. A press that starts in another app stays there until release.
- **Why:** The live capture kept two intended circles as ink and added a pin while Finder drew a marquee.
- **Supersedes:** D-28's rule to keep all tails beyond the loop margin and its stricter oval fit for tightly closed loops.
- **Status:** Covered by replay and input tests. Live checks are listed in [Manual testing](manual-testing.md#drawing-and-passes).

### D-38 · Preserve interior strokes and deeply indented loops
- **When / who:** 2026-11-26 · User, after the replay review of marks 5 and 7.
- **Decision:** Trim only lead-ins that enclose little area, stay out of the loop interior and travel no farther than the loop perimeter. A distant lead-in needs a tight return to the rim, with tolerance scaled to the loop. Looser oval fits need one simple circuit with curvature spread around the contour. Keep deeply indented loops, hearts and flat-sided D shapes as ink.
- **Why:** An unrestricted trim can discard part of a struck circle or lose a long line ending in a small loop. Mark 5 has a trimmable tail. Mark 7 has a deep inward bend and stays as ink.
- **Supersedes:** The permissive lead-in and pointed-loop rules in [D-37](#d-37--tidy-closed-loops-and-keep-the-mouse-with-its-original-target), which amended [D-28](#d-28--forgiving-shape-recognition-and-arrowheads).
- **Status:** Covered by replay and synthetic tests. Mouse routing and the drawing checks in [Manual testing](manual-testing.md#drawing-and-passes) await a live pass.

### D-39 · Allow oval starts just inside the seam
- **When / who:** 2026-11-26 · User, after capture-b mark 2 regressed to ink.
- **Decision:** An oval can start inside and close at a tight seam. The pen-down must be inside the rim by more than half the seam tolerance. The lead-in travels at most half the oriented short side and goes no deeper than 30% of that side. The same 30% applies to dent depth for points within that distance of the seam start.
- **Why:** Capture-b mark 2 begins beside the seam and bends back toward it at pen-up. The lead-in and the closing bend belong to one oval. The interior exit, crossing, flat-side and distant-dent checks still apply.
- **Supersedes:** The lead-in and dent rules in [D-38](#d-38--preserve-interior-strokes-and-deeply-indented-loops) for ovals with a short start inside a tight seam.
- **Status:** Covered by owner capture replays and synthetic tests.

### D-40 · Recognize short hooks at either end of a loop
- **When / who:** 2026-11-26 · Owner request after Fable's recognizer review.
- **Decision:** Allow a short hook at either end of a fitted oval or a box with distinct corners and straight sides. A hook deeper than the ordinary seam tolerance must end inside the rim at pen-down or pen-up. It can travel up to half the oriented short side and reach 30% of that side inside the rim. The join must close within 4 pt or 8% of the oriented short side, whichever is larger. Keep the stricter oval fit for these hooks so a heart with a deep cleft, begun or ended inside it, keeps its ink. Known limit: a squat heart with a shallow cleft can still become an oval when the pen starts or ends inside the cleft; no threshold separates it from the owner's inside-started circle (capture-b mark 2), so telling two lobes apart would need its own rule. Ignore a small crossing local to an oval's join only if the remaining circuit is simple. Cap trimmed lead-ins at 40% of a loop perimeter, the same travel budget as the looser fit, so the stem of a letter stays visible.
- **Why:** Small circles often have a few points of stray ink where the user presses or releases. Capture-b mark 2 starts about 30 pt inside and travels about 93 pt before joining its rim. Capture-1126 mark 6 also needs the interior allowance. Mark 5 has an exterior lead-in, and mark 7 has a hollow that belongs to the drawing.
- **Supersedes:** The seam, lead-in and interior-start rules in D-37 through D-39. The [Core contract](core.md#shape-recognition-d-25-and-d-28) gives the fit and crossing checks.
- **Status:** Covered by owner capture replays and synthetic tests. The [drawing checks](manual-testing.md#shapes-arrows-and-heads) await a live pass.

### D-41 · Fit ovals whose ends pass alongside each other
- **When:** 2026-11-27, after the owner’s open-loop capture.
- **Decision:** When the ordinary fit leaves ink and the pen ends near where it began, check whether one end runs a short distance alongside the other. If the overlap can be trimmed to an ordinary oval, display that oval and retain the raw samples for replay.
- **Why:** The two ends of mark 7 in the Nov 27, 03:07 local capture missed by about 20 pt where they passed alongside each other. Connecting pen-down directly to pen-up created a dent that kept the mark freeform.
- **Status:** Covered by capture replay. The live overlay still needs a hands-on check.

### D-42 · Keep the same oval through a tighter finish or a small pen-down wobble
- **When:** 2026-11-27, after replaying variations of mark 7 from the 03:07 capture.
- **Decision:** A tight join can qualify for the offset-end fit when the fit uses the same circuit up to a pen endpoint. When checking whether the starting edge is straight, discount up to 3 pt of backtracking inside the first 2 pt around pen-down.
- **Why:** Finishing 12 pt closer made the ordinary search find the right join and then skip the oval fit. At half size, a one-point wobble on each axis at pen-down also made the starting edge appear too long for its chord.
- **Status:** Covered by replay in both drawing directions. The live overlay check is pending.

### D-43 · Hourly retention, expiring recovery copies, no `message.md`
- **When:** 2026-11-29, for issues #5, #6 and #8.
- **Decision:** Pilcrow now also deletes expired captures every hour while it runs, as well as at launch, after Finish and before a Review send. A capture open in Review stays, even after 24 hours, until Review closes, and a send keeps the capture it sends. When the hourly pass removes the last capture, **Review last capture…** lets it go. Recovery copies (`pilcrow-recovery-<id>`) expire after 24 hours too: launch and the hourly pass remove older ones, interrupted recovery discards go at once, and Settings → Clear removes them all. Clear is offered whenever a recovery copy exists, even with an empty outbox, and a Clear that only partly succeeds still lets go of a last capture whose files are gone. The copy Review holds stays, and so does any folder another running Pilcrow has locked. Export no longer writes `message.md`. The clipboard text, `message-for-agent.md` and the manifest carry the message.
- **Why:** Captures, including full-display screenshots, stayed on disk for more than 24 hours while Pilcrow sat idle, and nothing ever removed recovery copies. A recovery copy exists because the outbox save failed, so the outbox is often empty when one is left. Nothing read `message.md`, and after a failed image write it differed from the delivered text.
- **Status:** Unit-tested with disposable folders and a short timer interval. The hourly pass in the running app, Review across expiry and Clear with a real recovery copy await the checks in [Manual testing](manual-testing.md#finish-clipboard-hud-and-review) and [Settings and colour](manual-testing.md#settings-and-colour).

### D-44 · Bounded analyzer warm-up; dashes and & stay words
- **When:** 2026-11-29, for issues #9 and #10.
- **Decision:** Choosing the audio format and preparing the speech analyzer share one 10 s limit (`VoiceNarration.prepare(_:within:)`). When it runs out, the session reports the usual analyzer error ("Speech analyzer stopped") and settles, so drawing and Finish keep working. Once the caller has given up (timeout or stop), a format that arrives later is not prepared, and a preparation that finishes later is cancelled; neither reaches the session. When splitting recognizer text into words, a dash (-, –, —) or & standing alone stays a word of its own, with or without per-run timing, and a straight apostrophe at the start of a word ('tis, '90s) does not open a quote.
- **Why:** Speech can hang in `bestAvailableAudioFormat` or `prepareToAnalyze` and ignores cancellation, which left the pill warming forever (#9). Gluing dashes and & to the next word gave "rock &roll" and "—maybe", and a leading apostrophe made a later standalone ' attach to the word before it (#10). Trade-off: a single-quoted phrase whose closing ' stands alone (`'hello world '`) no longer closes onto `world'`; the closing quote becomes a prefix of the next word or a word of its own. Also, a standalone dash or & takes any pending prefix (`" — x` gives `"—`). Both are unlikely recognizer output.
- **Status:** The preparation timeout, a late format, a late preparation and cancellation are unit-tested with a fake analyzer that never returns, and the spacing cases are unit-tested. The pill error and Finish after a timeout are checked by reading `transcribe()`; the [voice checks](manual-testing.md#voice) await a live pass.

### D-45 · Settings scrolls on short displays; Open Settings asks macOS again
- **When:** 2026-11-29, for issues #12 and #14.
- **Decision:** Settings keeps its top edge as its content changes but stays inside the display's visible frame. It moves up before its bottom leaves the screen, and it stops at the visible height. Below its full height the story scrolls. When it fits, nothing changes. The Glass groups and accent wash stay as in [D-33](#d-33--glass-settings-and-pilcrow-colour). **Open Settings ↗** on the Screen Recording card asks macOS every time. macOS prompts only when it has no decision for Pilcrow, as after `tccutil reset` or after Pilcrow is removed from the list, and asking lists Pilcrow again. Once Pilcrow has asked before (a saved flag, which survives a reset), each click also opens System Settings, unless the request grants access, so after a reset the prompt and System Settings can appear together. No control is added.
- **Why:** Permission cards made Settings taller than short displays and cut off Show and Clear. Preflight can't tell "never asked" from "denied", and the remembered first request made the button skip macOS after a reset, so System Settings opened without Pilcrow in it. Asking again does nothing when macOS has a decision, so the denied and first-time paths stay as they were.
- **Status:** The frame math, the scroll-only-when-short layout (tested in a window that is never shown) and the button sequence (through an injected fake of the Screen Recording calls) are unit-tested. Live scrolling with glass and the prompt after a reset await the checks in [Permissions and recovery](manual-testing.md#permissions-and-recovery) and [Settings and colour](manual-testing.md#settings-and-colour).

### D-46 · Review sends open the person's terminal for .command files
- **When:** 2026-11-29, for issue #7.
- **Decision:** Claude Code and Codex sends open `send.command` with the Mac's default app for `.command` files. That happens only when the app is Terminal, iTerm2, Ghostty 1.3.0 or later, or Warp (Stable or Preview). Anything else gets Terminal.app: an editor, an unchecked terminal, an older Ghostty, a Ghostty tip build, no default, or an app whose Info.plist can't be read. A Ghostty version counts only when the part before any "-" or "+" is dotted numbers. Tip builds report a short commit hash and get Terminal. Info.plist is read on each send. Review gains no picker or setting.
- **Why:** Sending always opened Terminal even for people who use another terminal. Opening the script in an editor, or in a terminal that mangles it, would show the send as done while nothing ran. From their source: iTerm2 asks first and types the escaped path. Ghostty always asks; 1.0 to 1.2.x type the path unquoted, which breaks on "Application Support", and 1.3.0 quotes it. Warp runs scripts that have the owner execute bit. Builds from April to early May 2026 reportedly open it in the editor instead. This is documented, not detected.
- **Status:** The handler choice, the allow-list, the version gate and the fallbacks are unit-tested through an injected lookup. Opening in each terminal awaits the [Review checks](manual-testing.md#finish-clipboard-hud-and-review).

### D-47 · Badge polish
- **When:** 2026-11-29, for issue #13.
- **Decision:** Keep the live badge 20 pt tall. Exports still enlarge badges to at least 24 px after scaling. On a 1× display, or for a large frame, the exported badge can look bigger than the one you drew. An arrow with no target still tries beside its head first. When those spots are blocked, it tries beside the middle of the shaft if it starts on a mark, then beside its tail. A badge no longer sits on its own arrowhead. Pin badges keep their one spot, right of the dot or left of it at the right edge, shared with Core's arrow hit test. The receipt's count badge uses the Pilcrow colour, with the mark badges' numeral colour in bold.
- **Why:** The 24 px floor is for agents reading downscaled images ([D-17](#d-17--adopt-scrawls-lessons-on-permissions-packaging-overlay-input-and-image-legibility), item 5). The scale differs for each frame and crop, so no live size matches every export, and a bigger live badge covers more of the screen while you draw. In a frame corner, every spot beside the head was pushed back onto the head. A pin badge that moved out of the way of later marks would slide away from an arrow aimed at it, and Core would need the renderer's whole placement pass to agree. The red count badge was the last badge that ignored the chosen colour.
- **Supersedes:** [D-32](#d-32--badges-keep-clear-of-arrowheads)'s rule that a badge avoids only other marks' arrowheads. The receipt's count badge was red in code only; D-24 and D-26 never specified its colour.
- **Status:** Implemented with renderer and colour tests. The receipt in light and dark mode and corner arrows on the live overlay await the checks in [Manual testing](manual-testing.md#shapes-arrows-and-heads).

### D-48 · strokes.json records badge anchors; records rebuild strokes
- **When:** 2026-11-29, for issue #15.
- **Decision:** `StrokeRecording` schema 4 adds an optional `badgeAnchor` per record, in top-left frame points. `Record.stroke` rebuilds a recorded mark (ID, frame, times, shape, links, absorbed shaft, reversed direction, badge anchor, and the shaft prefix before a same-stroke head, found at the first sample after pen-down equal to `shaftEnd`) so the earlier records can serve as arrow context. Schema 2 and 3 files decode unchanged and anchor at the first sample.
- **Why:** Pin badges count as arrow targets, so replaying one record without its anchors could miss links (#15). An optional field keeps old fixtures and reports readable, and the first-sample fallback is where Session puts the anchor. We did not record a shaft point count: in a decimated record it would have to be remapped, and a repeated tip sample only shortens the rebuilt prefix to an earlier copy of the same point.
- **Status:** Covered by round-trip and fixture replay tests. The hands-on `strokes.json` check is in [Manual testing](manual-testing.md#shapes-arrows-and-heads).

### D-49 · Keep letter stems and second loops; judge both ends of a loop alike
- **When:** 2026-11-29, after the recognizer v8 review's open edge cases.
- **Decision:** A lead-in that goes farther from the rim than `max(14 pt, 30% of the short side)` can travel up to 23% of the loop's convex-hull perimeter, down from 40%. Pen-down and pen-up tails otherwise follow one rule. Ink within the seam tolerance of the rim is the same loop drawn again, up to the 1.4-turn cap. Other ink within the lead-in margin can travel up to 20% of the hull perimeter. Only a lead-in can go farther from the rim. A stroke that comes back within 4 pt of its own path around a second loop at least 12 pt wide and shorter than half the loop's perimeter keeps its ink. Rim checks use a grid that gives the same answers as checking every edge.
- **Why:** A p, b or 6 drawn stem-first lost its stem when the stem was up to about 1.25 bowl diameters long. Capture-1126 mark 5's lead-in travels 19% of its perimeter; a stem travels 25% or more. The hull perimeter is used because a wobbly rim lengthens the path but not the hull. A 40 pt curl at the seam was trimmed as a lead-in. A long overshoot that drifted off the rim stayed ink when drawn last but became an oval when drawn first. Keeping ink when in doubt matches [D-28](#d-28--forgiving-shape-recognition-and-arrowheads) and [D-37](#d-37--tidy-closed-loops-and-keep-the-mouse-with-its-original-target), so drifting overshoots keep their ink at either end. The tail checks compared every point with every edge; the grid takes them from roughly 100–300 ms to under 10 ms for a 10,000-point stroke.
- **Supersedes:** [D-40](#d-40--recognize-short-hooks-at-either-end-of-a-loop)'s 40% lead-in cap, and D-28's separate exit margin, now one rule for both ends.
- **Status:** Implemented as `d28-forgiving-v11`. Owner capture replays are unchanged, and synthetic tests cover both directions, scales and rotations. The [drawing checks](manual-testing.md#shapes-arrows-and-heads) await a live pass.

### D-50 · Tagged release workflow: Developer ID, notarization and a draft GitHub Release
- **When / who:** 2026-11-29 · Owner asked for the CI side of #1 and for a draft release; the owner adds the secrets, pushes the tag and publishes the draft.
- **Decision:** Pushing a tag `vX.Y.Z` runs `.github/workflows/release.yml` on macos-26. It only runs for pushed tags, never for pull requests. Only its single job gets `contents: write`; everything else gets no permissions. The first step stops if any of `DEVELOPER_ID_P12`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_API_KEY`, `NOTARY_API_KEY_ID` or `NOTARY_API_ISSUER_ID` is missing. The tag must equal `v` + `PilcrowCore.version`. Tests run before any signing material is on the runner. The certificate goes into a temporary keychain that the last step always deletes. `tools/build-app.sh` signs with that identity's SHA-1 and timestamps it. The job notarizes with an App Store Connect team API key and accepts only an `Accepted` status, then staples. It verifies the app unpacked from the final zip with `spctl` (notarized Developer ID) and `codesign --verify --deep --strict`. It uploads `Pilcrow-X.Y.Z.zip` and its `.sha256` to a draft GitHub Release with generated notes, which the owner publishes after checking the download. Secrets are best kept in a `release` environment limited to `v*` tags.
- **Why:** A download that opens without Gatekeeper warnings and keeps its permissions needs Developer ID and notarization ([D-08](#d-08--stable-local-signing-identity-for-development-a-separate-owner-run-developer-id-path-for-releases), [D-19](#d-19--local-signing-apple-development-identity-first-self-signed-fallback)). Running only on tags with scoped permissions and a throwaway keychain keeps the signing identity away from pull requests and other workflows. A draft lets the owner try the real download before anyone else can.
- **Status:** Prepared and guarded by text-level workflow tests. It has not run. The first successful tagged run and published release complete #1. The [release checks](manual-testing.md#release) await that run.

### D-51 · Every analyzer preparation has the warm-up limit; elisions open no quote in fix lines
- **When:** 2026-11-30, after integrating D-44.
- **Decision:** When the caller gives up on warm-up, by timeout or by stopping the session, Pilcrow also cancels the format and prepare work. Speech often ignores that, so a late result is still discarded as in [D-44](#d-44--bounded-analyzer-warm-up-dashes-and--stay-words). A segment started after a microphone change or a recovery now prepares in the session's format before it runs, with the same 10 s limit. A failure or timeout ends that segment as an analyzer failure, as a failed prepare inside the segment did before, so the existing retry and "Speech analyzer stopped" handling applies. Fix-line cleanup reads a straight apostrophe that starts a word before a letter or digit ('tis, '90s) as an elision, as word splitting does, so it no longer quotes the rest of the paragraph and keeps its fillers and repeats.
- **Why:** Later segments could still hang in `prepareToAnalyze` with no limit, leaving only Finish to end them. Cancelling the work lets Speech stop early when it does listen. Word splitting and fix-line cleanup disagreed about the same elision.
- **Status:** Unit-tested with the fake analyzer (cancellation and timeout reach the work; a later segment prepares in the session format and times out) and with fix-list cleanup tests. The segment loop's use of the limit is checked by reading `transcribe()`; the [voice checks](manual-testing.md#voice) await a live pass.

### D-52 · Release only from main, for Apple silicon, from the tag that was built
- **When:** 2026-11-30, from the review of [D-50](#d-50--tagged-release-workflow-developer-id-notarization-and-a-draft-github-release).
- **Decision:** The release workflow checks out full history and stops unless the tagged commit is on `origin/main`. It stops if either bundled binary is not arm64-only, and the docs and README say downloads are for Apple silicon and must be moved to `/Applications` before the first open. `gh release create` uses `--verify-tag`. The cleanup step removes the key files even if deleting the keychain fails, then fails the step. The "no identity" error mentions an expired or revoked certificate.
- **Why:** A tag on an unmerged branch could otherwise publish a build that `main` never had. The runner builds for its own architecture, so the gate turns a runner change into a clear failure instead of a different download. Without `--verify-tag`, deleting the tag mid-run would let gh recreate it on the default branch. An app opened from Downloads runs from an App Translocation path, so the MCP command Settings copies would break. The `main` check runs from the tagged commit's own workflow file, so it guards against mistakes; a tag ruleset limits who can push `v*` tags.
- **Status:** Guarded by text-level workflow tests. It has not run. The [release checks](manual-testing.md#release) await the first tagged run.

### D-53 · Captures age from Finish; Review holds its capture through the stores; Clear reports folders it can't open
- **When:** 2026-11-30, from the release-candidate review (findings 1–4 and 12).
- **Decision:** A capture's 24 hours count from Finish. A later Review send that publishes a recovery copy stamps the manifest with the Finish date and backdates the outbox folder to it. Before Review shows a capture, the stores hold it, locking the outbox item until Review closes, so neither this app's retention nor another running Pilcrow's removes it. Review of a capture that is already gone stays closed, and the ¶ menu says "Capture no longer available". Clear and retention skip a non-directory, a symlink, a folder owned by someone else, or another Pilcrow's lock; any other failure to open or remove a correctly named folder is reported, and Clear stays available. A dismissed receipt lets go of its capture, and expiry and Clear close it. The send handler's Info.plist is read off the main actor, still fresh on each send.
- **Why:** A retry gave MCP clients another 24 hours. Clear could report success with private data still on disk. Review could show deleted files. A faded receipt kept the capture in memory. A slow volume could stall Send.
- **Supersedes:** the parts of [D-43](#d-43--hourly-retention-expiring-recovery-copies-no-messagemd) that sampled Review's capture at the start of each prune.
- **Status:** Unit-tested with disposable folders, two stores sharing an outbox, the MCP server, a weak reference and a recording lookup. Live checks are in [Manual testing](manual-testing.md#finish-clipboard-hud-and-review).

### D-54 · Hold the caption for a fallback still; bound abandoned warm-ups
- **When:** 2026-11-30, from the release-candidate review (findings 7 and 8).
- **Decision:** When ScreenCaptureKit does not list Pilcrow's process, a still leaves out only the windows it enumerates, so Pilcrow compares that inventory with its own windows first. If the live caption is missing or has no window number, Pilcrow hides it before the still and keeps it hidden until the capture resolves, including on timeout or cancellation. If a visible canvas, pill or other Pilcrow window is missing, the frame fails as unavailable and the mark keeps its words. When warm-up gives up during `prepareToAnalyze`, by timeout or stop, Pilcrow asks the analyzer to shut down on its own task, and again if a late preparation succeeds. Warm-ups that were given up on and still haven't returned are counted across the app; with two outstanding, the next preparation fails at once as "Speech analyzer stopped" without starting work.
- **Why:** Creating the caption early didn't prove ScreenCaptureKit listed it, so a caption appearing mid-capture could reach the PNG. A preparation that ignores cancellation and never returns kept its segment alive, and each new session could leave another worker stuck.
- **Supersedes:** [D-51](#d-51--every-analyzer-preparation-has-the-warm-up-limit-elisions-open-no-quote-in-fix-lines)'s late-result discard as the only shutdown.
- **Status:** Unit-tested with a faked window inventory, a fake capture operation and a fake analyzer that never returns, across repeated sessions. Exported PNGs in the fallback path and Speech's response to an early shutdown await a live pass.

### D-55 · Quoted fix-line words, a 1 pt second-loop check, and shaft counts in strokes.json
- **When:** 2026-11-30, from the release-candidate review (findings 9–11).
- **Decision:** Fix-line cleanup reads a leading straight apostrophe as an opening quote when an apostrophe attached to the end of a later word in the same sentence closes it (`'um'`, `'um wait'`); each closing apostrophe pairs with the nearest unpaired opening one, and unpaired ones stay elisions as in [D-51](#d-51--every-analyzer-preparation-has-the-warm-up-limit-elisions-open-no-quote-in-fix-lines). The second-loop rule of [D-49](#d-49--keep-letter-stems-and-second-loops-judge-both-ends-of-a-loop-alike) samples the stroke about 1 pt apart at any length instead of at most 512 samples; ink that doubles back so densely that the check would visit more than 16 nearby edges per sample, or 131,072 in all, is checked at 512 samples as before. `strokes.json` schema 5 adds `shaftPointCount`, which `Record.stroke` uses; older schemas keep the lookup by tip coordinates.
- **Why:** `type 'um' here` produced the fix line `type here`. A 9 pt loop at the seam of a 700 pt radius circle became one ellipse while the same loop on a 350 pt circle stayed ink, because the cap made a local rule depend on total length. A shaft whose tip revisited an earlier sample rebuilt at that earlier copy. A possessive later in the same sentence (`'tis … users'`) now closes the elision, which keeps fillers between them; that is accepted as the rarer case.
- **Supersedes:** D-49's 512-sample bound for the second-loop check, and [D-48](#d-48--strokesjson-records-badge-anchors-records-rebuild-strokes)'s shaft lookup for new recordings.
- **Status:** Implemented as `d28-forgiving-v12` and schema 5. Owner capture replays are unchanged, bounds included. The [drawing and strokes.json checks](manual-testing.md#shapes-arrows-and-heads) await a live pass.

### D-56 · The draft names the built commit, secrets reach only their steps, actions are pinned
- **When:** 2026-11-30, from the release-candidate review of [D-50](#d-50--tagged-release-workflow-developer-id-notarization-and-a-draft-github-release) and [D-52](#d-52--release-only-from-main-for-apple-silicon-from-the-tag-that-was-built).
- **Decision:** The release workflow records the commit it checks out and uses it for the `main` check. Just before `gh release create`, in the same step, it reads the tag through the GitHub API, follows annotated tags down to a commit, and creates no release unless that commit is the built commit. The draft notes start with "Built from commit <sha>", and the publisher checks the tag against it before publishing. `actions/checkout` is pinned to `11d5960a326750d5838078e36cf38b85af677262` (v4.4.0). The first step gets only whether each secret is set; the certificate values reach only the keychain step and the notary values only the notarization step, both after the tests. This corrects D-50's "Tests run before any signing material is on the runner": GitHub delivers a job's secrets to the runner, so the accurate claim is that no secret value is in any process environment before the tests or in any step except the one that uses it. `docs/building.md` describes two `v*` tag rulesets, one blocking updates, deletions and force pushes with no bypass, the other restricting creation. A release that needs a fix gets a new version tag. The offscreen README and Settings tools compile Core and the app sources with one shared package name, so they build in a checkout with any folder name.
- **Why:** `--verify-tag` checks only that the tag name exists, so a tag moved during notarization could pair one commit's signed zip with another's source. A movable action tag would let the signing job run different checkout code across two runs of one tag. The tag's own workflow cannot control who tags; only repository rulesets and environment settings limit it.
- **Status:** Unit-tested by running the secrets-check and draft step scripts under `bash -e` against a fake `gh`, plus text checks of pinning and secret placement. The YAML parses and every run block passes `bash -n`. The workflow has not run and the rulesets are not set up. The [release checks](manual-testing.md#release) await the first tagged run.

### D-57 · Clear reports what another Pilcrow keeps; Review tells gone, busy and expired apart
- **When:** 2026-11-30, from the release-candidate recheck (remaining defects 1–4, 6 and the Review and Send parts of 9).
- **Decision:** Clear leaves any correctly named capture or recovery folder that another running Pilcrow has locked (Review, export or its recovery copy), counts it, says "Couldn't clear N captures another Pilcrow is using" and stays available; open or delete failures still say "Couldn't clear some recent captures". Retention still skips locked folders silently. A Review hold counts only if the locked folder and its path have the same device and inode after locking. Review stays closed for a folder already gone or replaced, and for a first Review more than 24 hours after Finish, by Finish time or folder date; a hold taken earlier keeps the capture past that. A folder locked for a moment elsewhere is busy: the menu says "Capture busy. Try again." and the capture stays. A recovery copy is held on its own while the outbox is missing or unusable, and the send that publishes it locks the new outbox item. The receipt and **Review last capture…** open Review only for the last capture while no Start check, session, Clear, send or Quit is under way, and check again after the hold, letting go if that changed.
- **Why:** Clear reported success with another instance's capture on disk. An unusable outbox made an intact recovery copy unreviewable. A prune between open and lock let Review hold a deleted folder. A first Review could protect an expired capture. The receipt could open Review after Start had begun.
- **Supersedes:** [D-53](#d-53--captures-age-from-finish-review-holds-its-capture-through-the-stores-clear-reports-folders-it-cant-open)'s treatment of another Pilcrow's lock as a silent skip during Clear, and D-43's "so does any folder another running Pilcrow has locked" for Clear.
- **Status:** Unit-tested with disposable folders, two stores sharing an outbox, a pause between open and lock, a regular file named Outbox, the delegate with a fake Review, and a fake terminal lookup and hand-off. Live checks are in [Manual testing](manual-testing.md#finish-clipboard-hud-and-review).

### D-58 · An abandoned warm-up holds its slot until its shutdown returns; tag protection stays on for release checks; the second-loop cap
- **When:** 2026-11-30, from the release-candidate recheck (remaining defects 5, 7, 8 and the caption part of 9).
- **Decision:** A warm-up that Pilcrow gave up on keeps one of the two slots until both its preparation and the shutdown it started have returned, including a shutdown that ends the preparation with an error but never returns itself. The second-loop check samples about 1 pt apart up to 65,536 samples; past 65,536 pt of travel the samples spread evenly, more than 1 pt apart. Both release-tag rulesets stay active from setup on. The release checks move, delete and leave behind test tags only in a disposable repository with placeholder secrets, deleted afterwards, and check this repository's rulesets by reading them. A `v*` tag whose run stopped at the version or `main` check stays, and a re-run stops at the same check. `Capture.frame` takes its Screen Recording check, ScreenCaptureKit listing and still, and screen geometry from a `StillSource`, so tests run the fallback caption hold through the production path.
- **Why:** A Speech instance whose shutdown hangs could leave suspended shutdowns outside the limit while the count showed zero. D-55 claimed 1 pt spacing at any length. The checklist disabled the whole "never move" ruleset to delete a test tag, leaving every release tag movable meanwhile. Skipping the caption hold in `Capture.frame` passed every test.
- **Supersedes:** [D-54](#d-54--hold-the-caption-for-a-fallback-still-bound-abandoned-warm-ups)'s count of abandoned warm-ups, which ended when the preparation returned, and corrects [D-55](#d-55--quoted-fix-line-words-a-1-pt-second-loop-check-and-shaft-counts-in-strokesjson)'s "about 1 pt apart at any length".
- **Status:** Unit-tested with a fake analyzer whose shutdown never returns, a fake still source, text checks of the release docs, and the version step run against the checklist's tag names. Speech's response to shutdown, exported PNGs in the fallback path and the ruleset checks await a live pass.

### D-59 · Review builds for every capture; recovery copies survive an unusable or cleared outbox; Clear counts captures; tests can't reach NSWorkspace
- **When:** 2026-11-30, from the release-candidate recheck, round 2 (new findings 1–8 and the workspace-isolation note).
- **Decision:** Review adds each crop and words label to its stack before constraining it to the stack's width. Discard of a recovery copy treats an outbox that is not a folder as having no item and finishes; any other failure to look up the outbox item still fails and keeps the copy. A hold tells a folder this Pilcrow can't open from another Pilcrow's lock: a recovery copy is held past an unopenable unpublished outbox folder, a send that publishes reports it, and an outbox capture that can't be opened says "Couldn't open capture". Each send of a recovery copy publishes it again unless its outbox item is held or has a manifest, dated from Finish. The recovery store's hold compares its lock's device and inode with the folder at the path. A first hold reads the clock again once it has its locks: the outbox store checks the locked folder's date after locking, the recovery copy is held last and checks its date, and the capture checks Finish time, releasing every lock if 24 hours have passed. A recovery folder is named `pilcrow-recovery-<capture ID>`, and Clear counts the distinct capture IDs another Pilcrow is using across both stores. The second-loop check uses at most 65,536 intervals, 65,537 points including both ends. Every NSWorkspace call that opens, reveals, relaunches or looks up an app goes through `Workspace`, which refuses it when XCTest is loaded and by default stops the test run; accessibility display preferences are read directly.
- **Why:** The production Review constructor raised "no common ancestor" for a thumbnail, a mark with words and a words-only capture; the layout dates from the first Review (fe5bfb9), so `main` has it too, and delegate tests used a fake window. Discard rolled back in the documented recovery setup. An unreadable partial folder made recovery Review busy forever. A peer's Clear after Review let go left a recovery Send failing as "no longer available". A recovery folder moved and replaced was still held. A first Review that waited between open and lock opened after expiry. One capture with two locked folders was reported as two. D-58 counted the cap in samples. Tests relied on injection and a nonexistent path to stay away from LaunchServices.
- **Supersedes:** [D-57](#d-57--clear-reports-what-another-pilcrow-keeps-review-tells-gone-busy-and-expired-apart)'s count of locked folders and its treatment of any open failure as busy, and corrects [D-58](#d-58--an-abandoned-warm-up-holds-its-slot-until-its-shutdown-returns-tag-protection-stays-on-for-release-checks-the-second-loop-cap)'s "65,536 samples".
- **Status:** Unit-tested with the real Review and receipt built but never shown for four kinds of capture, disposable folders, a regular file named Outbox, mode-000 folders, two stores sharing an outbox, a replaced recovery folder, a pause between open and lock across expiry, the delegate with a fake Review, and recorded Workspace refusals. Visible Review layout and the recovery checks in [Manual testing](manual-testing.md#finish-clipboard-hud-and-review) await a live pass.

### D-60 · Deletion, terminal approvals and capture privacy
- **When / who:** 2026-12-01 · Follow-up to the source audit.
- **Decision:** A Review send gets its own command file and keeps the approved project and agent even if another send happens before the terminal reads it. A recovery send checks the manifest under lock and completes an interrupted publication. Discard reports success after physical deletion. A failed removal leaves the capture eligible for Settings → Clear. When Discard cannot establish whether an existing outbox item was unpublished, it preserves the recovery copy.
- **Retention:** The Finish action sets the date used for the manifest and the outbox and recovery folders, including retries after export fails.
- **Voice and capture:** A later analyzer segment has one owner for shutdown during preparation. An overflowing caption keeps recent words in either writing direction. Screen captures exclude other identified running copies of Pilcrow and withhold a still if a known peer cannot be excluded.
- **Earlier decisions:** D-36 supersedes the caption behavior in D-26. D-37 through D-42 extend the recognizer behavior recorded in D-28.
