import AppKit
import SwiftUI

enum Offscreen {
    static let version = "1.2.0"
    static let accentTop = Color(red: 0.40, green: 0.36, blue: 0.98)
    static let accentBottom = Color(red: 0.13, green: 0.62, blue: 0.95)
    static let accent = LinearGradient(colors: [accentTop, accentBottom], startPoint: .leading, endPoint: .trailing)
}

func startMenuBarApp() -> Never {
    let controller = MenuBarController()
    NSApplication.shared.delegate = controller
    NSApplication.shared.setActivationPolicy(.accessory)
    withExtendedLifetime(controller) { NSApplication.shared.run() }
    exit(0)
}

let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn") }

switch arguments.first {
case nil:
    startMenuBarApp()
case "--render-screenshots":
    Artwork.renderScreenshots(to: arguments.dropFirst().first ?? ".")
case "--render-icon":
    Artwork.renderIcon(to: arguments.dropFirst().first ?? "icon.png", size: 1024)
#if DEBUG
case "--self-test":
    SelfTest.run()
case "--self-test-menu":
    SelfTest.clickMenuBarIcon()
    startMenuBarApp()
#endif
default:
    exit(CLI.run(arguments))
}
