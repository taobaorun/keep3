# Changelog

All notable user-facing changes to Keep3 are recorded here.

## [1.3.3] - Unreleased

### Added

- In Automatic mode, each player has its own expanded page. Swipe down
  or middle-click to cycle through players and other components. Browsing
  keeps the macOS Now Playing target and media keys unchanged. The compact
  view and the calendar pair follow the primary player. Click Play on
  another page to start that player and follow its Now Playing session.
  Players with track navigation show Previous and Next on their own pages.
- Press Space while hovering over an expanded player to play or pause.
  Moving the pointer away or closing the player releases the shortcut.
- Keep3 can pause the original player when another app starts audio or a
  call begins. This is on by default in Now Playing. If the new app takes
  over system playback controls, optional Accessibility access lets Keep3
  use the original player's Pause menu item. Resume playback manually.
- A silver Bose QuietComfort 35 II model and hardware-based identification
  for renamed headphones. Preview a connected headset with its actual
  battery reading directly from Devices & Battery.

### Fixed

- Play can resume the displayed player when an empty QuickTime window
  still owns the media keys. Repeated clicks while the button is waiting
  for a state change no longer cancel each other out.
- Menu bar collection rechecks the current app bundle after an update or
  move. When pinned icons already form a separate group, Keep3 can restore
  the boundary using its own divider without dragging the icons.
- Single-battery headphones now show the reported overall charge. Unused ear
  and case slots no longer replace it with zero or trigger a false warning.
- Rotating device previews use a single Core Animation texture and avoid
  refreshing the settings window for every frame.

## [1.3.2] - Local build

### Fixed

- The shackle now springs up, settles slightly and turns 45° around its
  vertical hinge. The case stays in place during locking and unlocking.

## [1.3.1] - Local build

### Fixed

- Scrub directly in the expanded player, split view and lock screen. The
  position follows the pointer immediately and holds the latest release
  until playback catches up, the player rejects it, or the wait expires.
- Fade visible lock widgets together on unlock, with input disabled before
  the handoff. Screen changes, revoked access and relocking clear them at once.

### Changed

- Update individual waveform bars using Core Animation. Long media labels
  now animate between their endpoints without rebuilding text every frame.

## [1.3.0] - Local build

### Added

- Browse a full month, pick a date, or expand the all-day group. Link a meeting
  to a priority to bring it back briefly after the meeting. Silence or hide one
  occurrence, and schedule reminders before the event and when it starts.
- Choose lock screen widget order, music card position, playback and volume
  permissions, idle timeout, screen saver visibility and lock-time alerts.
- Select a playback source, change supported speeds, jump through long audio
  and video, and return to an unambiguous browser tab. A separate Chrome
  companion is available. Media badges reflect reported playback metadata.
- Preview original device models and sounds, view reported earbud and case
  levels, and customize alerts separately for volume, brightness and Focus.
- Practice gestures without changing playback, check feature permissions,
  and optionally use approximate location for weather.

## [1.2.1] - Local build

### Changed

- Keep3 now plays “Three Knocks” (三叩) when you lock or unlock your Mac.
  Three soft notes settle into a low tap on lock and rise to a light ring
  on unlock. Both sounds are synthesized locally without recorded samples.
  The separate sound switches and preview buttons work as before.

## [1.2.0] - Local build

### Added

- The top lock icon closes and opens with separate, original sound cues.
  Listen to either sound and preview the sequence without locking your Mac.
- Read selected status fields in a row below the clock. See album art, the
  song, artist and progress on a separate read-only music card. Choose a
  clear, reflective glass or frosted background.
- Album details and the two sounds have separate preferences. The music card
  follows the player that was playing at lock time while its subscription
  remains active. Activity from another source stays off the lock screen.

## [1.1.5] - Local build

### Fixed

- Place opt-in lock widgets in their own temporary display group on compatible
  Macs. Keep the desktop preview separate and release the group on unlock.
  The group relies on private macOS graphics APIs and may be unavailable
  after system updates.

## [1.1.4] - Local build

### Fixed

- Show the opt-in summary in a dedicated read-only lock panel below the clock.
  Restore it when a locked display wakes, and cancel it immediately on unlock.
- Keep the desktop preview separate from the lock screen. Report when no
  selected information is available or macOS reports the panel as obscured.

## [1.1.3] - Local build

### Changed

- Removed the return-to-priorities button from the player. Playback controls
  stay centered. Swipe down or middle-click to switch activities.

## [1.1.2] - Local build

### Fixed

- Keep both upper corners of the notch symmetrical as it expands and
  contracts. The left edge no longer bends into the player.

## [1.1.1] - Local build

### Fixed

- Keep the top corners rounded during hover and keep the notch anchored when
  switching between priorities, media, the two-column view and the calendar.
- Let gestures reverse an opening panel. A mouse click no longer pins the
  panel when Keep3 is frontmost. Explicit keyboard navigation still stays open.
- Keep the calendar visible when pausing playback in the two-column view.
  Players with no timeline or track controls use a shorter single-row layout.

## [1.1.0] - Local build

### Added

- Adjust the top display for a built-in, primary, specific, or every screen.
  Hover to preview or choose a delay to expand. Click the sides to return to
  the player or pause. Pull back before releasing to cancel a swipe.
- Keep the panel open while cycling activities with a downward swipe or
  middle click. View playback and calendar side by side and open a supported
  meeting link. Each calendar has separate compact and expanded visibility.
- Preview system feedback in Settings. Choose power, headphones, Focus,
  brightness, volume, and departure reminders. Media key handling, audio
  analysis, travel estimates, weather and lock screen summaries are opt-in.
- See the [interaction and permissions guide](docs/keep3-island.md).

### Changed

- Preserve the current activity across transient feedback and discard stale
  preview or notification completions. Cache expensive regions during panel
  transitions and honor Reduce Motion and Reduce Transparency.
- Preserve individual accessibility identifiers in the editor and History.

## [1.0.6] - 2026-12-12

### Changed

- Start typing in the first card on a fresh launch. Press Return to see your
  priority at the top of the screen. Keep3 remembers if you hide the title.
- The first card is always the current focus. Drag a folded card, number
  or illustration vertically to reorder. Release to save or press Escape
  to cancel.
- Pull a card left or right until the archive indicator fills, then release.
  Pull back or press Escape to cancel. Shift-Command-A archives the expanded
  card. Undo appears in the editor header for eight seconds.
- Cards fill the space previously used for tips. The top display and Settings
  still let you hide the title. Delete and quit confirmations are shorter.
- Cards no longer have a More menu. Permanent deletion is available only
  in History and requires confirmation.
- Click anywhere on a folded card to edit it. Click the number or illustration
  to fold it again. Opening a card preserves the current focus.
- Return to your priorities from the expanded player without interrupting
  playback. The current card and its top display share a number and color.
- Preview the top display on the current screen and set rotation in the same
  pane. Notched and floating displays keep separate width preferences.
- Export active priorities from History even before the first archive.
- Notes grow with the text and scroll with the card. Numbered lines use hanging
  indents. Return continues a list and a second Return ends it.
- Open cards, History, and Settings in separate windows with Command-1,
  Command-2, and Command-comma.
- A soft shadow follows the card as you drag. Neighbouring cards make
  room for the drop. Turn off motion in Interaction settings or use
  macOS Reduce Motion.

### Fixed

- Over-limit edits stay with the card while Keep3 is running. Copy the draft
  or correct it before archiving. Keep3 checks for unsaved changes before
  quitting and offers a retry when a local write fails.
- Notes and the surrounding window now update together when switching between
  light and dark appearances.

## [1.0.5] - 2026-09-05

### Added

- Priorities can be archived without being permanently deleted, reviewed later
  in a read-only History destination, and exported with active items as Markdown.

### Changed

- Refined top-surface motion, press feedback, content-proportionate expansion,
  keyboard accessibility, Settings previews, and Reduce Motion behavior.
- Unified the main-window tab layout, sidebar selection treatments, input focus,
  and restrained Keep3 brand accents while keeping action buttons neutral.

### Fixed

- Compact priority titles now receive a bounded text region, tighten gently, and
  use a tail ellipsis instead of being clipped at the surface edge.

## [1.0.4] - 2026-08-13

### Changed

- Refined the Calendar surface around the physical notch with balanced spacing,
  clearer event-title hierarchy, and a quieter ongoing-event treatment.

### Fixed

- The standard Settings command and Command-comma shortcut now open Keep3's
  populated settings destination instead of an empty system Settings window.

## [1.0.3] - 2026-08-12

### Fixed

- Restored Calendar authorization in hardened distribution builds so enabling
  Calendar can show upcoming events after the user grants access.

## [1.0.2] - 2026-08-12

### Changed

- Refined the Calendar surface with a clearer primary-event card, calmer
  secondary-event timeline, and consistent hierarchy between compact and
  expanded presentations.
- Grouped upcoming events by today and tomorrow, and added more polished
  loading, empty, permission, and refresh-failure states.
- Kept event timing intentionally static so the surface stays readable without
  introducing a distracting live countdown.

## [1.0.1] - 2026-08-03

### Fixed

- Homebrew now prints exact first-launch steps for unsigned builds while keeping
  macOS quarantine and Gatekeeper protections enabled.
- The DMG now includes a standalone first-launch guide, and the product website
  presents the same guidance before users attempt to open Keep3.

## [1.0.0] - 2026-08-01

### Added

- A native macOS surface for keeping up to three priorities visible around the
  menu bar notch.
- Media playback status, artwork, progress, and supported playback controls.
- An explicitly enabled local Calendar view that keeps event data on-device.
- Direct DMG packaging, Sparkle update metadata, and Homebrew channel
  projections for GPL-3.0-only distribution.

### Fixed

- Compact artwork now flips in place when tracks change instead of
  intermittently swinging around the notch.
- Media player discovery continues to work with the private MediaRemote helper
  compatibility boundary used by Keep3.
