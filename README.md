# ScreenBaton

Keeps your Mac's desktop in sync with your monitor switch.

ScreenBaton is a small macOS menu bar app for two Macs sharing one external display through
a KVM switch. It automatically removes the shared display from a Mac's desktop when you
switch away, then restores it when you switch back.

**Experimental prototype.** One automatic switching cycle has been independently verified
on the initial hardware setup. Repeated switching, sleep/wake, crash recovery on real
hardware, and a second Mac still need qualification. Keep your MacBook lid open and retain
a known recovery option while testing.

## The problem

Some KVM switches use **EDID emulation** to keep both computers believing their monitors
are connected, even when only one computer is showing on the screen. This avoids some
display reconfiguration, but it can leave the other Mac with an invisible extended desktop.
Windows and the pointer can end up on a display you cannot see.

Display utilities can disconnect that display manually. ScreenBaton's narrower purpose is
to follow the existing hardware button automatically, without an extra menu bar action
every time you switch computers.

## How it works

During setup, select:

- The shared external display.
- A specific USB device that disappears from this Mac when the KVM switches away and
  reappears when it switches back.

ScreenBaton watches that USB device:

| Observation | Action |
| --- | --- |
| Device disappears after automation has armed | Logically disconnect the selected display. |
| Device returns | Restore the display and its original arrangement, if ScreenBaton disconnected it. |
| State is unsafe, ambiguous, or unsupported | Pause automatic control and report the problem. |

ScreenBaton **follows** the KVM; it does not switch the monitor's input or replace the
hardware. The physical button remains the normal daily control.

For automatic behavior on both Macs, install and configure the same app on each one.
There is no inverse setting and no network coordination: the departing Mac sees USB
disappear while the receiving Mac sees it return.

## Requirements and limits

- macOS 14+ is the deployment target, not a compatibility guarantee.
- Swift 6+ and Xcode or Apple's Command Line Tools to build.
- A MacBook with its built-in screen open, active, and usable as the recovery display.
  Closed-lid operation, mirroring, and setups without a usable built-in display are
  deliberately refused for automatic disconnect.
- One selected external display per Mac.
- A KVM whose selected USB device moves with the shared display. **USB-only switching
  mode is not supported:** moving USB alone must not trigger display disconnection.
- No overlapping display automation from another utility while qualifying ScreenBaton.

Unplugging the dock removes the shared display from macOS. ScreenBaton shows **Offline**
and keeps your saved preference. Reconnect the same display and select this Mac to arm
again. A display ScreenBaton intentionally disabled during a switch still follows normal
recovery. If the display remains visible to macOS, USB loss alone cannot distinguish a
switch from an unplug.

A sustained hub failure can resemble switching away. USB presence is a proxy for the
hardware switch, not direct proof of which monitor input is active.

### Initial hardware test

The verified setup was an Apple M3 Pro MacBook, macOS 27.2.1, a Dell U3415W, and an
[AV Access iDock C20](https://www.avaccess.com/products/idock-c20/) with one monitor
connected. The selected USB device was `AV Access iDock`.

The C20's EDID emulation explains the invisible desktop in this setup. Use its normal
KVM mode, not USB-only mode. Its dual external outputs mirror on macOS because its
dual-display implementation uses MST; independent dual-monitor operation is outside
ScreenBaton's initial scope.

Other switches and Macs may work, but have not been qualified.

## Build and install

```bash
git clone https://github.com/dpeterson01/ScreenBaton.git
cd ScreenBaton
swift test --scratch-path .build/test-validation
bash scripts/build-app.sh
open /Applications/ScreenBaton.app
```

The script builds and ad-hoc signs the app, then installs it into `/Applications`, so it
appears in Finder's Applications list. It does not launch the app or change your saved
settings. It refuses to build while ScreenBaton is running or replace an unrelated app,
verifies the staged copy, and replaces the whole bundle rather than merging new files
into an older version.

If `/Applications` is not writable, install for your user instead:

```bash
mkdir -p ~/Applications
bash scripts/build-app.sh ~/Applications
open ~/Applications/ScreenBaton.app
```

Do not keep active copies in both locations. The build is still available in `.build`
for development, but use your installed copy for normal operation.

### Checking and installing updates

The menu shows the installed version and checks GitHub Releases on launch when due and
roughly every 24 hours while running. **Check for Updates…** runs immediately. A newer
stable release offers **Install ScreenBaton…**. Sparkle verifies the signed update and
manages installation and relaunch. No release is installed automatically. Checks contact
GitHub with a standard HTTPS request without sending device or configuration data.

### Packaging a GitHub release

Build on the target architecture. Run `bash scripts/package-release.sh --dry-run`
to build in a temporary directory, sign the app and Sparkle helpers ad hoc, and
verify the extracted ZIP. This skips Apple services, Gatekeeper assessment and
Sparkle feed generation. It leaves your installed app untouched.

**One-time setup on the signing Mac**

1. Once your paid membership is active, create a
   [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
   for your team. Confirm the identity appears in `security find-identity -v -p codesigning`.
   If several match, set `DEVELOPER_ID_APPLICATION` to the full certificate name.
2. Create an app-specific password at [Apple Account](https://account.apple.com/).
   Replace the email and Team ID below, then enter the password at the secure prompt.
   The script uses the Keychain profile named `ScreenBaton` unless you set `NOTARY_PROFILE`.

   ```bash
   xcrun notarytool store-credentials ScreenBaton --apple-id "you@example.com" --team-id "YOURTEAMID"
   ```

3. Keep the existing Sparkle key for `io.github.dpeterson01.ScreenBaton` in the
   login Keychain and maintain a secure backup. Existing installations use its
   public key to verify updates.

**For each release**, increment both version fields in `scripts/build-app.sh`
(currently 0.2.1, build 5), then run the following commands.

```bash
swift test
bash scripts/package-release.sh
```

Packaging signs the helpers, framework and app with Hardened Runtime and secure
timestamps. It uploads a ZIP to Apple for notarization, waits for acceptance,
staples the ticket to the app and builds a new ZIP. It checks the extracted app's
signature, ticket and Gatekeeper assessment before generating the Sparkle feed.
If Apple rejects a submission, inspect the log with
`xcrun notarytool log SUBMISSION_ID --keychain-profile ScreenBaton`.

Test the final ZIP on another Mac before publishing. Upload the ZIP and
`appcast.xml` from the printed output directory together to a stable GitHub
release tagged `vMAJOR.MINOR.PATCH`. Keep the ZIP unchanged so its Sparkle
signature stays valid. Packaging does not publish to GitHub.

### Updating a local installation

Choose **Quit ScreenBaton** before rebuilding or installing an update, then run:

```bash
git pull --ff-only
bash scripts/build-app.sh
open /Applications/ScreenBaton.app
```

Use the same installation directory each time; if you installed in `~/Applications`,
pass that directory again and open its copy. Updating the GitHub repository alone does
not update an installed app; rerun the script. Configuration remains in Application Support.

### Launch behavior

When unconfigured, ScreenBaton
opens setup automatically. It appears in the Dock while setup is open, then returns to
the menu bar after Save or Cancel. Cancelling leaves it unconfigured, so setup opens again
on the next launch. A startup recovery fault takes priority over setup.

Once configured, launches stay in the menu bar without opening a window. Choose
**Configure display and USB switch...** there to reopen setup. You can also open the app
in Finder, where it has a blue display-and-baton icon with a straight, flat-ended baton.

The build script generates the Finder icon at standard and Retina sizes using the original
vector artwork in [generate-icon.swift](scripts/generate-icon.swift), then bundles and signs
the resulting icon with the app. It requires no additional graphics tools or downloaded assets.

The display icon has a state badge:

| Badge | Meaning |
| --- | --- |
| Green check | Automation is armed, including while switched away. This does not mean the display is connected. |
| Gray minus | Offline. The shared display is absent and automation will wait for reconnection. |
| Gray pause bars | Automation is paused. |
| Orange dots | Automation is enabled but waiting to arm, such as after startup or wake. |
| Blue circular arrows | A display operation or startup recovery is in progress. |
| Red exclamation mark | A fault needs attention. |
| Gray question mark | Select a display and USB device in Configure first. |

Hover over the icon for the current status, or open its menu for more detail. Badge shapes
also distinguish the states without relying on color. The display outline adapts to light
and dark appearances.

Local installs from `scripts/build-app.sh` use ad hoc signing and skip notarization.
No paid developer membership is needed for a
local build. Follow normal macOS approval mechanisms; do not disable Gatekeeper.

Enable launch-at-login from the installed copy, not the development build. Disable it
before moving the app to a different installation directory, then enable it again from
the new location. Launch-at-login is optional, not crash supervision.

The test suite runs without third-party packages. The app build downloads a pinned Sparkle
framework from GitHub, verifies its SHA-256 checksum and caches it under .build.

Some Swift 6.4 Command Line Tools builds fail to discover the bundled `TestingMacros`
plugin, even with a fresh cache. If that error occurs and you use Command Line Tools
with the plugin at the following location, this explicit-load workaround has been tested:

```bash
swift test --scratch-path .build/test-validation \
  -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

Other toolchain layouts may put the plugin elsewhere; do not install unrelated packages
to resolve this bundled-plugin discovery problem.

## First-time setup

1. Select this Mac with the physical KVM button and keep its lid open.
2. Pause any competing display automation.
3. Open ScreenBaton. Setup opens automatically when unconfigured. To change existing settings,
   choose **Configure display and USB switch...** from its menu.
4. Choose the shared external display. Use **Detect switch…** to test which USB devices
   follow the hardware button, or choose a USB device manually if you have already verified it.
   Do not choose an unrelated webcam or a permanently attached hub.
5. **Enable automatic switching after saving** is checked for new setups. Existing setups
   show the saved preference. Save to apply your choices.
6. Allow a few seconds for **Automatic: this Mac selected**. If previously paused, choose
   **Enable automatic switching** in the menu once. No new detection is required.
7. Switch away and back. Verify that the display is actually removed from the departing
   Mac's desktop and restored on return, rather than merely showing black.

Configure and test each Mac independently. USB serial numbers identify devices when
available; otherwise identity is tied to the selected port and needs reconfiguration
if the device moves.

### Detecting the switched USB device

Start with this Mac selected and the MacBook lid open, then choose **Detect switch…** in setup.
Switch to the other computer for at least five seconds, switch back, and wait five seconds.
Repeat when the progress message asks for cycle two. The test samples USB presence every
quarter second and requires each disappearance and return to remain stable for 1.5 seconds.

After two cycles, setup recommends a device that disappeared and returned twice. If several
devices qualify, setup offers **Use all detected devices** or a single candidate.
With a group, all must disappear to disconnect and any one can trigger restoration.
Existing single-device setups stay unchanged until you run detection and save. Confirm that the shared monitor
followed USB on both cycles before saving: USB observation alone cannot prove which video
input is selected, and USB-only switching is not supported. Device names are not evidence;
for example, a dock's Ethernet adapter may remain attached while its other USB devices move.

Detection restores any ScreenBaton-owned disconnected display and pauses automation through
the normal setup path. The USB test itself does not change displays or save configuration.
**Stop detection**, Cancel, or closing setup stops capture. A two-minute timeout, sleep,
closed lid, or USB read error stops the test with guidance to retry. Retry starts with fresh
observations; duplicate device identities cannot qualify. Manual selection remains available.
Setup waits three extra seconds after the first result for slower devices behind a hub.
Cancelling setup resumes the saved preference. Quitting restores the desktop and keeps that
preference for next launch. **Pause & restore** and standalone recovery stay paused across
launches. Older installations may have saved a pause on quit. Enable switching once to resume.

### Diagnosing missed switches

Open **Diagnostics** for a snapshot of the display, each USB device and up to 50 recent events from this launch. If ScreenBaton is waiting for the saved device, select this Mac
and reconnect the dock to the original port. Devices without serial numbers are port-specific.
For a history of USB presence changes, arming, sleep, display operations and faults, run:

```bash
/usr/bin/log show --last 1h --style compact --predicate 'subsystem == "io.github.dpeterson01.ScreenBaton" AND category == "Switching"'
```

These events use the macOS unified log. Retention depends on macOS. The app does not include
USB serial numbers or display UUIDs in these events.

### Coming from the DeskSwitch prototype

Use the old app's **Pause & restore**, verify the desktop, and choose **Restore & quit**
before opening ScreenBaton. Disable the old app's launch-at-login entry if you enabled it.
Do not run both controllers at once.

ScreenBaton has its own app identifier and state directory. It does not import the old
prototype's settings or recovery journal; configure it afresh after the old app has restored
the display.

## Recovery

Use **Pause & restore** from the menu. **Quit ScreenBaton** restores an app-owned disconnected
display before normal exit. Quitting through the Dock during setup uses the same recovery
path. A failed restore is reported and cancels quitting rather than silently leaving the display disabled.

The same executable has a standalone recovery command:

```bash
/Applications/ScreenBaton.app/Contents/MacOS/ScreenBaton status
/Applications/ScreenBaton.app/Contents/MacOS/ScreenBaton restore
```

If you moved the app, use the corresponding path inside that app bundle.
The `restore` command also pauses persisted automation, including in the running app.
It can run when the menu bar process has stopped.

If recovery fails:

1. Keep the built-in screen open and usable.
2. Read the reported error and retain the recovery files.
3. Relaunch the app or retry the standalone command after any in-flight operation finishes.
4. Do not delete the journal to silence a fault or repeatedly force concurrent display changes.

A crashed app does not automatically restart. A hung process may hold the operation lock;
the recovery command reports a timeout instead of changing the display concurrently.
There is no root daemon or separate always-running recovery helper.

## Safety and private macOS functionality

Display disconnection uses private macOS functions. Apple can change or remove them in an
OS update. The current implementation is **not suitable for Mac App Store submission**:
Apple's [review guidelines](https://developer.apple.com/app-store/review/guidelines/#software-requirements)
require public APIs.

On the tested OS, disabling the display makes both UUID conversion directions stop
identifying it. Before disabling, ScreenBaton durably journals its verified runtime display
ID, UUID, original layout, and unique boot/login-session identity.

Recovery refuses to replay that cached ID in another boot/login session, when it is missing,
or when it conflicts with an online display. After enabling, ScreenBaton verifies the
original UUID, arrangement, primary selection, and dimensions. Private-function behavior
remains unguaranteed despite these checks.

Additional safeguards:

- Startup and wake do not equate USB absence with a button press. Automation arms only
  after stable presence in the current awake session.
- Starting while switched away may leave the invisible desktop until a qualified cycle
  occurs; ScreenBaton does not guess.
- The app and recovery command share an operation lock and write-ahead ownership journal.
- Unexpected external display activation pauses automation instead of fighting the user.
- Operation failures trigger bounded recovery and pause, not endless retries.
- After macOS updates, ScreenBaton checks the saved display, USB group, recovery session,
  lid, layout and private symbol availability. If checks fail, select this Mac and choose
  **Diagnostics → Retry macOS validation**. These checks cannot guarantee the private
  functions will work. Verify a physical cycle after updates.
- Exact restoration of individual application windows is not implemented.

If macOS has already restored the selected display in a new session, old ownership is
cleared without replaying the old layout or cached ID. Otherwise the stale recovery
record produces an error rather than a guessed restore.

## Privacy

ScreenBaton has no telemetry, accounts, or network communication between Macs. It does not
use UI scripting or require Accessibility, Screen Recording, Full Disk Access, or
administrator access.

Local configuration and recovery state live in:

```text
~/Library/Application Support/ScreenBaton/
```

Those files can contain display UUIDs, USB serial numbers, and session identifiers.
The `status` command can print them too. Redact diagnostic output before posting it publicly.
Configuration, journals, logs, signing credentials, and build artifacts do not belong in
this repository.

## Validation status

Focused automated tests cover startup/wake arming, transient USB loss, long switched-away
sessions, pause, write-ahead intent, fresh-process-style recovery, foreign sessions,
display-ID collisions, closed-lid refusal, cancelled disconnects, and standalone recovery
pausing automation. Fake hardware tests cannot establish physical compatibility.

In the recorded hardware cycle, the selected USB device disappeared, the shared display
left the desktop, USB returned, the original desktop geometry returned, and the app cleared
ownership. Independent timed rescue was not used.

Observed removal took about three seconds after USB loss. The display reappeared about
five seconds after USB return, with full layout verification and journal cleanup complete
at about ten seconds. These are one-cycle observations, not latency guarantees.

Before relying on it daily, qualify repeated normal and rapid switching, real app
crash/relaunch, sleep/wake, and cable reconnect on each Mac, followed by ordinary-use
observation.

## Uninstall

Use **Pause & restore**, verify the desktop, disable launch-at-login, and choose
**Quit ScreenBaton**. Then remove the app. Retain recovery state until restoration is confirmed.

## License and references

ScreenBaton is available under the [MIT license](LICENSE).

Display control was cross-checked against the MIT-licensed
[display-disconnect](https://github.com/jasyuiop/display-disconnect) and
[displayplacer](https://github.com/jakehilborn/displayplacer) projects.
[Apple's display ID documentation](https://developer.apple.com/documentation/coregraphics/cgdirectdisplayid)
describes IDs as persisting across processes and typically remaining constant until restart;
that is not a reconnect guarantee.
