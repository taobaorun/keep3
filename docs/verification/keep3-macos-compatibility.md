# Keep3 macOS integration checks

2026-12-16 · macOS 15.7.7 · Apple silicon · Xcode 16.4

The [download page](../../website/app/components/ProductDownload.tsx) targets Apple silicon running macOS 14 or later. Run the following checks against a clean user profile and an upgraded profile with saved preferences. Record the exact system version, attached displays, permissions, and visible result.

## Coverage by host

| Host | Automated checks | Device checks still needed |
| --- | --- | --- |
| macOS 14 | Run the focused command below on a compatible local host | Calendar selection, settings panes, display changes and browser migration. Include 14.0 or 14.1 for the audio fallback before 14.2. |
| macOS 15 | Full Keep3Tests suite in CI. On 15.7.7, 669 passed and one live media snapshot test skipped. The final run with the screen locked also skipped six tests requiring key-window focus. All 66 focused tests and three Chrome worker tests passed. | Interactive checks with granted and denied permissions, repeated events, joining a meeting and a signed upgrade. |
| macOS 26 | [CI](../../.github/workflows/ci.yml) includes the three integration test classes and the Chrome worker tests. Remote execution is pending. | Verify actual window ownership, including restoration of an existing divider. Check pane destinations and calendar selection. |

[GitHub's hosted macOS runner list](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) includes macOS 15 and 26. A macOS 14 deployment target alone cannot test behavior on 14.

```sh
xcodebuild test -project Keep3.xcodeproj -scheme Keep3 -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath .build/DerivedData \
  -only-testing:Keep3Tests/ApplicationSurfaceTests \
  -only-testing:Keep3Tests/CalendarSessionCoordinatorTests \
  -only-testing:Keep3Tests/IslandExperienceTests CODE_SIGNING_ALLOWED=NO
node --test scripts/tests/playing-tab.test.mjs
```

## Menu bar and application launching

[FB18327911](https://github.com/feedback-assistant/reports/issues/679) describes shared ownership by Control Center on a macOS 26 beta. [Barkeep](https://github.com/BozhengLong/Barkeep) documents the same issue on Tahoe. In the original simulation, two adjacent items with independent owners became zero recognized items when all windows shared the Control Center PID.

[MenuBarStore](../../Keep3/Overlay/MenuBarStore.swift) now starts with a narrow marker. [MenuBarRow](../../Keep3/Overlay/MenuBarPlacement.swift) checks ownership and row continuity before the spacer widens. If the row stays unverifiable for two seconds while the surface is available, Keep3 removes its divider and suspends collection. Per-app choices survive. Keep3 does not attempt to launch a third-party application by guessing its identity from Control Center's PID.

- Enable collection on first launch, then with a saved divider. Every hidden application must have a working launch target. A shared owner or an unresolved item on the left must leave the icons accessible in the menu bar.
- Toggle a single item. Other items must stay hidden throughout the move. Repeat across lock, sleep and display changes.
- Exercise a one-point gap and an overlapping invisible mirror. Exact edge matches take priority. Two live display rows of heights 24 and 37 pt each yielded ten reachable icons in the local read-only probe.
- Check control identifiers with Screen Recording and Accessibility granted, denied and undetermined. Test Wi-Fi with a nonbreaking hyphen, Battery in French, Japanese and Spanish, and an unknown description. Unidentified controls and Now Playing stay native. Stage Manager opens Desktop settings and Fast User Switching opens Users & Groups.

## External navigation

[ExternalNavigation](../../Keep3/App/ExternalNavigation.swift) centralizes application dispatch. All 20 primary settings targets resolved to System Settings on the local host. Launch Services also accepted a fabricated pane during the initial audit, so check the visible destination manually. See the [macOS settings URL catalog](https://github.com/ssbozy/macos-settings-urls) for comparison.

- Exercise the six permission buttons for Calendars, Bluetooth, Location Services, Accessibility, Screen Capture and Automation. Check the modern destination, an unavailable extension, and an explicit dispatch failure. The last fallback opens System Settings.
- Open two simultaneous Calendar events, a recurring occurrence, and a rescheduled instance. [CalendarNavigation](../../Keep3/Calendar/EventKitCalendarAdapter.swift) sends the item identifier only to Calendar. If a link is unavailable or rejected, it opens Calendar and attempts the date only with existing automation access.
- Select another day in the month and open it using the toolbar and keyboard. Only this explicit date action can request Calendar automation. With access denied, Calendar should still open. Ordinary browsing must not request automation.
- Join an allowed HTTPS meeting with a working browser. Repeat with a missing or failing handler. Keep3 should offer to copy the meeting link, write only after confirmation and avoid dismissing the agenda on dispatch failure.

## Chrome playback companion

[PlayingTabRegistration](../../Keep3/Media/PlayingTabBridge.swift) repairs the executable path of an existing Keep3 native messaging registration when its previous executable is gone. Test a move from Downloads to Applications, two installed copies, a foreign registration, an explicitly removed connection, and a disabled playback-tab preference. Only the first case should change the manifest. A repair must leave the browser extension scripts untouched.

The local checks used temporary Chrome fixtures and read-only window and handler probes. They did not open personal events, move live menu items, automate a personal browser, change permissions, or replace the installed app.
