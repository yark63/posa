import AppKit

/// Menu item that runs a closure.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(
        _ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
        isOn: Bool = false, isEnabled: Bool = true, handler: @escaping @MainActor () -> Void
    ) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        state = isOn ? .on : .off
        self.isEnabled = isEnabled
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    @objc private func run() { handler() }
}

/// Submenu filled only when the user opens it.
@MainActor
final class LazyMenu: NSMenu, NSMenuDelegate {
    private let build: @MainActor () -> [NSMenuItem]

    init(_ build: @escaping @MainActor () -> [NSMenuItem]) {
        self.build = build
        super.init(title: "")
        autoenablesItems = false
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        build().forEach(addItem)
    }
}

extension NSMenuItem {
    @MainActor
    static func submenu(_ title: String, symbol: String? = nil, items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return submenu(title, symbol: symbol, menu: menu)
    }

    @MainActor
    static func submenu(_ title: String, symbol: String? = nil, menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    @MainActor
    static func note(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
