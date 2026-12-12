# Keep3 Event Surface Verification

## Scope

This record covers the post-MVP event surface iteration:

- ordered priorities, media, and Calendar components;
- hardware-aligned, compact, and expanded surface levels;
- vertical depth/component navigation with threshold-crossing haptics,
  including expanded Media Up returning to compact Media while Down and
  non-media component navigation remain directional;
- horizontal media track gestures with directional feedback;
- token-confirmed compact track metadata peeks with Next fixed-left, Previous
  fixed-right, and separate title and artist below the hardware notch;
- opt-in EventKit Calendar content;
- keyboard, accessibility, display-lifecycle, and XPC boundaries;
- named VoiceOver depth/component actions backed by the shared navigation state
  machine.

## Automated evidence

- Swift strict formatting/lint: passed.
- Focused correction suites: 82 passed, 0 failed.
  - priority availability and Calendar fallback;
  - one recognition haptic when a valid depth/component or track gesture first
    crosses its lock threshold, before gesture-end commit;
  - rotation resume across component switches;
  - screen-frame gesture ownership and resize cancellation;
  - media accepted/rejected/timeout/content-confirmation behavior;
  - metadata peek timing;
  - Calendar authorization, mid-query revocation, and request failure;
  - keyboard ownership across component rendering.
- Baseline UI automation before the review fixes: 4 passed, 0 failed.
- Calendar UI fixture and zero-priority fallback scenario: implemented; execution
  is pending an unlocked console session. The 2026-07-26 attempt was blocked
  before assertions because macOS reported `CGSSessionScreenIsLocked=Yes` and
  XCUIApplication could not activate either the new scenario or an unchanged
  baseline scenario.

## Media correction evidence

| Gate | Status | Evidence required |
|---|---|---|
| Directional geometry | Pending | Next preserves the baseline left edge and wing; Previous preserves the baseline right edge and wing through pending, confirmed, and retract phases |
| Metadata hierarchy | Pending | Notched placement uses a continuously rounded 68-point shelf below the notch with separate title and artist lines and no inline wing metadata; floating placement preserves the same hierarchy |
| Expanded Media navigation | Pending | A real upward two-finger gesture collapses expanded Media to compact Media without changing component; Down and expanded non-media gestures keep their established component navigation |
| Accessibility parity | Pending | The activated keyboard and VoiceOver action is named "Return to normal player", focuses compact Media after collapse, and announces that state once |

## Four-direction keyboard follow-up

The expanded Priorities, Media, and Calendar surfaces now share one explicit
keyboard-navigation affordance. Its visible direction summary and accessibility
hint are derived from the current component state:

- Priorities show Left/Right only when more than one item can be browsed and
  include Return because the visible priority can be opened.
- Media show Previous and Next only when the active session exposes those
  capabilities; Up returns expanded Media to the normal player and Down moves
  to the next surface.
- Calendar show only Up/Down component navigation and do not advertise a
  horizontal or Return action.
- Once activated, the affordance changes to a green “Enabled” state and Keep3
  announces the available actions. Escape announces exit before the keyboard
  session restores the previously active application.

Per the 2026-07-27 acceptance request, this follow-up is left for human
verification rather than claiming a new automated run:

1. Hover each compact surface and confirm Keep3 does not become active.
2. Expand Priorities with two or more items, activate the keyboard affordance,
   and confirm the visible “Enabled” state; use Left/Right to browse, Up/Down to
   change surface, and Return to open the item currently shown. Confirm the
   Keep3 editor remains frontmost after Return.
3. Expand Media with asymmetric Previous/Next capabilities and confirm only the
   supported track directions are advertised and actionable.
4. Expand Calendar and confirm its affordance advertises Up/Down only.
5. Press Escape from each active session and confirm the exit announcement,
   compact surface, and focus restoration to the application active before
   Keep3.

## Unified surface motion follow-up

All current and future surface components share one top-aligned level
transition: a non-overshooting 220-millisecond ease-in-out. Provider content
changes atomically inside that container, so Priorities cannot retain or
stretch its compact layout while expanding.

Pointer exit is also a surface-level contract rather than a Media exception:
any expanded Priorities, Media, Calendar, or future component returns to compact
when the pointer leaves its active frame. Per the 2026-07-27 acceptance request,
verify this behavior manually:

1. Expand each available component and move the pointer outside the surface.
2. Confirm each component returns to compact with the same top-aligned motion.
3. Rapidly repeat expansion and collapse for Priorities and confirm the content
   does not cascade, stretch, or run a second shape animation inside the shared
   container.
4. Enable Reduce Motion and confirm level changes remain functional without
   spatial movement.
5. On a floating display, confirm expanded Priorities grows by 16 points on
   each side from its compact width and remains horizontally centered.
6. On a notched display, confirm expanded Priorities keeps the compact left and
   right edges instead of narrowing as it opens.
7. Close the main window, click the notch surface to enter keyboard navigation,
   and confirm neither the editor nor Settings window opens.
8. Confirm arrow-key navigation still works after that click, then press Escape
   and verify focus returns to the previously active application.
9. With an existing document, quit and relaunch Keep3. Confirm that the top
   surface starts without an editor or Settings window. Reopen the running
   app from the Dock and confirm that the main window appears.

## First use and title visibility

1. Use a fresh state path and preferences suite. Launch without the UI test
   shortcut that opens the editor. Type a priority immediately, press Return,
   and close the window. Verify that the title remains visible and opens
   the same card from the expanded surface.
2. Hide the title, relaunch and confirm the choice survives. Hover to preview,
   then leave the surface. Check the menu bar hit region after keyboard exit.
3. Click the second card to open it. Click its number or illustration to
   fold it and ensure the first card is still current. Check that the title
   and notes remain editable. Move the second card to the top by dragging
   its title. Verify that it becomes current. Drag the third card
   to the top, check the live insertion preview and cancel with Escape.
   Repeat and release. The new first card must become current in the editor
   and top surface, retain its artwork and keep its position on relaunch.
   Verify that moving the first card down promotes the next card.
4. Replace a short note with 507 characters. Verify that the seven-character
   excess is shown, switching cards retains the draft, and the stored version
   is unchanged. Cancel Quit and verify the affected card reopens. Correct
   the draft to 500 characters, then check the saved document after restart.
5. With no archive, open History, export all active priorities and return to
   the cards. Try a short horizontal drag, pull past the threshold and back,
   and cancel with Escape. Check that each leaves the document unchanged.
   Pull left or right past the threshold and release. Verify exactly one
   archive, then undo. Repeat on a single card and with Shift-Command-A.
   Check that only History offers permanent deletion, and test both cancel
   and confirm on a sample snapshot.
6. Change the primary display. On a notch, check all three effective widths
   against the preview. On an external display check the independent floating
   width. Switch appearances with a note selected and verify text contrast
   and selection.
7. From expanded Media, use the return action with priorities and Calendar
   both available. Verify that the action goes directly to the current
   priority without sending a playback command.

## Paused media availability follow-up

A controllable paused media session remains a component; playback state no
longer doubles as component availability. Playing a new eligible session may
auto-select Media once, while pausing keeps the current component selection and
manual selection continues to win for the session.

Per the 2026-07-27 acceptance request, verify this behavior manually:

1. Pause selected Media and confirm it remains visible with a usable Play
   control.
2. While a session is paused, switch to Priorities or Calendar and then back to
   Media without reopening the source application.
3. Launch Keep3 before or after a supported native player that has never played
   in the current process, and confirm Media becomes navigable with a usable
   Play control without first activating playback in the source application.
4. Start playback and confirm Media auto-selects once unless another component
   was manually selected during the same media session. Confirm the dormant
   placeholder upgrades to the normal title, artwork, and controls without
   reopening either application.
5. Stop playback and confirm Media remains manually navigable with a usable
   Play control; quit the source and confirm Media is removed. Relaunch the
   source without playing and confirm Media returns after lifecycle
   reconciliation.
6. Repeatedly use Keep3's Play/Pause control and confirm the current cover never
   flashes to the fallback music-note icon.
7. Change to confirmed content without artwork and confirm the previous cover is
   cleared rather than retained for the new content.
8. Hover the compact waveform and confirm it crossfades in place to Pause while
   playing or Play while paused; moving away restores the waveform.
9. Activate the hovered waveform region and confirm it toggles playback without
   entering keyboard navigation or expanding the surface.

## Release checks

- Full Keep3Tests suite: 206 executed, 205 passed, 1 live-environment test
  skipped, 0 failed.
- Static analyzer: passed.
- Swift strict formatting/lint and `git diff --check`: passed.
- arm64 Release build: passed.
- Final local ad-hoc deep signature verification: passed for the application
  and embedded XPC service.
- Dynamic-only MediaRemote boundary: passed. `otool` and `nm` show no static
  MediaRemote dependency or undefined MediaRemote symbols in either executable.
- Installed `/Applications/Keep3.app` launch: passed; the app and embedded media
  service were both running from the installed bundle.
- Live media snapshot: passed. The installed helper registered with
  `mediaremoted` and resolved a playing
  `com.netease.163music`/网易云音乐 session.
- Dormant NetEase upgrade (Debug, 2026-07-28): passed. A process-bound
  placeholder accepted Play, then upgraded through the resolved player path to
  title, artist, album, artwork, Play/Pause, Previous, Next, and Seek. A
  subsequent single UI click changed playback to `playing`; pausing preserved
  the same normal player payload.
- Physical two-finger direction, trackpad haptic, expanded Media retreat, and
  accessibility focus/announcement require the installed Release app on an
  unlocked, interactive console with human input.

## Privacy and isolation

- Calendar remains disabled by default and permission is requested only from
  Settings.
- EventKit work runs behind a serial actor and returns normalized, bounded
  `CalendarEvent` values.
- Authorization loss clears cached titles before publishing a denied or
  restricted state.
- Calendar values do not enter the media XPC service.
- MediaRemote remains dynamically resolved inside the embedded XPC service.
- An interrupted media client invalidates its connection immediately, and
  monitoring, publication, and commands are bound to the active client
  generation.
