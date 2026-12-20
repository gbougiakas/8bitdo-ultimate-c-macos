// UltimateC host app: installs (activates) or removes (deactivates) the UltimateC driver
// extension through OSSystemExtensionRequest, which is the only way macOS loads a dext.
//
//   open "/Applications/8BitDo Ultimate C.app"            window: Install / Uninstall and the driver's status
//   "/Applications/8BitDo Ultimate C.app/Contents/MacOS/8BitDo Ultimate C" activate     same, from a terminal
//   "/Applications/8BitDo Ultimate C.app/Contents/MacOS/8BitDo Ultimate C" deactivate

import AppKit
import SystemExtensions

let driverIdentifier: String = {
    // The dext is embedded in Contents/Library/SystemExtensions; take its bundle id from there
    // so the app keeps working whatever bundle-id prefix it was built with.
    let dir = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions")
    let dexts = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    if let dext = dexts.first(where: { $0.pathExtension == "dext" }), let id = Bundle(url: dext)?.bundleIdentifier {
        return id
    }
    return (Bundle.main.bundleIdentifier ?? "app.snolly.UltimateC") + ".Driver"
}()

final class ExtensionManager: NSObject, OSSystemExtensionRequestDelegate {
    var log: (String) -> Void = { print($0) }
    var finished: (Bool) -> Void = { _ in }

    func activate() {
        log("Requesting activation of \(driverIdentifier)…")
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: driverIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func deactivate() {
        log("Requesting deactivation of \(driverIdentifier)…")
        let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: driverIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        log("Replacing installed version \(existing.bundleShortVersion) (\(existing.bundleVersion)) with \(ext.bundleShortVersion) (\(ext.bundleVersion)).")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        log("Waiting for approval: open System Settings › General › Login Items & Extensions › Driver Extensions and turn on 8BitDo Ultimate C.")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed: log("Done.")
        case .willCompleteAfterReboot: log("Done; takes effect after a restart.")
        @unknown default: log("Finished with result \(result.rawValue).")
        }
        finished(true)
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let e = error as NSError
        var text = "Failed: \(e.localizedDescription) (code \(e.code))"
        if e.domain == OSSystemExtensionErrorDomain, let code = OSSystemExtensionError.Code(rawValue: e.code) {
            switch code {
            case .unsupportedParentBundleLocation:
                text += "\nThe app must be in /Applications (or run `systemextensionsctl developer on`)."
            case .codeSignatureInvalid, .validationFailed:
                text += "\nThe app or driver is not signed with the DriverKit entitlements. See README › Signing."
            case .extensionNotFound:
                text += "\nNo driver inside the app bundle (Contents/Library/SystemExtensions)."
            case .requestCanceled, .authorizationRequired:
                text += "\nThe request was cancelled or not approved."
            default: break
            }
        }
        log(text)
        finished(false)
    }
}

// MARK: - command-line mode

let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn") }
if let command = arguments.first {
    let manager = ExtensionManager()
    manager.finished = { ok in exit(ok ? 0 : 1) }
    switch command {
    case "activate", "install": manager.activate()
    case "deactivate", "uninstall": manager.deactivate()
    default:
        print("usage: \"8BitDo Ultimate C\" [activate|deactivate]")
        exit(2)
    }
    // OSSystemExtensionManager needs a running application.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.run()
}

// MARK: - window mode

/// Asks the system whether the driver is installed. Kept apart from ExtensionManager so a status
/// query never looks like the end of an install or uninstall.
final class StatusQuery: NSObject, OSSystemExtensionRequestDelegate {
    private let done: ([OSSystemExtensionProperties]?) -> Void
    private var keepAlive: StatusQuery?

    init(_ done: @escaping ([OSSystemExtensionProperties]?) -> Void) {
        self.done = done
        super.init()
        keepAlive = self
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: driverIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        done(properties); keepAlive = nil
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        done(nil); keepAlive = nil
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {}
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let manager = ExtensionManager()
    var window: NSWindow!
    let installButton = NSButton(title: "Install", target: nil, action: nil)
    let uninstallButton = NSButton(title: "Uninstall", target: nil, action: nil)
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    var busy = false
    var lastError: String?

    static let approvalSteps = """
        To turn the driver on, open System Settings › General › Login Items & Extensions, \
        click ⓘ next to Driver Extensions and switch on 8BitDo Ultimate C.
        """

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "8BitDo Ultimate C"
        buildMenu()

        installButton.target = self
        installButton.action = #selector(install)
        uninstallButton.target = self
        uninstallButton.action = #selector(uninstall)
        for button in [installButton, uninstallButton] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        }
        let buttons = NSStackView(views: [installButton, uninstallButton])
        buttons.spacing = 12

        statusLabel.alignment = .center
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 380

        let stack = NSStackView(views: [buttons, statusLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 20, bottom: 24, right: 20)
        statusLabel.widthAnchor.constraint(equalToConstant: 380).isActive = true
        window.contentView = stack

        manager.log = { print($0) }
        manager.finished = { [weak self] ok in
            guard let self else { return }
            self.busy = false
            self.refresh()
        }
        // The approval happens in System Settings: check again whenever the user comes back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.refresh() }
        show(text: "Checking…", installed: nil)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refresh()
    }

    func refresh() {
        guard !busy else { return }
        _ = StatusQuery { [weak self] properties in self?.update(properties) }
    }

    func update(_ properties: [OSSystemExtensionProperties]?) {
        guard !busy else { return }
        var text: String
        var installed = false
        if let properties {
            let live = properties.filter { !$0.isUninstalling }
            if let ext = live.first(where: { $0.isEnabled }) ?? live.first {
                installed = true
                let version = "version \(ext.bundleShortVersion) (\(ext.bundleVersion))"
                if ext.isAwaitingUserApproval || !ext.isEnabled {
                    text = "Driver installed (\(version)) but not turned on yet.\n\n" + Self.approvalSteps
                } else {
                    text = "Driver installed and turned on (\(version)).\nTurn on the controller and it works in games."
                }
            } else if !properties.isEmpty {
                text = "Driver is being removed. Unplug the receiver or restart the Mac to finish."
            } else {
                text = "Driver not installed. Click Install; macOS will then ask you to turn it on.\n\n" + Self.approvalSteps
            }
        } else {
            text = "Could not read the driver's status. The app must be in the Applications folder."
        }
        if let lastError { text = lastError + "\n\n" + text }
        show(text: text, installed: installed)
    }

    func show(text: String, installed: Bool?) {
        statusLabel.stringValue = text
        installButton.isEnabled = !busy && installed == false
        uninstallButton.isEnabled = !busy && installed == true
        installButton.keyEquivalent = installButton.isEnabled ? "\r" : ""
        uninstallButton.keyEquivalent = uninstallButton.isEnabled ? "\r" : ""
    }

    /// App menu: Install, Uninstall, Quit. The first two follow the buttons (validateMenuItem).
    func buildMenu() {
        let name = "8BitDo Ultimate C"
        let appMenu = NSMenu(title: name)
        appMenu.addItem(withTitle: "Install Driver", action: #selector(install), keyEquivalent: "i").target = self
        appMenu.addItem(withTitle: "Uninstall Driver", action: #selector(uninstall), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(install): return installButton.isEnabled
        case #selector(uninstall): return uninstallButton.isEnabled
        default: return true
        }
    }

    @objc func install() { start("Installing…") { self.manager.activate() } }
    @objc func uninstall() { start("Uninstalling…") { self.manager.deactivate() } }

    private func start(_ text: String, _ action: () -> Void) {
        busy = true
        lastError = nil
        manager.log = { [weak self] line in
            print(line)
            if line.hasPrefix("Failed") { self?.lastError = line }
            if line.hasPrefix("Waiting for approval") { self?.statusLabel.stringValue = Self.approvalSteps }
        }
        show(text: text, installed: nil)
        action()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
