import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import UndoUI
import SGSimpleSettings
import SGStrings
import AyuGramProfileExtras

private func ayuDesignerElementTitle(_ element: String, locale: String) -> String {
    return i18n("Ayu.Designer.Element." + element, locale)
}

private final class AyuProfileDesignerPanel: UIView {
    private let locale: String
    private let accent: UIColor
    private let blur: UIVisualEffectView
    private let titleLabel = UILabel()
    private let hideButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    private let opacityIcon = UIImageView()
    private let opacitySlider = UISlider()
    private let resetAllButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var observer: NSObjectProtocol?
    private var finished = false
    private var lastRefreshState: (selected: String?, hidden: Bool, alpha: Float, hasDraft: Bool)?

    var cancel: (() -> Void)?
    var save: (() -> Void)?

    init(locale: String, theme: PresentationTheme) {
        self.locale = locale
        self.accent = theme.list.itemAccentColor
        self.blur = UIVisualEffectView(effect: UIBlurEffect(style: theme.overallDarkAppearance ? .systemThickMaterialDark : .systemThickMaterialLight))
        super.init(frame: CGRect())

        self.blur.layer.cornerRadius = 24.0
        self.blur.layer.cornerCurve = .continuous
        self.blur.clipsToBounds = true
        self.addSubview(self.blur)
        self.layer.shadowColor = UIColor.black.cgColor
        self.layer.shadowOpacity = 0.3
        self.layer.shadowRadius = 18.0
        self.layer.shadowOffset = CGSize(width: 0.0, height: 6.0)

        let primary = theme.list.itemPrimaryTextColor
        self.titleLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .semibold)
        self.titleLabel.textColor = primary

        for (button, symbol) in [(self.hideButton, "eye.slash"), (self.resetButton, "arrow.counterclockwise")] {
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
            button.tintColor = self.accent
        }
        self.hideButton.addTarget(self, action: #selector(self.hidePressed), for: .touchUpInside)
        self.resetButton.addTarget(self, action: #selector(self.resetPressed), for: .touchUpInside)

        self.opacityIcon.image = UIImage(systemName: "circle.lefthalf.filled", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15.0, weight: .medium))
        self.opacityIcon.tintColor = theme.list.itemSecondaryTextColor
        self.opacityIcon.contentMode = .center
        self.opacitySlider.minimumValue = 0.05
        self.opacitySlider.maximumValue = 1.0
        self.opacitySlider.minimumTrackTintColor = self.accent
        self.opacitySlider.addTarget(self, action: #selector(self.opacityChanged), for: .valueChanged)

        self.resetAllButton.setTitle(i18n("Ayu.Designer.ResetAll", locale), for: .normal)
        self.resetAllButton.tintColor = theme.list.itemDestructiveColor
        self.resetAllButton.titleLabel?.font = UIFont.systemFont(ofSize: 15.0, weight: .medium)
        self.resetAllButton.addTarget(self, action: #selector(self.resetAllPressed), for: .touchUpInside)

        self.cancelButton.setTitle(i18n("Ayu.Designer.Cancel", locale), for: .normal)
        self.cancelButton.tintColor = primary
        self.cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 16.0, weight: .medium)
        self.cancelButton.addTarget(self, action: #selector(self.cancelPressed), for: .touchUpInside)

        self.saveButton.setTitle(i18n("Ayu.Designer.Save", locale), for: .normal)
        self.saveButton.setTitleColor(.white, for: .normal)
        self.saveButton.backgroundColor = self.accent
        self.saveButton.titleLabel?.font = UIFont.systemFont(ofSize: 16.0, weight: .semibold)
        self.saveButton.layer.cornerRadius = 14.0
        self.saveButton.layer.cornerCurve = .continuous
        self.saveButton.addTarget(self, action: #selector(self.savePressed), for: .touchUpInside)
        self.spinner.color = .white
        self.spinner.hidesWhenStopped = true
        self.saveButton.addSubview(self.spinner)

        for view in [self.titleLabel, self.hideButton, self.resetButton, self.opacityIcon, self.opacitySlider, self.resetAllButton, self.cancelButton, self.saveButton] as [UIView] {
            self.blur.contentView.addSubview(view)
        }

        self.observer = NotificationCenter.default.addObserver(forName: AyuGramProfileDesigner.didChange, object: nil, queue: .main, using: { [weak self] _ in
            self?.refresh()
        })
        self.refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func markFinished() {
        self.finished = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window == nil && !self.finished {
            self.finished = true
            AyuGramProfileDesigner.shared.end()
        }
    }

    func setBusy(_ busy: Bool) {
        self.saveButton.isEnabled = !busy
        self.cancelButton.isEnabled = !busy
        self.saveButton.setTitle(busy ? "" : i18n("Ayu.Designer.Save", self.locale), for: .normal)
        if busy {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
    }

    private func refresh() {
        let designer = AyuGramProfileDesigner.shared
        let selected = designer.selected
        let item = selected.map { designer.item($0) }
        let hidden = item?.hidden ?? false
        let alpha = Float(item?.alpha ?? 1.0)
        let hasDraft = !designer.draft.isEmpty
        if let last = self.lastRefreshState, last.selected == selected && last.hidden == hidden && abs(last.alpha - alpha) < 0.001 && last.hasDraft == hasDraft {
            return
        }
        self.lastRefreshState = (selected, hidden, alpha, hasDraft)
        if let selected {
            self.titleLabel.text = ayuDesignerElementTitle(selected, locale: self.locale)
            self.hideButton.isEnabled = true
            self.resetButton.isEnabled = true
            self.opacitySlider.isEnabled = !hidden
            if !self.opacitySlider.isTracking {
                self.opacitySlider.value = alpha
            }
            self.hideButton.setImage(UIImage(systemName: hidden ? "eye" : "eye.slash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
        } else {
            self.titleLabel.text = i18n("Ayu.Designer.Hint", self.locale)
            self.hideButton.isEnabled = false
            self.resetButton.isEnabled = false
            self.opacitySlider.isEnabled = false
            self.opacitySlider.value = 1.0
        }
        self.resetAllButton.isEnabled = hasDraft
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = self.bounds
        self.blur.frame = bounds
        self.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 24.0).cgPath
        let inset: CGFloat = 16.0
        let width = bounds.width - inset * 2.0
        self.titleLabel.frame = CGRect(x: inset, y: 14.0, width: width - 88.0, height: 22.0)
        self.resetButton.frame = CGRect(x: bounds.width - inset - 36.0, y: 7.0, width: 36.0, height: 36.0)
        self.hideButton.frame = CGRect(x: bounds.width - inset - 80.0, y: 7.0, width: 36.0, height: 36.0)
        self.opacityIcon.frame = CGRect(x: inset, y: 48.0, width: 22.0, height: 30.0)
        self.opacitySlider.frame = CGRect(x: inset + 30.0, y: 48.0, width: width - 30.0, height: 30.0)
        self.resetAllButton.frame = CGRect(x: inset, y: 92.0, width: 110.0, height: 44.0)
        self.resetAllButton.contentHorizontalAlignment = .leading
        self.saveButton.frame = CGRect(x: bounds.width - inset - 128.0, y: 92.0, width: 128.0, height: 44.0)
        self.cancelButton.frame = CGRect(x: self.saveButton.frame.minX - 96.0, y: 92.0, width: 88.0, height: 44.0)
        self.spinner.center = CGPoint(x: self.saveButton.bounds.midX, y: self.saveButton.bounds.midY)
    }

    @objc private func hidePressed() {
        let designer = AyuGramProfileDesigner.shared
        guard let selected = designer.selected else {
            return
        }
        designer.update(selected) { item in
            item.hidden = !item.hidden
        }
    }

    @objc private func resetPressed() {
        let designer = AyuGramProfileDesigner.shared
        guard let selected = designer.selected else {
            return
        }
        designer.reset(selected)
    }

    @objc private func opacityChanged() {
        let designer = AyuGramProfileDesigner.shared
        guard let selected = designer.selected else {
            return
        }
        let value = Double(self.opacitySlider.value)
        designer.update(selected) { item in
            item.alpha = value
        }
    }

    @objc private func resetAllPressed() {
        AyuGramProfileDesigner.shared.resetAll()
    }

    @objc private func cancelPressed() {
        self.cancel?()
    }

    @objc private func savePressed() {
        self.save?()
    }
}

func ayuGramOpenProfileDesigner(context: AccountContext, push: @escaping (ViewController) -> Void, present: @escaping (ViewController) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let locale = presentationData.strings.baseLanguageCode
    let accountPeerId = context.account.peerId
    let accountId = accountPeerId.id._internalGetInt64Value()
    let rawId = ayuGramRawPeerId(accountPeerId)

    let showError: (String) -> Void = { key in
        present(textAlertController(context: context, title: nil, text: i18n(key, locale), actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]))
    }

    AyuGramProfileRelay.shared.loadOwn(accountId: accountId, completion: { result in
        DispatchQueue.main.async {
            guard case let .success(own) = result else {
                showError("Ayu.Designer.LoadFailed")
                return
            }
            guard own.verified else {
                showError("Ayu.Designer.NeedVerify")
                return
            }
            let baseStyle = own.entry.style ?? AyuGramProfileStyle.standard
            let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: accountPeerId))
            |> deliverOnMainQueue).startStandalone(next: { peer in
                guard let peer else {
                    showError("Ayu.Designer.LoadFailed")
                    return
                }
                Task { @MainActor in
                    AyuGramProfileDesigner.shared.begin(peerId: rawId, layout: baseStyle.layout ?? [:])
                    guard let controller = await context.sharedContext.makePeerInfoController(context: context, updatedPresentationData: nil, peer: peer, mode: .myProfile, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) else {
                        AyuGramProfileDesigner.shared.end()
                        showError("Ayu.Designer.LoadFailed")
                        return
                    }
                    push(controller)
                    let panel = AyuProfileDesignerPanel(locale: locale, theme: presentationData.theme)
                    let layoutPanel: () -> Void = { [weak panel, weak controller] in
                        guard let panel, let view = controller?.view else {
                            return
                        }
                        let width = min(view.bounds.width - 24.0, 520.0)
                        let bottom = view.safeAreaInsets.bottom
                        panel.frame = CGRect(x: floor((view.bounds.width - width) / 2.0), y: view.bounds.height - bottom - 12.0 - 148.0, width: width, height: 148.0)
                    }
                    controller.view.addSubview(panel)
                    layoutPanel()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: {
                        layoutPanel()
                        if let view = controller.view {
                            view.bringSubviewToFront(panel)
                        }
                    })
                    panel.cancel = { [weak panel, weak controller] in
                        panel?.markFinished()
                        AyuGramProfileDesigner.shared.end()
                        controller?.dismiss()
                    }
                    panel.save = { [weak panel, weak controller] in
                        panel?.setBusy(true)
                        var style = baseStyle
                        style.layout = AyuGramProfileDesigner.shared.draft.isEmpty ? nil : AyuGramProfileDesigner.shared.draft
                        let change: AyuGramProfileStyleChange = style.isStandard ? .clear : .set(style)
                        AyuGramProfileRelay.shared.updateOwn(accountId: accountId, patch: AyuGramProfilePatch(style: change), completion: { result in
                            DispatchQueue.main.async {
                                panel?.setBusy(false)
                                switch result {
                                case .success:
                                    panel?.markFinished()
                                    AyuGramProfileDesigner.shared.end()
                                    controller?.dismiss()
                                    let data = context.sharedContext.currentPresentationData.with { $0 }
                                    present(UndoOverlayController(presentationData: data, content: .succeed(text: i18n("Ayu.Designer.Saved", locale), timeout: nil, customUndoText: nil), elevatedLayout: false, animateInAsReplacement: false, action: { _ in return false }))
                                case .failure:
                                    showError("Ayu.Designer.SaveFailed")
                                }
                            }
                        })
                    }
                }
            })
        }
    })
}
