#!/bin/bash
# New Terminal Here: a Finder Sync extension for macOS Tahoe.
#   Install:   bash install-new-terminal-here.sh
#   Uninstall: bash install-new-terminal-here.sh uninstall
set -euo pipefail

APP="$HOME/Applications/NewTerminalHere.app"
APPEX="$APP/Contents/PlugIns/FinderExt.appex"
ID="com.local.NewTerminalHere"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ "${1:-}" = "uninstall" ]; then
  pluginkit -e ignore -i "$ID.FinderExt" || true
  pluginkit -r "$APPEX" || true
  "$LSREG" -u "$APP" || true
  rm -rf "$APP"
  killall Finder || true
  echo "Removed."
  exit 0
fi

[ "$(id -u)" -ne 0 ] || { echo "Do not run this with sudo."; exit 1; }
xcrun --find swiftc >/dev/null 2>&1 || { echo "Run 'xcode-select --install' first."; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ---------- Host app: receives the request and opens Terminal ----------
cat > "$WORK/app.swift" <<'SWIFT'
import Cocoa
import FinderSync

final class AppDelegate: NSObject, NSApplicationDelegate {
    var handledURL = false

    func application(_ application: NSApplication, open urls: [URL]) {
        handledURL = true
        for url in urls {
            var isDir: ObjCBool = false
            // Only ever open real directories: Terminal would RUN some kinds of files.
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = parts.queryItems?.first(where: { $0.name == "path" })?.value,
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
                  isDir.boolValue,
                  let terminal = NSWorkspace.shared.urlForApplication(
                      withBundleIdentifier: "com.apple.Terminal")
            else { NSApp.terminate(nil); return }

            NSWorkspace.shared.open([URL(fileURLWithPath: path, isDirectory: true)],
                                    withApplicationAt: terminal,
                                    configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }

    // Launched by hand: offer to open the extension settings.
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if self.handledURL { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "New Terminal Here"
            alert.informativeText = "Make sure the Finder extension is turned on."
            alert.addButton(withTitle: "Open Extension Settings")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn {
                FIFinderSyncController.showExtensionManagementInterface()
            }
            NSApp.terminate(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
SWIFT

# ---------- Finder extension: adds the menu item ----------
cat > "$WORK/ext.swift" <<'SWIFT'
import Cocoa
import FinderSync

@objc(FinderSync)
class FinderSync: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let menu = NSMenu(title: "")
        let item = menu.addItem(withTitle: "New Terminal at this location",
                                action: #selector(openTerminal(_:)), keyEquivalent: "")
        item.tag = Int(menuKind.rawValue)  // remember where the click happened
        item.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        return menu
    }

    @objc func openTerminal(_ sender: AnyObject?) {
        let controller = FIFinderSyncController.default()
        // Right-click on an item uses that item; blank space uses the window's folder.
        var folder = controller.targetedURL()
        let kind = (sender as? NSMenuItem)?.tag
        if kind == Int(FIMenuKind.contextualMenuForItems.rawValue),
           let first = controller.selectedItemURLs()?.first {
            folder = first.hasDirectoryPath ? first : first.deletingLastPathComponent()
        }
        guard let path = folder?.path else { return }

        var parts = URLComponents()
        parts.scheme = "newterminalhere"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "path", value: path)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}
SWIFT

# ---------- Property lists and sandbox entitlement ----------
plist() {  # $1=file  $2=executable  $3=bundle id  $4=package type  $5=extra keys
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleName</key><string>$2</string>
  <key>CFBundleDisplayName</key><string>New Terminal Here</string>
  <key>CFBundlePackageType</key><string>$4</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  $5
</dict></plist>
PLIST
}

cat > "$WORK/ext.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
PLIST

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"

plist "$APP/Contents/Info.plist" NewTerminalHere "$ID" APPL \
  "<key>CFBundleURLTypes</key><array><dict>
     <key>CFBundleURLName</key><string>$ID</string>
     <key>CFBundleURLSchemes</key><array><string>newterminalhere</string></array>
   </dict></array>"

plist "$APPEX/Contents/Info.plist" FinderExt "$ID.FinderExt" 'XPC!' \
  "<key>NSExtension</key><dict>
     <key>NSExtensionPointIdentifier</key><string>com.apple.FinderSync</string>
     <key>NSExtensionPrincipalClass</key><string>FinderSync</string>
   </dict>"

echo "Compiling..."
TARGET="$(uname -m)-apple-macos13.0"
xcrun swiftc -O -target "$TARGET" "$WORK/app.swift" -o "$APP/Contents/MacOS/NewTerminalHere"
xcrun swiftc -O -target "$TARGET" -parse-as-library -application-extension \
  -module-name FinderExt "$WORK/ext.swift" \
  -Xlinker -e -Xlinker _NSExtensionMain -o "$APPEX/Contents/MacOS/FinderExt"

echo "Signing (ad hoc, local use only)..."
codesign --force --sign - --entitlements "$WORK/ext.entitlements" "$APPEX"
codesign --force --sign - "$APP"

echo "Registering..."
"$LSREG" -f "$APP"
pluginkit -a "$APPEX"
pluginkit -e use -i "$ID.FinderExt"
killall Finder || true

echo "Done. Right-click inside a Finder window to try it."
