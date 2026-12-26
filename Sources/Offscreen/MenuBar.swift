import AppKit
import Combine
import SwiftUI

/// The menu bar icon and the panel that opens under it.
final class MenuBarController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = DisplayStore()
    let popover = NSPopover()
    private(set) var item: NSStatusItem!
    private var closedAt = Date.distantPast
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.setAccessibilityLabel("Offscreen")

        let host = NSHostingController(rootView: MenuView(store: store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self

        store.$displays
            .map { $0.contains { !$0.isEnabled } }
            .removeDuplicates()
            .sink { [weak self] anyOff in
                let name = anyOff ? "rectangle.on.rectangle.slash" : "display.2"
                let image = NSImage(systemSymbolName: name, accessibilityDescription: "Offscreen")
                image?.isTemplate = true
                self?.item.button?.image = image
            }
            .store(in: &cancellables)

        // Changing the resolution can close the panel, so bring it back
        // while the "Keep" question is waiting.
        store.$trial
            .map { $0 != nil }
            .removeDuplicates()
            .filter { $0 }
            .delay(for: .seconds(1.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.store.trial != nil, !self.popover.isShown else { return }
                self.showPanel()
            }
            .store(in: &cancellables)
    }

    @objc func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
        } else if Date().timeIntervalSince(closedAt) > 0.2 {
            // The same click may have just closed it.
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = item.button else { return }
        store.reload()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) { closedAt = Date() }
}
