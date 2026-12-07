import Foundation
import UIKit
import UniformTypeIdentifiers
import Display
import TelegramPresentationData
import LegacyUI
import TelegramCore

private class DocumentPickerViewController: UIDocumentPickerViewController {
    var forceDarkTheme = false
    var retainedDelegate: AnyObject?
    var didDisappear: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()

        if #available(iOS 13.0, *), self.forceDarkTheme {
            self.overrideUserInterfaceStyle = .dark
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        self.didDisappear?()
    }
}

private final class DocumentPickerHostView: UIView {
    var passesTouchesThrough: (() -> Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        if result === self, let passesTouchesThrough = self.passesTouchesThrough, passesTouchesThrough() {
            return nil
        }
        return result
    }
}

private final class DocumentPickerHostViewController: UIViewController {
    let hostView = DocumentPickerHostView()

    override func loadView() {
        self.view = self.hostView
    }
}

private func cleanupPickedDocuments() {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appendingPathComponent("AyuPickedDocuments", isDirectory: true)
    guard let items = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
        return
    }
    let limit = Date().addingTimeInterval(-3600.0)
    for item in items {
        let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
        if modified < limit {
            try? fileManager.removeItem(at: item)
        }
    }
}

private func copyPickedDocumentToTemp(_ url: URL) -> URL {
    cleanupPickedDocuments()
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
        if accessed {
            url.stopAccessingSecurityScopedResource()
        }
    }
    let fileManager = FileManager.default
    let tempBase = fileManager.temporaryDirectory.appendingPathComponent("AyuPickedDocuments", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
    let fileName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
    let destination = tempBase.appendingPathComponent(fileName)
    do {
        try fileManager.createDirectory(at: tempBase, withIntermediateDirectories: true, attributes: nil)
        var coordinatedError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatedError) { coordinatedURL in
            do {
                try fileManager.copyItem(at: coordinatedURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if coordinatedError == nil && copyError == nil && fileManager.fileExists(atPath: destination.path) {
            return destination
        }
        if !fileManager.fileExists(atPath: destination.path) {
            try fileManager.copyItem(at: url, to: destination)
            if fileManager.fileExists(atPath: destination.path) {
                return destination
            }
        }
    } catch {
        return url
    }
    return url
}

private final class LegacyICloudFileController: LegacyController, UIDocumentPickerDelegate {
    let completion: ([URL]) -> Void
    private let shouldCopyPickedURLs: Bool
    private let pickerPresentation = DocumentPickerPresentation()
    private var sceneActivationObserver: NSObjectProtocol?

    init(presentation: LegacyControllerPresentation, theme: PresentationTheme?, shouldCopyPickedURLs: Bool, completion: @escaping ([URL]) -> Void) {
        self.shouldCopyPickedURLs = shouldCopyPickedURLs
        self.completion = completion

        super.init(presentation: presentation, theme: theme)

        self.hasSparseContainerView = true
    }

    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let sceneActivationObserver = self.sceneActivationObserver {
            NotificationCenter.default.removeObserver(sceneActivationObserver)
        }
    }

    func bindHost(_ hostController: DocumentPickerHostViewController) {
        hostController.hostView.passesTouchesThrough = { [weak self] in
            guard let self, self.pickerPresentation.isLost else {
                return false
            }
            DispatchQueue.main.async { [weak self] in
                self?.cancelIfPickerLost(reason: "touch")
            }
            return true
        }
        self.bind(controller: hostController)
    }

    func pickerPresentationRequested(_ picker: UIViewController) {
        self.pickerPresentation.presentationRequested(picker: picker)

        DispatchQueue.main.asyncAfter(deadline: .now() + DocumentPickerPresentation.presentationDelayLimit + 0.1, execute: { [weak self] in
            self?.cancelIfPickerLost(reason: "presentation limit")
        })
        if self.sceneActivationObserver == nil {
            self.sceneActivationObserver = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main, using: { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: { [weak self] in
                    self?.cancelIfPickerLost(reason: "scene activation")
                })
            })
        }
    }

    func pickerDidDisappear() {
        self.pickerPresentation.pickerDidDisappear()
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.0, execute: { [weak self] in
            guard let self, !self.pickerPresentation.isFinished else {
                return
            }
            self.finish(urls: [])
        })
    }

    private func cancelIfPickerLost(reason: String) {
        if self.pickerPresentation.isLost {
            Logger.shared.log("LegacyICloudFilePicker", "the document picker is gone without a result, cancelling (\(reason))")
            self.finish(urls: [])
        }
    }

    private var deliveredURLs = false

    private func finish(urls: [URL]) {
        let first = self.pickerPresentation.finish()
        if !first && (urls.isEmpty || self.deliveredURLs) {
            return
        }
        if !first {
            Logger.shared.log("LegacyICloudFilePicker", "late pick of \(urls.count) file(s) after the picker was given up, delivering")
        }
        if !urls.isEmpty {
            self.deliveredURLs = true
        }
        let resolvedURLs: [URL]
        if self.shouldCopyPickedURLs && !urls.isEmpty {
            resolvedURLs = urls.map(copyPickedDocumentToTemp)
        } else {
            resolvedURLs = urls
        }
        self.completion(resolvedURLs)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        self.finish(urls: [])
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        self.finish(urls: urls)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
        self.finish(urls: [url])
    }
}

public enum LegacyICloudFilePickerMode {
    case `default`
    case `import`
    case `export`

    var asCopy: Bool {
        switch self {
        case .default, .import, .export:
            return true
        }
    }
}

public func legacyICloudFilePicker(theme: PresentationTheme, mode: LegacyICloudFilePickerMode = .default, hasMultiselection: Bool = false, url: URL? = nil, documentTypes: [String] = ["public.item"], forceDarkTheme: Bool = false, dismissed: @escaping () -> Void = {}, completion: @escaping ([URL]) -> Void) -> ViewController {
    var dismissImpl: (() -> Void)?
    let isExport: Bool
    if case .export = mode {
        isExport = true
    } else {
        isExport = false
    }
    let legacyController = LegacyICloudFileController(presentation: .modal(animateIn: true), theme: theme, shouldCopyPickedURLs: !isExport, completion: { urls in
        dismissImpl?()
        completion(urls)
    })
    legacyController.statusBar.statusBarStyle = .Black

    let controller: DocumentPickerViewController
    if case .export = mode, let url {
        controller = DocumentPickerViewController(forExporting: [url], asCopy: true)
    } else {
        let contentTypes = documentTypes.map { UTType($0) ?? UTType(importedAs: $0) }
        controller = DocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: mode.asCopy)
    }
    controller.forceDarkTheme = forceDarkTheme || theme.overallDarkAppearance
    controller.didDisappear = { [weak legacyController] in
        legacyController?.pickerDidDisappear()
    }
    controller.delegate = legacyController
    controller.retainedDelegate = legacyController
    if #available(iOSApplicationExtension 11.0, iOS 11.0, *), hasMultiselection {
        controller.allowsMultipleSelection = true
    }

    legacyController.presentationCompleted = { [weak legacyController] in
        if let legacyController = legacyController {
            if let window = legacyController.view.window {
                controller.popoverPresentationController?.sourceView = window
                controller.popoverPresentationController?.sourceRect = CGRect(origin: CGPoint(x: window.bounds.width / 2.0, y: window.bounds.size.height - 1.0), size: CGSize(width: 1.0, height: 1.0))
                window.rootViewController?.present(controller, animated: true)
                legacyController.presentationCompleted = nil
                legacyController.pickerPresentationRequested(controller)
            }
        }
    }

    dismissImpl = { [weak legacyController] in
        if let legacyController = legacyController {
            legacyController.dismiss()
        }
        dismissed()
    }
    legacyController.bindHost(DocumentPickerHostViewController())
    return legacyController
}
