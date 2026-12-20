# 8BitDo Ultimate C: macOS driver for the 8BitDo Ultimate C 2.4G controller

A DriverKit system extension that makes the 8BitDo Ultimate C 2.4G Wireless Controller (USB receiver
`2dc8:3106`) a normal game controller on macOS: in Apple's GameController framework (`GCController`),
in games, and in Snolly Polygons.

| Path | What |
|---|---|
| `Driver/` | The driver extension (`app.snolly.UltimateC.Driver.dext`): USBDriverKit + HIDDriverKit, C++ |
| `HostApp/` | `8BitDo Ultimate C.app`, a minimal app that installs and removes the driver (`OSSystemExtensionRequest`) |
| `Tools/uc-probe/` | `uc-probe`, the test tool: raw USB reports, the driver's HID reports, and `GCController` input |
| `build.sh` | Builds all three into `build/` |
| `project.yml` | XcodeGen spec; `build.sh` generates `UltimateC.xcodeproj` from it |
| `REPORT.md` | What works, what was tested on the real receiver, what wasn't |

## Before you start: you have to build it yourself

**There is no ready-made app to download.** macOS only loads a driver extension that is signed with
Apple's DriverKit entitlements, and those come with an Apple Developer account. An app signed by someone
else's account is tied to their team and their Macs, so macOS refuses to load its driver on yours.

So you build it on your own Mac, with your own account:

- a **paid Apple Developer Program membership** (a free Apple ID can't sign DriverKit drivers);
- Xcode 27 with the DriverKit SDK, and XcodeGen (`brew install xcodegen`);
- your own **bundle ID prefix**, because `app.snolly.UltimateC` is already registered to another team.

In short:

```bash
BUNDLE_ID_PREFIX=com.<yourname>.UltimateC DEVELOPMENT_TEAM=<your team ID> ./build.sh --sign
ditto "build/8BitDo Ultimate C.app" "/Applications/8BitDo Ultimate C.app"
open "/Applications/8BitDo Ultimate C.app"
```

Then click **Install** and switch the driver on in System Settings. The app tells you where. The details
are in *Signing › Route A* below.

## How it works

The receiver is a vendor-class USB device (`bDeviceClass 0xFF`) with one interface, class `ff/5d/01`: the
wired Xbox 360 ("XInput") protocol. Interrupt-in endpoint `0x84` delivers 20-byte reports and interrupt-out
`0x05` takes commands. macOS has no driver for it, so nothing happens when it is plugged in.

The driver has two parts, as Apple's own Xbox driver does:

1. **`UltimateCUSBDevice`** matches the receiver (`IOUSBHostDevice 2dc8:3106`) and selects configuration 1.
   macOS never configures vendor-class devices itself, so without this step the interface doesn't exist.
2. **`UltimateCGamepad`** (`IOUserHIDDevice`) matches interface 0 and does the following:
   - sends the XInput LED command `01 03 06` (player 1). **The receiver sends no reports until it gets
     this command.** This is the only startup step it needs; it was tested on the real receiver.
   - reads the interrupt-in reports and passes every 20-byte input report (`00 14 …`) unchanged to the HID
     stack as a gamepad;
   - turns HID output reports into XInput commands: rumble (`00 08 00 <left> <right> 00 00 00`) and LED
     (`01 03 <pattern>`);
   - rumbles both motors briefly (0.3 s) each time the controller connects to the receiver;
   - sends an all-released report whenever input stops: on disconnect, a transfer error or driver stop.
     This means no button or stick can stay stuck.

When the controller goes to sleep or is switched off, the receiver re-enumerates as a different device
(`2dc8:3016 "IDLE"`), and the same happens when the receiver is unplugged. In both cases the driver stops,
first releasing all inputs, and the gamepad disappears (`GCControllerDidDisconnect`). When the controller
wakes up or the receiver is plugged back in, the driver starts again from step 1.

### Why the gamepad presents itself as an Xbox 360 controller

**`GCController` does not pick up a generic HID gamepad.** On macOS 27.3, a HID device only becomes a
`GCController` in one of these cases:

- one of the personalities in `/System/Library/Extensions/AppleGameControllerPersonality.kext` matches it.
  These are fixed lists of vendor and product IDs: Xbox, DualShock/DualSense, Switch, Luna, Steam;
- it is listed in Apple's downloadable controller database
  (`/System/Library/AssetsV2/com_apple_MobileAsset_GameController_DB1`, "Custom" and "SDL" mappings, keyed by
  vendor ID, product ID and version). Several 8BitDo pads are in it, but `2dc8:3106` is not;
- it is an MFi controller.

A gamepad published with the receiver's own IDs would match none of these, so macOS would see a HID
joystick but games using `GCController` would not.

The driver therefore presents the gamepad exactly as Apple's own `XboxGamepad.dext`
(`/System/Library/DriverExtensions`) presents a wired Xbox 360 controller:

- vendor `0x045e`, product `0x028e`, which matches the "Xbox 360 Controller" personality (category `xbox`);
- the same 212-byte HID report descriptor, checked byte for byte against Apple's;
- the raw 20-byte XInput report as the input report, which is what Apple's driver sends;
- output reports in the format Apple's driver accepts: report ID 0 with 8 bytes for rumble, report ID 1
  with 3 bytes for the LED. These were read from its `setReport`. `GCController`'s Xbox 360 haptics then
  drive the rumble motors.

The 8BitDo receiver speaks exactly this protocol, so no translation is needed. In the framework the
controller shows up as an Xbox controller: A/B/X/Y, Xbox button glyphs, haptics.

### The bundle-ID check, and the workaround

Matching the right IDs is not enough on its own. `AppleGCHIDUserEventDriver::probe` (in
`AppleGameControllerPersonality.kext`, macOS 27.3) rejects a HID device published by a driver extension
when both of these hold:

- the device's `IOUserClass` and `CFBundleIdentifier` properties are strings;
- the bundle ID does not start with `com.apple.`.

The only way around this check is the personality's `GCIOMatchVirtual` flag. Newer Xbox, PlayStation and
Switch Pro personalities have it; the Xbox 360 personality doesn't. Without a workaround the pad shows up
as `GameControllerSupport = No` and never reaches `GCController`; this was observed with version 3.

So `newDeviceDescription` stores the gamepad's `CFBundleIdentifier` again as **data**: the same bytes,
but not a string. The description's keys become properties of the HID device, so the check is skipped.
`ioreg` then shows `"CFBundleIdentifier" = <"app.snolly.UltimateC.Driver">`.

This depends on how Apple's kext is written today, so a macOS update could break it. If the controller
disappears from `GCController` after an update while `uc-probe hid` still shows reports, check this first.

## Building

Requirements: Xcode 27 with the DriverKit SDK, and XcodeGen (`brew install xcodegen`).

```bash
./build.sh
```

That gives an unsigned build, which only checks that everything compiles. It produces `build/8BitDo Ultimate C.app`
(the driver is inside, in `Contents/Library/SystemExtensions/app.snolly.UltimateC.Driver.dext`) and `build/uc-probe`.
Compiling runs through `../snolly-apple-switch/Tools/machine-lock.py build` when that repository is next to
this one.

App name and icon: the app is called **8BitDo Ultimate C**. Its icon (`HostApp/AppIcon.icns`) is a
front view of the controller, drawn by `Tools/make-icon.swift` from shapes traced off a product photo, in
the colours sampled from it: lavender shell `#C8C0DE` and purple d-pad, sticks and buttons `#7F6CA2`.
To change the colours, set `ICON_COLOR=<hex>` / `ICON_ACCENT=<hex>`.

Bundle IDs: the app is `app.snolly.UltimateC` and the driver is `app.snolly.UltimateC.Driver`. To change
them, set `BUNDLE_ID_PREFIX=<your prefix>` before running `build.sh`.

## Signing

A driver extension loads only when it is signed with these entitlements:

| Entitlement | Who | Why |
|---|---|---|
| `com.apple.developer.driverkit` | driver | it is a DriverKit driver |
| `com.apple.developer.driverkit.transport.usb` (`idVendor` 11720 = `0x2dc8`) | driver | it talks to the 8BitDo receiver |
| `com.apple.developer.driverkit.family.hid.device` | driver | it publishes a HID device (`IOUserHIDDevice`) |
| `com.apple.developer.system-extension.install` | app | it may install a system extension |

`Driver/UltimateCDriver.entitlements` names the 8BitDo vendor ID, which needs a distribution profile
that Apple grants per vendor ID. Apple's **development** profiles grant the USB entitlement only as
`idVendor = "*"`, and the signature must match the profile exactly. Otherwise the kernel refuses to start
the driver with `Unsatisfied Entitlements: com.apple.developer.driverkit.transport.usb`. So `build.sh --sign`
signs the driver with `Driver/UltimateCDriver-Development.entitlements` (`idVendor "*"`). The driver still
attaches only to `2dc8:3106`, because that is all its matching rules (IOKitPersonalities) ask for.

`com.apple.developer.driverkit.family.hid.eventservice` is **not** needed. The driver publishes a HID
device, and macOS's own HID event driver turns it into events.

These are restricted entitlements, which only work together with a provisioning profile. macOS kills a
binary that has them without a profile. This was checked here: the ad-hoc signed `UltimateC` app was killed
at launch (exit 137).

### Route A (recommended): Apple Development signing, no SIP change

1. In Xcode › Settings › Accounts, sign in with the Apple ID of your developer team. Note the **team ID**
   (10 characters; Xcode shows it, and the developer portal shows it under Membership).
2. Build signed, with your own bundle ID prefix (any reverse-DNS name you own or make up; it must not
   already be registered to another team):
   ```bash
   BUNDLE_ID_PREFIX=com.<yourname>.UltimateC DEVELOPMENT_TEAM=<team ID> ./build.sh --sign
   ```
   `-allowProvisioningUpdates` lets Xcode register `<prefix>` and `<prefix>.Driver`
   in your developer account, add the DriverKit capabilities, and create development profiles for this Mac.
   This changes your developer account.
   DriverKit development entitlements are normally available to every team. If Xcode reports that a
   DriverKit capability is not available for your team, request it at
   <https://developer.apple.com/contact/request/system-extension/> and build again once Apple grants it.
3. Install the app in /Applications. System extensions can only be activated from there:
   ```bash
   ditto "build/8BitDo Ultimate C.app" "/Applications/8BitDo Ultimate C.app"
   ```
4. Activate the driver:
   ```bash
   open "/Applications/8BitDo Ultimate C.app"
   ```
   Click **Install** (or choose *Install Driver* in the app's menu). Or, from a terminal: `"/Applications/8BitDo Ultimate C.app/Contents/MacOS/8BitDo Ultimate C" activate`.
5. Approve it in System Settings › General › Login Items & Extensions › **Driver Extensions**: turn on
   *8BitDo Ultimate C*. You may need to enter your password.
6. Switch the controller on, or unplug and replug the receiver. Then check it (see *Testing*).

### Route B (fallback, only if Route A is not possible): SIP off, ad-hoc signed

This lowers the Mac's security considerably, so use it only for a test and undo it afterwards. All of these
are commands you run yourself. The first two must be run from macOS Recovery: hold the power button at
startup, then Options › Utilities › Terminal.

```bash
csrutil disable
```

```bash
nvram boot-args="amfi_get_out_of_my_way=1"
```

Restart into macOS, then:

```bash
systemextensionsctl developer on
```

```bash
./build.sh --adhoc
```

```bash
"build/8BitDo Ultimate C.app/Contents/MacOS/8BitDo Ultimate C" activate
```

With developer mode on, the app may run outside /Applications. To undo everything, deactivate the driver
first (see *Uninstalling*), then run:

```bash
systemextensionsctl developer off
```

Then, in Recovery:

```bash
nvram -d boot-args
```

```bash
csrutil enable
```

## Testing

`uc-probe` only reads. It sends no keystrokes or clicks.

```bash
build/uc-probe all
```

This prints the driver's HID reports (hex plus a decoded line) and the `GCController` input side by side.
Press buttons and move the sticks: each press should produce a `HID` line and a `GC` line. Ctrl-C stops it.

Other modes:

```bash
build/uc-probe gc --rumble
```

lists GameController devices and plays a 0.5 s rumble through `GCController` haptics.

```bash
build/uc-probe hid
```

shows only the driver's HID reports.

```bash
build/uc-probe raw --rumble
```

talks to the receiver directly, **without the driver**: descriptors, LED command, raw reports, a rumble
pulse. Use it while the driver is *not* installed; once the driver is active it owns the device.
`--no-led` leaves out the LED command; the receiver then stays silent. Every mode takes `--seconds N`.

The terminal may need Input Monitoring permission for the `hid` mode (System Settings › Privacy & Security ›
Input Monitoring).

Other checks:

```bash
systemextensionsctl list
```

Lists installed extensions; UltimateC should show `[activated enabled]`.

```bash
ioreg -l -w0 -r -c AppleUserHIDDevice | grep -E '"(Product|VendorID|ProductID|UltimateCDriver)"'
```

Shows the HID device the driver published.

```bash
log stream --predicate 'eventMessage CONTAINS "UltimateC:"'
```

Shows the driver's log: SetConfiguration, pipes, release-all events, ignored output reports.

## Uninstalling

Click **Uninstall driver** in the app, or run:

```bash
"/Applications/8BitDo Ultimate C.app/Contents/MacOS/8BitDo Ultimate C" deactivate
```

Then delete `/Applications/8BitDo Ultimate C.app`.

## Button mapping

| Ultimate C | XInput / GCController |
|---|---|
| A B X Y | A B X Y (bit positions as on an Xbox pad) |
| LB RB, LT RT | leftShoulder rightShoulder, leftTrigger rightTrigger (0–255 → 0…1) |
| + / − | Start → `buttonMenu`, Back → `buttonOptions` |
| Sticks, stick clicks | leftThumbstick rightThumbstick (int16), L3 R3 |
| D-pad | dpad (diagonals supported) |
| Home (power button) | not seen in any report so far; probably reserved for power and pairing |
| ★ (star) | handled inside the controller (turbo/function); sends nothing |
