# Report: UltimateC driver, 2026-12-20

Mac: Apple Silicon, macOS 27.3, Xcode 27.3 with the DriverKit 27.3 SDK.

## Status

| Part | Status |
|---|---|
| Driver extension (`app.snolly.UltimateC.Driver.dext`, version 1.0 (5)) | **installed and running** with Apple Development signing (Route A) |
| Host app (`8BitDo Ultimate C.app`) | **works**: activates the driver, including replacing an older version |
| HID gamepad (`045e:028e`, Xbox 360 identity) | **works**: published on every connect |
| `GCController` recognition | **works**: "Ultimate C 2.4G Wireless Controller", Xbox category, extended gamepad, haptics |
| Buttons, sticks and triggers through `GCController` | **works**: everything the receiver sends (Home and ★ are never sent) |
| Rumble through `GCController` haptics | **works** (felt on the controller) |
| Rumble on connect (0.3 s) | **works**, on each power-on |
| Controller off/on, receiver replug | **works**: all inputs released, driver restarts, GC reconnects |
| System sleep with the controller on | not tested |
| Snolly Polygons | not tested (it is a `GCController` app, so it should work like `uc-probe gc`) |

No SIP, security or system settings were changed, and no git operations were done. The signed
builds, the installs and the activations were done by hand.

## Tested with the driver installed

- **Two install problems** were found and fixed:
  - The dext file must be named `<bundle id>.dext`. Otherwise activation fails with "Extension not found in
    App bundle" (code 4).
  - Apple's development DriverKit profile grants `transport.usb` only as `idVendor "*"`, and the entitlement
    must match it exactly. Otherwise the kernel refuses to launch the driver ("Unsatisfied Entitlements").
    `build.sh --sign` now uses `Driver/UltimateCDriver-Development.entitlements`.
- **Driver crash (version 2):** a SIGBUS in `flushWrites`. A USB buffer created as
  `kIOMemoryDirectionOut` is read-only in the driver, so writing the LED command into it crashed. Both
  buffers are now `kIOMemoryDirectionInOut`.
- **GameController refused the pad (version 3).** `AppleGCHIDUserEventDriver::probe` only accepts
  dext-published devices whose bundle ID starts with `com.apple.`, unless the personality has
  `GCIOMatchVirtual`, and the Xbox 360 personality doesn't. This was found by reading the kext's code in
  the kernel cache. Workaround (version 4): the gamepad's `CFBundleIdentifier` property is stored as data
  instead of a string. Result:
  - the device shows `GameControllerSupport = Yes`, category `xbox`;
  - Apple's `Xbox360GamepadHIDServicePlugin` handles it;
  - `GCController` connects.

  See README › "The bundle-ID check, and the workaround".
- **`uc-probe gc --rumble`, 30 s, through `GCController`:**
  - the 0.5 s haptics pulse was felt;
  - A, B, X, Y, LB, RB, L3, R3, the d-pad in all four directions, Menu (+) and Options (−) all registered;
  - LT and RT covered 0.00–1.00;
  - both sticks covered −1…+1 on both axes.
- **Off/on cycle with version 5.** The log shows:
  - on switch-off: a transfer error, then "releasing all inputs", then Stop;
  - on switch-on: a clean restart, the connect rumble, and the controller back in `GCController`.

  No crash reports after version 2.
- **Upgrades:** after `activate` replaces the driver, the old version stays "terminating for upgrade" while
  it still holds the receiver. Replug the receiver once after each upgrade.

## Tested on the real receiver (user space, no driver)

These are three 30-second runs of `uc-probe raw` while buttons were being pressed.

- **Descriptors:** device `2dc8:3106`, bcdDevice `0x0114`, device class `ff/47/d0`, one configuration with
  one interface `ff/5d/01` (Xbox 360 XInput). It has interrupt-in `0x84` (32 bytes, interval 2) and
  interrupt-out `0x05` (32 bytes, interval 4), plus the XInput class descriptor `0x21`.
- **Not configured by macOS:** the interface does not exist until someone selects configuration 1. Even then
  it is not registered for matching, so user-space tools have to walk the registry to find it. The driver
  handles this with its own `IOUSBHostDevice` matcher (`UltimateCUSBDevice`).
- **Startup step:** the receiver sends **no input reports until it gets the XInput LED command**
  `01 03 06`.
  - Run 1, with the LED command: reports arrived.
  - Run 2, without it: nothing in 30 s while buttons were pressed.
  - Run 3, with it again: reports arrived at once.

  No other 8BitDo-specific step was needed.
- **Reports:** standard 20-byte XInput (`00 14 …`).
  - Verified: A, B, X, Y, LB, RB, Start (+), Back (−), L3, R3, the d-pad including diagonals, LT and RT
    over 0–255, and both sticks over the full range −32768…32767 on both axes.
  - Bytes 14–19 are always `1a 16 30 68 00 10`; they are ignored, as on a real 360 pad.
- **Home/power button:** it never appeared in any report. It is probably used by the controller itself for
  power and pairing. The ★ button sends nothing either.
- **Rumble:** the raw XInput rumble command `00 08 00 60 60 00 00 00` made the controller rumble, as was
  confirmed.
- **GameController today:** `uc-probe gc` without the driver lists only another controller that is already
  connected (a Switch Pro Controller), not the Ultimate C. This confirms that nothing exposes it today.

## Findings that shaped the design

1. **GCController ignores generic HID gamepads.** Whether a HID device becomes a `GCController` depends on
   two lists, read from the files on this Mac:
   - the personalities in `AppleGameControllerPersonality.kext`, which list vendor and product IDs;
   - Apple's downloadable mapping database (`com_apple_MobileAsset_GameController_DB1`), keyed by vendor ID,
     product ID and version.

   `2dc8:3106` is in neither. A gamepad published with the receiver's own IDs would be a plain HID joystick
   that `GCController`-based games don't see. This conclusion comes from the system files; it was not
   confirmed with a live device.
2. **macOS already has a DriverKit Xbox 360 driver** (`/System/Library/DriverExtensions/XboxGamepad.dext`).
   It handles only Microsoft's own `045e:028e`. It publishes the raw XInput report with a fixed 212-byte
   descriptor. Its `setReport` accepts report ID 0 with 8 bytes (rumble) and report ID 1 with 3 bytes (LED)
   and sends them unchanged to the out pipe. The kext's "Xbox 360 Controller" personality then turns that
   device into a GCController.
3. **Chosen approach:** the driver publishes the same device: `045e:028e`, the identical descriptor
   (checked byte for byte), raw reports in, rumble/LED out. The receiver already speaks exactly this
   protocol, so the driver needs no translation. GCController shows it as an Xbox controller with
   Xbox 360 haptics.

## Risks

- **The bundle-ID workaround** depends on how Apple's kext is written today, so a macOS update could break
  it. Symptom: `uc-probe hid` shows reports, but `uc-probe gc` lists no controller, and `ioreg` shows
  `GameControllerSupport = No`.
- **Home and ★** are not sent by the receiver, so no driver can report them.
- **System sleep** with the controller left on was not tested. Read errors release all inputs and retry;
  after 50 errors in a row the driver stops reading until the device comes back.
- **Identity side effect:** apps that read raw HID (SDL and others) see an "Xbox 360 Controller
  045e:028e" and may show Microsoft's name or icon for it.
