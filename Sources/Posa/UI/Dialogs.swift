import AppKit

/// Small native dialogs. The app the user was in gets the focus back afterwards.
@MainActor
enum Dialogs {
    static func modal<T>(_ body: () -> T) -> T {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        defer {
            let ownWindowOpen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
            if let previous, previous != .current, !ownWindowOpen {
                NSApp.yieldActivation(to: previous)
                previous.activate()
            }
        }
        return body()
    }

    static func showProblem(_ title: String, _ detail: String) {
        modal {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.runModal()
        }
    }

    static func confirm(_ title: String, detail: String, button: String) -> Bool {
        modal {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.addButton(withTitle: button).hasDestructiveAction = true
            alert.addCancelButton()
            return alert.runModal() == .alertFirstButtonReturn
        }
    }

    static func askText(_ title: String, detail: String = "", value: String = "", placeholder: String = "", button: String = "OK") -> String? {
        modal {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.addButton(withTitle: button)
            alert.addCancelButton()
            let field = NSTextField(string: value)
            field.placeholderString = placeholder
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
        }
    }

    static func chooseFolder(_ message: String, button: String) -> URL? {
        modal {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.message = message
            panel.prompt = button
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    static func chooseApplication(_ message: String) -> URL? {
        modal {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.applicationBundle]
            panel.message = message
            panel.prompt = "Choisir"
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    static func askSize(value: Int = 1600) -> Int? {
        guard let text = askText(
            "Redimensionner", detail: "Longueur du plus grand côté, en pixels (de 16 à 20 000).", value: String(value),
            button: "Redimensionner"
        ) else { return nil }
        guard let side = Int(text.trimmingCharacters(in: .whitespaces)), (16...20_000).contains(side) else {
            showProblem("Cette taille ne convient pas", "Écris un nombre entier entre 16 et 20 000.")
            return nil
        }
        return side
    }

    static func askWatchRules(_ folder: WatchedFolder) -> WatchedFolder? {
        modal {
            let alert = NSAlert()
            alert.messageText = "Règles de « \(folder.url.lastPathComponent) »"
            alert.informativeText = "Une étagère s'ouvre seulement pour les fichiers qui suivent ces règles. Laisse vide pour tout accepter."
            alert.addButton(withTitle: "Enregistrer")
            alert.addCancelButton()
            let form = WatchRulesForm(folder)
            alert.accessoryView = form
            return alert.runModal() == .alertFirstButtonReturn ? form.result : nil
        }
    }

    static func askRename(_ urls: [URL]) -> BatchRename? {
        modal {
            let alert = NSAlert()
            alert.messageText = urls.count == 1 ? "Renommer le fichier" : "Renommer \(urls.count) fichiers"
            alert.informativeText = "Les vrais fichiers changent de nom. L'extension est conservée."
            alert.addButton(withTitle: "Renommer")
            alert.addCancelButton()
            let form = BatchRenameForm(urls: urls)
            alert.accessoryView = form
            return alert.runModal() == .alertFirstButtonReturn ? form.rename : nil
        }
    }
}

/// Choice of a rename method, its two fields, and a live preview of the first names.
@MainActor
private final class BatchRenameForm: NSView, NSTextFieldDelegate {
    private let urls: [URL]
    private let method = NSPopUpButton(frame: .zero, pullsDown: false)
    private let first = NSTextField()
    private let second = NSTextField()
    private let preview = NSTextField(labelWithString: "")
    private static let previewCount = 4

    init(urls: [URL]) {
        self.urls = urls
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 176))
        method.addItems(withTitles: ["Remplacer du texte", "Numéroter", "Ajouter avant ou après"])
        method.target = self
        method.action = #selector(methodChanged)
        method.frame = NSRect(x: 0, y: 148, width: 320, height: 26)
        first.frame = NSRect(x: 0, y: 116, width: 154, height: 24)
        second.frame = NSRect(x: 166, y: 116, width: 154, height: 24)
        preview.frame = NSRect(x: 0, y: 0, width: 320, height: 106)
        preview.font = Tokens.Typography.textMeta
        preview.textColor = Tokens.Color.inkSecondary
        preview.maximumNumberOfLines = Self.previewCount + 1
        preview.lineBreakMode = .byTruncatingMiddle
        for field in [first, second] { field.delegate = self }
        for view in [method, first, second, preview] as [NSView] { addSubview(view) }
        methodChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    var rename: BatchRename {
        switch method.indexOfSelectedItem {
        case 0: return .replace(find: first.stringValue, with: second.stringValue)
        case 1: return .number(base: first.stringValue, start: max(0, min(1_000_000, Int(second.stringValue) ?? 1)))
        default: return .affix(prefix: first.stringValue, suffix: second.stringValue)
        }
    }

    @objc private func methodChanged() {
        let hints = [("Texte à chercher", "Remplacer par"), ("Nom commun", "Premier numéro"), ("Avant le nom", "Après le nom")]
        let hint = hints[method.indexOfSelectedItem]
        first.placeholderString = hint.0
        second.placeholderString = hint.1
        first.stringValue = ""
        second.stringValue = method.indexOfSelectedItem == 1 ? "1" : ""
        refreshPreview()
    }

    func controlTextDidChange(_ notification: Notification) { refreshPreview() }

    private func refreshPreview() {
        var lines = zip(urls, rename.newNames(for: urls)).prefix(Self.previewCount).map { "\($0.lastPathComponent)  →  \($1)" }
        if urls.count > Self.previewCount { lines.append("… et \(urls.count - Self.previewCount) de plus") }
        preview.stringValue = lines.joined(separator: "\n")
    }
}

@MainActor
final class WatchRulesForm: NSView {
    private let folder: WatchedFolder
    private let extensions = NSTextField()
    private let name = NSTextField()
    private let size = NSTextField()
    private let excluded = NSTextField()
    private let matching = NSPopUpButton(frame: .zero, pullsDown: false)
    private let subfolders = NSButton(checkboxWithTitle: "Surveiller aussi les sous-dossiers", target: nil, action: nil)
    private let separate = NSButton(checkboxWithTitle: "Une étagère par fichier", target: nil, action: nil)

    init(_ folder: WatchedFolder) {
        self.folder = folder
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
        extensions.stringValue = folder.extensions.joined(separator: ", ")
        extensions.placeholderString = "pdf, jpg, png"
        name.stringValue = folder.nameContains
        name.placeholderString = "facture"
        size.stringValue = folder.minimumMegabytes > 0 ? folder.minimumMegabytes.formatted() : ""
        size.placeholderString = "0"
        excluded.stringValue = folder.nameExcludes
        excluded.placeholderString = "brouillon"
        matching.addItems(withTitles: ["Toutes ces règles", "Au moins une règle"])
        matching.selectItem(at: folder.matchesAny ? 1 : 0)
        subfolders.state = folder.includesSubfolders ? .on : .off
        separate.state = folder.separateShelves ? .on : .off

        for (index, row) in ([("Types de fichiers", extensions), ("Le nom contient", name), ("Taille minimum (Mo)", size), ("Il faut", matching), ("Jamais si le nom contient", excluded)] as [(String, NSControl)]).enumerated() {
            let y = CGFloat(194 - index * 32)
            let label = NSTextField(labelWithString: row.0)
            label.frame = NSRect(x: 0, y: y + 3, width: 164, height: 18)
            row.1.frame = NSRect(x: 168, y: y, width: 152, height: 24)
            row.1.setAccessibilityLabel(row.0)
            addSubview(label)
            addSubview(row.1)
        }
        subfolders.frame = NSRect(x: 0, y: 28, width: 320, height: 20)
        separate.frame = NSRect(x: 0, y: 2, width: 320, height: 20)
        addSubview(subfolders)
        addSubview(separate)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    var result: WatchedFolder {
        var edited = folder
        edited.extensions = WatchedFolder.parseExtensions(extensions.stringValue)
        edited.nameContains = name.stringValue.trimmingCharacters(in: .whitespaces)
        edited.minimumMegabytes = max(0, Double(size.stringValue.replacingOccurrences(of: ",", with: ".")) ?? 0)
        edited.nameExcludes = excluded.stringValue.trimmingCharacters(in: .whitespaces)
        edited.matchesAny = matching.indexOfSelectedItem == 1
        edited.includesSubfolders = subfolders.state == .on
        edited.separateShelves = separate.state == .on
        return edited
    }
}

extension NSAlert {
    /// AppKit only gives Escape to a button named in the language of the Mac: « Annuler » had none on a Mac in English.
    func addCancelButton() {
        addButton(withTitle: "Annuler").keyEquivalent = "\u{1b}"
    }
}
