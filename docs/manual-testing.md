# Manual testing on a Mac

Use a signed build from [Building Pilcrow](building.md). Prepare a disposable document with distinct landmarks and readable labels. Use non-sensitive content on every display and in narration. Run the sections affected by your change.

## Permissions and recovery

- [ ] Reset Pilcrow's permissions. Start with ⌥D and from the ¶ menu while Screen Recording is off. Expect Settings with the Screen Recording action and a usable desktop. The canvas and permission prompt should stay closed.
- [ ] Use the Screen Recording action, deny access, then grant it in System Settings. Check that the permission status refreshes. If Pilcrow offers **Quit & Reopen**, use it. After reopening, Start should show the canvas once the capture probe succeeds.
- [ ] Quit Pilcrow and run `tccutil reset ScreenCapture org.pilcrow.app` alone, without `defaults delete`. Reopen and click **Open Settings ↗**. Expect the macOS Screen Recording prompt, with System Settings opening to the Screen Recording pane and Pilcrow listed. Turn it on and check that Settings refreshes or offers **Quit & Reopen**. Repeat after removing Pilcrow from the list with the − button.
- [ ] With Screen Recording denied but Pilcrow still listed, click **Open Settings ↗**. Expect System Settings to open with no new prompt.
- [ ] With Screen Recording granted, start again while Microphone is off. Expect drawing and Finish to work without a microphone or speech permission prompt.
- [ ] If Esc or the Start shortcut is unavailable, check the session warning and finish via the pill or ¶ menu. With those shortcuts available, check that each closes the overlay.

## Drawing and passes

- [ ] Click and type beneath the canvas with ⇧ released, then hold ⇧ alone and drag. Expect the editor to keep keyboard focus and the canvas to draw. Release ⇧ during the drag and move before mouse-up. The stroke should continue to mouse-up. With another modifier held before clicking, expect click-through.
- [ ] Hold ⇧ alone without clicking, then release. Expect the ring to appear after about 200 ms and disappear on release. A quick ⇧ tap and typing capital letters should leave the ring hidden. ⇧-clicks should add pins without activating the control underneath. Click after briefly holding ⇧ but before the ring appears. Expect a pin once the canvas has picked up ⇧. Try again with ⇧ and mouse-down nearly simultaneous over a harmless button. If the button receives the click, expect no pin.
- [ ] Start a marquee drag in Finder with ⇧ released. Hold ⇧ during the drag for longer than 200 ms, then release the mouse. Expect Finder to finish the selection, with no Pilcrow mark or capture from that press. With ⇧ still held, make a fresh click and expect a pin.
- [ ] Draw twice on one display, typing between strokes. Both marks should stay on the same pass. Scroll or click through, then draw again. The earlier marks should leave the canvas. Finish and check that each pass has its own frame and matching crops.
- [ ] Draw two marks, undo the second, then draw a replacement. Expect a higher badge number and no undone mark in the message or images. After undoing the last completed mark in a pass, ⌘Z should reach the editor. During a drag, undo should leave the current stroke intact.
- [ ] Interrupt a drag with Mission Control and release the mouse and ⇧ while away. On return, check that the editor receives clicks and a fresh ⇧-drag works. Note whether the log shows recovery without mouse-up.

## Shapes, arrows and heads

- [ ] Draw an oval and finish just inside, travelling alongside its starting edge. Repeat with a tighter finish, then try a smaller oval with a slight wobble at pen-down. Draw in both directions. Check that the fitted oval appears on pen-up and matches the exported frame.
- [ ] Draw a rough closed box, an oval, a lopsided closed area, a ⇧-click and an underline. Expect fitted boxes and ovals, preserved ink for the irregular area and underline, and a numbered pin.
- [ ] Draw a short lead-in from outside a circle, go around and cross or nearly meet the lead-in. Expect an oval sized to the loop. Try a long underline ending in a small loop, a long exit pointing away from a loop, and a circle that ends in a strike through its middle or a chord back to the rim. Expect the whole stroke to stay as ink in each case.
- [ ] Start about 15 pt inside a 100 pt circle, draw out to its rim and go once around to the join. Expect a tidy oval. Repeat by drawing the circle first and finishing 15 pt inside. Circle a small button with a 2–4 pt twitch at press or release. Expect an oval in each direction.
- [ ] Start 10 pt inside the corner of a roughly 160 × 100 pt box, move to the corner and trace its four sides. Reverse the gesture and end inside. Expect a box sized to the four sides both times. Draw a lowercase p with a stem longer than half its bowl's perimeter. Expect the stem and bowl to stay as drawn.
- [ ] Write a lowercase p, b and 6, each starting with the stem and with a stem about as long as the bowl is wide. Expect each to stay as drawn.
- [ ] Draw a circle that starts with a small extra loop (about 40 pt) right at the join, then the same circle finishing with that loop. Expect the ink to stay as drawn both times.
- [ ] Draw a circle nearly as tall as the display and finish with a small loop (about 20 pt across) at the join. Expect the ink to stay as drawn, as it does on a small circle.
- [ ] Draw a circle that runs on about a quarter turn past its start, close to the rim. Expect an oval. Repeat with the extra quarter turn drifting clearly inside or outside the rim, once ending with it and once starting with it. Expect the ink to stay as drawn both ways.
- [ ] Draw a slow, large circle with a lead-in (thousands of samples). Expect the shape to tidy without a visible pause at pen-up.
- [ ] Draw a rough convex loop and a loose ellipse at several sizes and angles. Expect tidy ovals. Draw a heart with a deep cleft, starting just inside the cleft, a D with a straight side, a kidney with a deep hollow and a closed L. Expect the ink to remain. (A squat heart with a shallow cleft, started or finished inside the cleft, can still become an oval; that is a known limit.)
- [ ] Draw a straight shaft from a numbered area or pin toward another mark. Check the head direction, the link or links in the fix line and the badge's clearance from the target. Add an area around the tip of an existing arrow and check that its badge tries a spot clear of the head.
- [ ] Draw an arrow with no target into a corner of the screen, so the head ends in the corner. Expect its badge beside the tail, not over the head, both live and in the exported crop. Repeat starting from an area. Expect the badge beside the middle of the shaft.
- [ ] Draw a pin, then an arrow whose tip lands on the pin's badge. Expect the arrow linked to the pin and the badge to stay where it was.
- [ ] Draw a pin, then an arrow that starts on the pin's number badge rather than its dot. Send, and in Review choose **Show in Finder**. Expect `strokes.json` to show `"version" : 5` and a `badgeAnchor` in each record. Expect a shaft drawn with a hook in the same stroke to carry `shaftPointCount`.
- [ ] Add a hook in the shaft's stroke, then try a separate V on another shaft. Try a V or paired barbs at the shaft's start. Expect a clean head, reversed direction for a head at the start, and no extra visible number for an absorbed gesture.
- [ ] Undo a separate head that changed the shaft. Expect the previous shape and direction to return. If the head left the shaft looking the same, expect undo to remove the shaft as well. Redraw the head on a restored shaft within three seconds. Expect it to attach again.
- [ ] Draw near a frame edge, then inspect the exported crop. Check that the relevant mark, including its arrowhead and badge where applicable, is readable. If recognition misses, save `strokes.json`.

## Multiple displays and Spaces

- [ ] Start with the pointer on a secondary display. The pill should appear there. On mixed-scale displays with one above or left of the primary, mark opposite corners on both in one pass. Expect one frame per marked display, correct alignment and upright badges.
- [ ] Start in a native full-screen Space. Check drawing, click-through and Finish without a jump to another Space. Check that the HUD stays on the display and Space where you finish.
- [ ] Change the Dock position with a session open. Expect the pill to follow the visible area. Disconnect a marked display and check that the session ends, available frames export and the log reports display change. Reconnect and start again.

## Finish, clipboard, HUD and Review

- [ ] Finish marked sessions with Esc, the toggle shortcut, the pill and the ¶ menu. Expect the overlay to close and the HUD to report **Copied · ⌘V** after a successful copy. Finish an empty session and expect no HUD or new outbox item.
- [ ] Paste into a target that accepts text and image files. Check the numbered fix list, absolute image paths, frame images and crops. Paste into an image-only target after a spoken mark. Its crop should carry the instruction under the matching badge.
- [ ] Click the HUD and then reopen Review from the menu. Compare the crops and spoken words with the files under **Show in Finder**. Check that exported images omit the pill and drawing hint. Inspect at actual size. PNGs must fit within 1,600 px per edge and 1.56 MP and badges must be at least 24 px tall.
- [ ] On a 1× display, compare a live badge with the exported frame. The exported badge may look bigger. Check it doesn't cover what the mark points at.
- [ ] Finish with marks in Coral, Amber and Blue, in both light and dark appearance. The receipt's count badge should use the chosen colour and its numeral should be easy to read (dark on Amber).
- [ ] Finish a disposable capture and open **Show in Finder**. The folder should have `message-for-agent.md` and `manifest.json` but no `message.md`.
- [ ] Leave a receipt alone and then hover over a new one. Expect it to disappear after about five seconds when the pointer is away. Check that Review remains available from the menu.
- [ ] With a supported CLI installed, send from Review to a disposable project. First use should ask for a folder. Later sends should reuse it until **Change project…**. With Terminal as the `.command` default, check that Terminal opens the command in that project with the saved message.
- [ ] Set iTerm2, then Ghostty 1.3 or later, then Warp as the default for `.command` files (Get Info → Open with → Change All) and send from Review each time. Expect that terminal to open, iTerm2 and Ghostty to ask before running, and the agent to start in the project with the saved message. If Warp opens the script in its editor, note the Warp version.
- [ ] With a terminal that asks before running a command, send a capture to Claude Code in one disposable project and leave the prompt open. Reopen Review, send the same capture to Codex in another project, then accept the prompts in reverse order. Each terminal should start the approved agent in its own project.
- [ ] Set an editor such as TextEdit or VS Code, and if available an older Ghostty (1.2.x) or a Ghostty tip build, as the `.command` default and send from Review. Expect Terminal to open and run the send instead. Restore the default afterwards.
- [ ] Copy unrelated text after Finish, then Discard from Review. The capture should disappear from Review and the outbox. The newer clipboard contents should survive.
- [ ] With Pilcrow running, set a disposable outbox capture's folder creation date back more than a day (`SetFile -d "$(date -v-2d '+%m/%d/%Y %H:%M:%S')" <folder>`). Within an hour, with no relaunch, Finish or send, it should disappear. Backdate the capture open in Review the same way. It should stay while Review is open and go on the next hourly pass after you close Review. **Review last capture…** should then be unavailable.
- [ ] Backdate a leftover `pilcrow-recovery-<id>` folder in `$TMPDIR` by more than a day the same way, and relaunch Pilcrow. It should be gone after launch, and a recent one should remain.
- [ ] Backdate the last capture's folder by more than a day without opening Review, then choose **Review last capture…** before the hourly pass. Expect Review to stay closed and the ¶ menu to say **Capture no longer available**, with **Review last capture…** then unavailable. Repeat with a fresh capture, but hover over its receipt so it stays and click it after backdating. Review should stay closed the same way.
- [ ] Open Review on a fresh capture first, then backdate its folder by more than a day while Review stays open. Close Review, then reopen it at once from **Review last capture…**, before the hourly pass. The first Review should show it throughout; the reopen should stay closed with **Capture no longer available**.
- [ ] On a disposable capture, lock a file in Finder’s Get Info panel and discard the capture. Expect a deletion failure. Unlock the file in the staged folder, then use Settings → Clear. Confirm the private file disappears and Clear reports success.
- [ ] If you run two Pilcrow builds at once, such as a release and a development build, open a capture in one build's Review, backdate its folder by more than a day, then quit and relaunch the other so its launch pass runs. The capture should stay in the outbox, and Copy and Show in Finder should still find its files.
- [ ] With two builds running and a capture open in the first build's Review, choose **Settings → Clear** in the second. Expect **Couldn’t clear 1 capture another Pilcrow is using**, the other captures gone, the held folder still in the outbox and Clear still available. Close the first build's Review and Clear again in the second. Expect **Cleared recent captures** and the folder gone.
- [ ] Hover over a receipt so it stays. Press the Start shortcut and click the receipt straight away, before the overlay appears, and also in the reverse order. Expect either the session or Review, never Review on screen during annotation.
- [ ] Hover over a receipt so it stays, then choose **Settings → Clear**. The receipt should close at once.
- [ ] Make the outbox unavailable (as in the Settings check below), Finish a disposable capture and open Review from the receipt or **Review last capture…** before restoring the outbox. Review should open with Copy and Show in Finder working, not report **Capture no longer available**. Restore the outbox and send to a CLI. In the new outbox folder, `manifest.json`'s `createdAt` should be the original Finish time, not the send time.
- [ ] Open Review from the receipt and from **Review last capture…** for a capture with crops, one whose marks have words but no crop, and a words-only capture. Each should open, lay out its crops and words at the window width, and close with Esc and ⌘W. Choose **Show in Finder** in Review and in Settings; Finder should open on the folder.
- [ ] Make the outbox unavailable, Finish a disposable capture, open Review and choose **Discard**. Expect **Discarded capture** and the `pilcrow-recovery-<id>` folder in `$TMPDIR` gone.
- [ ] Make the outbox unavailable and Finish a disposable capture. Restore the outbox, then make that capture's outbox folder by hand with no permissions: `mkdir -m 000 ~/Library/Application\ Support/Pilcrow/Outbox/<id>`, where `<id>` is from its `pilcrow-recovery-<id>` folder. Review should open on the recovery copy, not say **Capture busy. Try again.** Sending should say it couldn't send and keep the copy. Run `chmod 700` on the folder and send again; it should succeed.
- [ ] With two builds running, publish a recovery copy in the first by sending from its Review, close that Review, and choose **Settings → Clear** in the second. Reopen Review in the first and send again. Expect the send to succeed and a new outbox folder whose `manifest.json` `createdAt` is the original Finish time. While the first build's Review is open on that capture, Clear in the second should say **Couldn’t clear 1 capture another Pilcrow is using**, not 2.
- [ ] In `$TMPDIR`, make a disposable `pilcrow-recovery-<UUID>` folder holding a dummy file, run `chmod 000` on it, then choose **Settings → Clear**. Expect **Couldn’t clear some recent captures** and Clear still available. Run `chmod 700` on it and Clear again; it should go.

## Voice

- [ ] With microphone permission unset, choose the Microphone action in Settings and deny access. Expect a denied state and no model download. Grant access, return to Settings and complete speech setup when offered. Expect progress for a download and no separate Speech Recognition prompt.
- [ ] With the model ready, speak while drawing marks on “heading” in “Move the heading down” and “footer” in “Align the footer left.” The mic dot should respond to speech. Press Esc at the end of the second sentence. Expect the last word once in the transcript and each instruction with its intended mark.
- [ ] Start a voice session and press Finish while the pill is still warming. Expect the session to end at once, with no "Speech analyzer preparation timed out" line in Console (subsystem org.pilcrow.app, category voice) 10 s later.
- [ ] If Speech hangs during warm-up, for example on first use after a model update, expect the pill to show "Speech analyzer stopped" within about 10 s, Console to show "Speech analyzer preparation timed out", and drawing and Finish to keep working.
- [ ] If Speech keeps hanging at warm-up, start two or three more sessions in a row. Each should show "Speech analyzer stopped": the first two after about 10 s, later ones at once. Console should show "Speech analyzer preparation timed out" for the first two and "Speech analyzer still busy with 2 abandoned preparations" after that. Drawing and Finish should keep working.
- [ ] If the recognizer writes "and" as & or dictates a dash, check that live words and the sent message read "rock & roll" and "wait — maybe", not "rock &roll" or "—maybe".
- [ ] Speak a short instruction, finish without drawing and paste into an editor. Expect a words-only receipt and transcript without images. With the model installed, repeat offline.
- [ ] Switch the default microphone during a session and keep speaking while marking. Look for a new first-buffer anchor in the log. Check that the transcript stays in order without repeated words at the join. If the input cannot recover, expect a voice warning and working drawing and Finish.
- [ ] Narrate a mark, undo it and redraw in silence. Expect the replacement to inherit the instruction. Repeat with new words between undo and redraw. The replacement should use those words and the paragraph should retain the original instruction.
- [ ] Without drawing, talk through a long instruction and pause. Expect dim draft words and bright final words in one line beside the pill, with the newest words still visible when the line fills. Check that it clears about 1.5 seconds after the last update. Check that Finish or loss of voice clears it immediately.
- [ ] If your speech language is right-to-left, speak a sentence long enough to fill the caption, then end with a short, distinctive word. Check that the final word stays visible. Repeat with a number or a word in Latin script.
- [ ] With two Pilcrow builds running, display a synthetic caption or Review window in the first. Start a mark on that display in the second and inspect the saved PNG. The first build’s private window must be absent. An unavailable still is preferable when Pilcrow cannot verify exclusion.
- [ ] Narrate two marks in succession without pausing. Expect live words while you speak. Once the words settle after at least 0.7 seconds of quiet, expect the newest settled instruction with its badge. It clears after about 1.5 seconds. Earlier instructions should stay hidden.
- [ ] Draw five marks quickly in silence, then say "Make these match." If the sentence is assigned to all five marks, expect three readable badges and `+2`. Try Amber and check the dark numerals and white outline. Start another mark while the badges are visible and check that the caption hides on pen-down. Repeat, undo one of the shared marks while the badges are visible, and check that the caption hides.
- [ ] Move the pointer into the caption area left of the pill, click or ⇧-draw there, then move away. Expect it to hide until you speak again. While live words are visible, mark a fresh pass elsewhere on the display and check that the saved screenshot omits the caption.
- [ ] With narration running, start a mark just as the caption is about to appear, so it shows mid-capture. Open the exported `frame-N.png`: neither the caption nor the pill or canvas should appear. If Console shows "A visible Pilcrow window is missing from shareable content", note which window.

## Settings and colour

- [ ] Open Settings twice. Expect one window. Record a valid Start shortcut, relaunch and check that it works. Try a chord another app already uses: the reason should show and the previous shortcut should keep working. Try a reserved chord such as ⌘C: the reason should show and the recorder should stay active until you cancel or choose a valid chord. Cancel with Esc and reset with unmodified Delete.
- [ ] Change the keyboard layout. Default shortcuts should follow their letters and a recorded custom chord should keep its physical key. A chord that becomes reserved should show as unavailable until a compatible layout returns or the chord is changed.
- [ ] Pick a new colour and check light and dark appearance. Verify readable Settings numerals and the chosen colour on the pointer ring, canvas marks and exported badges. Turn on Reduce Transparency and check that the Settings groups use opaque fills. Relaunch and check that the colour persists.
- [ ] Make Settings taller than the screen: use a short display or a larger-text display resolution, with Screen Recording and Microphone off. Expect the window to fit inside the visible area, with its top below the menu bar. The content should scroll so **Show** and **Clear** can be reached, and the Glass groups and accent wash should look as they do unscrolled. Turn access on, or switch to a taller resolution and reopen Settings. Expect no scroller, no scroll edge blur under the title bar, and the same layout as before. When a card appears or disappears, watch for a one-frame flash of a scroller.
- [ ] Use **Show** to reveal the outbox, then **Clear** with disposable captures present. Eligible captures should disappear and stale Review or HUD UI should close. The clipboard should stay unchanged.
- [ ] Temporarily replace `~/Library/Application Support/Pilcrow/Outbox` with an empty file named `Outbox`. Finish a disposable capture and expect **Couldn’t save capture** plus a `pilcrow-recovery-<id>` folder in `$TMPDIR`. Open Settings. **Clear** should be available even though the outbox holds no captures. Choose **Clear**. The recovery folder should disappear, **Review last capture…** should be unavailable and the clipboard should stay unchanged, whether or not Clear reports that some captures couldn’t be cleared. Restore the Outbox folder afterwards.

## Window context and visible text

- [ ] Draw around a legible “Save changes” label while speaking. The message should name the app and available window title once for that frame. The fix line should keep the instruction and add `on "Save changes"`. The image caption should contain only the spoken instruction.
- [ ] Mark different windows in separate passes and on separate displays. Each frame should use the window under its first mark. On a blank part of the desktop, expect the frontmost normal window on that display, or omitted context if none is available.
- [ ] Box text beside another label, point an arrow at text, pin a label and underline another. Areas should select whole words inside the shape. Pins and arrow tips should choose at most one nearby clear label. Underlines should follow the ink. Blank space and unreliable recognition should leave the visible-text field out.

## MCP from a fresh agent session

- [ ] Copy the setup command for your agent from Settings and run it in Terminal. Open a fresh agent session in a different project. Finish a marked capture without opening Review, then call `pilcrow_latest`. Expect the new fix list with PNGs.
- [ ] Call `pilcrow_list`, then `pilcrow_get` with the capture ID and one mark number. Expect the matching fix line, crop and frame header when available. Diagnostic JSON should stay out of the result.
- [ ] Discard the test capture in Review and call the tools again. It should disappear from latest and list, and a get by its old ID should fail. Repeat with Settings → Clear for another disposable capture.

## Release

- [ ] Check the rulesets and the workflow's refusals in a disposable repository, so protection on this repository stays on throughout. Its test tags can't be moved or deleted either, and the whole repository is deleted at the end. Create it, push `main` to it, add the two tag rulesets from [Building](building.md#protect-release-tags), and add a `release` environment with no secrets.

  ```sh
  gh repo create pilcrow-release-check --private
  git remote add check https://github.com/<you>/pilcrow-release-check.git
  git push check main
  ```

  1. Push `main` as `v0.0.0-ruleset-check` with `git push check main:refs/tags/v0.0.0-ruleset-check`. The test tags in these steps are never created locally, so a later `git push --tags` can't send one here. Its Release run should stop at the secrets check. Try to move it (`git push --force check main~1:refs/tags/v0.0.0-ruleset-check`) and to delete it (`git push check :v0.0.0-ruleset-check`). Expect GitHub to reject both. From an account without bypass, if you have one, invite it with write access and expect pushing a `v*` tag to be rejected.
  2. Add the five secrets to the disposable `release` environment with a placeholder such as `placeholder` as each value, never the real ones. Push `main` as `v0.0.0-version-check` (`git push check main:refs/tags/v0.0.0-version-check`). Expect the run to stop at the version check, and to stop there again when you re-run it.
  3. Make a commit that isn't on `main` and push it as the release tag: `git switch -c release-check main`, `git commit --allow-empty -m "Off-main check"`, then `git push check HEAD:refs/tags/v<version>`, where `<version>` is `PilcrowCore.version`. Expect the run to stop at the `main` check. Run `git switch -` and `git branch -D release-check`.
  4. Each check should stop with a clear error and leave no release. From each ruleset's **…** menu choose **Export ruleset** to keep the checked JSON. Then delete the disposable repository and its remote: `gh auth refresh -s delete_repo`, `gh repo delete <you>/pilcrow-release-check`, `git remote remove check`.
- [ ] In this repository, add the two rulesets, or import the exported ones under **New ruleset → Import a ruleset**, and check them without pushing a test tag. Expect two `active` tag rulesets that include `refs/tags/v*`: "Release tags never move" with the rules `update`, `deletion` and `non_fast_forward` and an empty bypass list, and the other with `creation` and you or the Repository admin role as bypass.

  ```sh
  gh api repos/umarali/pilcrow/rulesets --jq '.[] | [.id, .name, .target, .enforcement] | @tsv'
  gh api repos/umarali/pilcrow/rulesets/<id> --jq '{enforcement, include: .conditions.ref_name.include, rules: [.rules[].type], bypass: .bypass_actors}'
  ```

- [ ] Add the five release secrets to a `release` environment limited to `v*` tags, as in [Building](building.md#release). Push a tag that matches `PilcrowCore.version`. Expect the Release run to pass and leave a draft release with `Pilcrow-X.Y.Z.zip` and `Pilcrow-X.Y.Z.zip.sha256`. Check the log: no secret value appears, the spctl output shows `source=Notarized Developer ID`, and the delete-keychain step ran. The draft's notes should start with `Built from commit` and the SHA that `git rev-parse 'vX.Y.Z^{commit}'` prints after `git fetch --force origin tag vX.Y.Z`.
- [ ] On a Mac that has never built Pilcrow, download the zip from the draft in Safari. Run `shasum -a 256 -c` against the `.sha256`, unzip, move Pilcrow.app to /Applications and open it. Expect only the standard "downloaded from the internet" prompt naming the developer, with no unidentified-developer or malware warning. `spctl -a -vv` and `xcrun stapler validate` on /Applications/Pilcrow.app should both pass.
- [ ] Using the downloaded build, grant Screen Recording, quit and reopen. Expect access to persist. Copy the Claude Code MCP setup command from Settings and check that it points at /Applications/Pilcrow.app, not an AppTranslocation path. Then publish the draft.

## Collect evidence

In Review, choose **Show in Finder**. Normal captures live in
`~/Library/Application Support/Pilcrow/Outbox/<capture UUID>/`. Copy evidence
before the outbox prunes expired captures. Attach `strokes.json` for a recognizer
miss or `debug/voice.json` for alignment after checking what it contains.
See [reporting guidance](../CONTRIBUTING.md#report-a-recognizer-or-voice-problem).

Collect recent app logs with this command.

```sh
log show --last 15m --info --debug --predicate 'subsystem == "org.pilcrow.app"'
```

Include the macOS and Pilcrow versions, steps, expected and actual results, and
display arrangement and scales or microphone route where relevant.
