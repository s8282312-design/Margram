import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import AccountUtils
import AvatarNode
import PhoneNumberFormat
import ProfileScreen
import SGSimpleSettings
import SGProUI

public enum AyuAndroidDrawerAction {
    case newGroup
    case contacts
    case calls
    case savedMessages
    case settings
    case ayuGram
    case toggleNightMode
    case switchAccount(AccountRecordId)
    case addAccount
}

private final class AyuDrawerRowButton: UIControl {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let toggleSwitch: UISwitch?
    private let action: () -> Void
    private var rippleColor: UIColor = .label

    init(symbol: String, title: String, hasSwitch: Bool = false, isOn: Bool = false, action: @escaping () -> Void) {
        self.action = action
        if hasSwitch {
            let sw = UISwitch()
            sw.isOn = isOn
            sw.isUserInteractionEnabled = false
            self.toggleSwitch = sw
        } else {
            self.toggleSwitch = nil
        }
        super.init(frame: .zero)
        self.clipsToBounds = true

        self.iconView.contentMode = .scaleAspectFit
        self.iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19.0, weight: .medium))
        self.addSubview(self.iconView)

        self.titleLabel.font = Font.medium(15.0)
        self.titleLabel.text = title
        self.titleLabel.numberOfLines = 1
        self.addSubview(self.titleLabel)

        if let sw = self.toggleSwitch {
            self.addSubview(sw)
        }

        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateTheme(_ theme: PresentationTheme, isNightOn: Bool? = nil) {
        self.rippleColor = theme.list.itemPrimaryTextColor
        self.iconView.tintColor = theme.list.itemSecondaryTextColor
        self.titleLabel.textColor = theme.list.itemPrimaryTextColor
        if let sw = self.toggleSwitch {
            sw.onTintColor = theme.list.itemAccentColor
            if let isNightOn {
                sw.setOn(isNightOn, animated: true)
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let point = touches.first?.location(in: self) {
            AyuRippleLayer.trigger(in: self.layer, at: point, color: self.rippleColor)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.bounds.width
        let height = self.bounds.height
        self.iconView.frame = CGRect(x: 18.0, y: floor((height - 24.0) * 0.5), width: 24.0, height: 24.0)
        var rightEdge = width - 16.0
        if let sw = self.toggleSwitch {
            let swSize = sw.sizeThatFits(self.bounds.size)
            sw.frame = CGRect(x: width - 16.0 - swSize.width, y: floor((height - swSize.height) * 0.5), width: swSize.width, height: swSize.height)
            rightEdge = sw.frame.minX - 10.0
        }
        let titleX: CGFloat = 62.0
        self.titleLabel.frame = CGRect(x: titleX, y: 0.0, width: max(0.0, rightEdge - titleX), height: height)
    }

    @objc private func pressed() {
        self.action()
    }
}

private final class AyuDrawerAccountRow: UIControl {
    private let avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 15.0))
    private let nameLabel = UILabel()
    private let badgeView = UIImageView()
    private let action: () -> Void
    private var rippleColor: UIColor = .label

    init(context: AccountContext, theme: PresentationTheme, peer: EnginePeer, isCurrent: Bool, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        self.clipsToBounds = true

        self.addSubnode(self.avatarNode)
        self.avatarNode.setPeer(context: context, theme: theme, peer: peer)

        self.nameLabel.font = Font.medium(15.0)
        self.nameLabel.textColor = theme.list.itemPrimaryTextColor
        self.nameLabel.text = peer.compactDisplayTitle
        self.nameLabel.numberOfLines = 1
        self.addSubview(self.nameLabel)

        self.badgeView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.0, weight: .semibold))
        self.badgeView.tintColor = theme.list.itemAccentColor
        self.badgeView.isHidden = !isCurrent
        self.addSubview(self.badgeView)

        self.rippleColor = theme.list.itemPrimaryTextColor
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let point = touches.first?.location(in: self) {
            AyuRippleLayer.trigger(in: self.layer, at: point, color: self.rippleColor)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = self.bounds.height
        self.avatarNode.frame = CGRect(x: 16.0, y: floor((height - 34.0) * 0.5), width: 34.0, height: 34.0)
        self.badgeView.frame = CGRect(x: 36.0, y: floor((height - 34.0) * 0.5) + 18.0, width: 16.0, height: 16.0)
        let titleX: CGFloat = 62.0
        self.nameLabel.frame = CGRect(x: titleX, y: 0.0, width: max(0.0, self.bounds.width - titleX - 16.0), height: height)
    }

    @objc private func pressed() {
        self.action()
    }
}

public final class AyuAndroidDrawerOverlayView: UIView, UIGestureRecognizerDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData
    private let onAction: (AyuAndroidDrawerAction) -> Void
    private let onDismissed: () -> Void

    private let dimView = UIView()
    private let panelView = UIView()
    private let scrollView = UIScrollView()
    private let headerView = UIControl()
    private let headerSeparator = UIView()
    private let avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 26.0))
    private let nameLabel = UILabel()
    private let phoneLabel = UILabel()
    private let expandArrowView = UIImageView()

    private let accountsContainer = UIView()
    private let accountsSeparator = UIView()
    private var accountRowViews: [UIView] = []
    private var menuRows: [AyuDrawerRowButton] = []
    private var nightModeRow: AyuDrawerRowButton?

    private var accountsExpanded = false
    private var accountsDisposable: Disposable?
    private var presentationDataDisposable: Disposable?
    private var primaryPeer: EnginePeer?
    private var allAccounts: [(AccountContext, EnginePeer, Int32)] = []
    private var currentProgress: CGFloat = 0.0
    private var isDismissing = false

    public init(context: AccountContext, onAction: @escaping (AyuAndroidDrawerAction) -> Void, onDismissed: @escaping () -> Void) {
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.onAction = onAction
        self.onDismissed = onDismissed
        super.init(frame: .zero)

        self.dimView.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        self.dimView.alpha = 0.0
        self.addSubview(self.dimView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(self.dimTapped))
        self.dimView.addGestureRecognizer(tap)

        self.panelView.clipsToBounds = false
        self.panelView.layer.shadowColor = UIColor.black.cgColor
        self.panelView.layer.shadowOpacity = 0.25
        self.panelView.layer.shadowRadius = 16.0
        self.panelView.layer.shadowOffset = CGSize(width: 4.0, height: 0.0)
        self.addSubview(self.panelView)

        self.scrollView.alwaysBounceVertical = true
        self.scrollView.showsVerticalScrollIndicator = false
        self.scrollView.contentInsetAdjustmentBehavior = .never
        self.panelView.addSubview(self.scrollView)

        self.headerView.addTarget(self, action: #selector(self.headerTapped), for: .touchUpInside)
        self.scrollView.addSubview(self.headerView)
        self.scrollView.addSubview(self.headerSeparator)

        self.headerView.addSubnode(self.avatarNode)

        self.nameLabel.font = Font.semibold(17.0)
        self.nameLabel.numberOfLines = 1
        self.headerView.addSubview(self.nameLabel)

        self.phoneLabel.font = Font.regular(13.0)
        self.phoneLabel.numberOfLines = 1
        self.headerView.addSubview(self.phoneLabel)

        self.expandArrowView.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14.0, weight: .semibold))
        self.expandArrowView.contentMode = .scaleAspectFit
        self.headerView.addSubview(self.expandArrowView)

        self.accountsContainer.clipsToBounds = true
        self.scrollView.addSubview(self.accountsContainer)
        self.scrollView.addSubview(self.accountsSeparator)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.handlePan(_:)))
        pan.delegate = self
        self.addGestureRecognizer(pan)

        self.buildMenuRows()
        self.applyTheme()
        self.loadAccounts()

        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).startStrict(next: { [weak self] data in
            guard let self else {
                return
            }
            self.presentationData = data
            self.applyTheme()
        })
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.accountsDisposable?.dispose()
        self.presentationDataDisposable?.dispose()
    }

    private func drawerWidth(for totalWidth: CGFloat) -> CGFloat {
        return max(240.0, min(320.0, totalWidth - 56.0))
    }

    private func buildMenuRows() {
        let lang = self.presentationData.strings.baseLanguageCode
        let isDark = self.presentationData.theme.overallDarkAppearance
        let specs: [(String, String, Bool, AyuAndroidDrawerAction)] = [
            ("person.2.fill", "Ayu.Drawer.NewGroup".i18n(lang), false, .newGroup),
            ("person.fill", "Ayu.Drawer.Contacts".i18n(lang), false, .contacts),
            ("phone.fill", "Ayu.Drawer.Calls".i18n(lang), false, .calls),
            ("bookmark.fill", "Ayu.Drawer.SavedMessages".i18n(lang), false, .savedMessages),
            ("gearshape.fill", "Ayu.Drawer.Settings".i18n(lang), false, .settings),
            ("sparkles", "Ayu.Drawer.AyuGram".i18n(lang), false, .ayuGram),
            (isDark ? "moon.fill" : "sun.max.fill", "Ayu.Drawer.NightMode".i18n(lang), true, .toggleNightMode)
        ]
        for (symbol, title, isToggle, action) in specs {
            let row = AyuDrawerRowButton(symbol: symbol, title: title, hasSwitch: isToggle, isOn: isDark, action: { [weak self] in
                guard let self else {
                    return
                }
                if case .toggleNightMode = action {
                    self.onAction(action)
                } else {
                    self.dismiss(animated: true, completion: { [weak self] in
                        self?.onAction(action)
                    })
                }
            })
            if isToggle {
                self.nightModeRow = row
            }
            self.menuRows.append(row)
            self.scrollView.addSubview(row)
        }
    }

    private func loadAccounts() {
        self.accountsDisposable = (activeAccountsAndPeers(context: self.context)
        |> deliverOnMainQueue).startStrict(next: { [weak self] primary, others in
            guard let self else {
                return
            }
            var list: [(AccountContext, EnginePeer, Int32)] = []
            if let primary {
                self.primaryPeer = primary.1
                list.append((primary.0, primary.1, 0))
            }
            for item in others {
                if item.0.account.id != self.context.account.id {
                    list.append(item)
                }
            }
            self.allAccounts = list
            self.updateHeaderContent()
            self.rebuildAccountRows()
            self.setNeedsLayout()
        })
    }

    private func displayPhoneText(for peer: EnginePeer) -> String {
        if let fake = ayuProfileFakePhoneNumber(peerId: peer.id) {
            return fake
        }
        if case let .user(user) = peer {
            if !SGSimpleSettings.shared.hidePhoneInSettings, let phone = user.phone, !phone.isEmpty {
                return formatPhoneNumber(phone)
            }
            if let username = user.addressName, !username.isEmpty {
                return "@\(username)"
            }
        }
        return ""
    }

    private func updateHeaderContent() {
        guard let peer = self.primaryPeer else {
            return
        }
        self.avatarNode.setPeer(context: self.context, theme: self.presentationData.theme, peer: peer)
        self.nameLabel.text = peer.compactDisplayTitle
        self.phoneLabel.text = self.displayPhoneText(for: peer)
    }

    private func rebuildAccountRows() {
        for view in self.accountRowViews {
            view.removeFromSuperview()
        }
        self.accountRowViews.removeAll()
        let theme = self.presentationData.theme
        let lang = self.presentationData.strings.baseLanguageCode
        for (accContext, peer, _) in self.allAccounts {
            let isCurrent = accContext.account.id == self.context.account.id
            let row = AyuDrawerAccountRow(context: accContext, theme: theme, peer: peer, isCurrent: isCurrent, action: { [weak self] in
                guard let self else {
                    return
                }
                let targetId = accContext.account.id
                self.dismiss(animated: true, completion: { [weak self] in
                    if !isCurrent {
                        self?.onAction(.switchAccount(targetId))
                    }
                })
            })
            self.accountsContainer.addSubview(row)
            self.accountRowViews.append(row)
        }
        let addRow = AyuDrawerRowButton(symbol: "plus", title: "Ayu.Drawer.AddAccount".i18n(lang), action: { [weak self] in
            self?.dismiss(animated: true, completion: { [weak self] in
                self?.onAction(.addAccount)
            })
        })
        addRow.updateTheme(theme)
        self.accountsContainer.addSubview(addRow)
        self.accountRowViews.append(addRow)
    }

    private func applyTheme() {
        let theme = self.presentationData.theme
        self.panelView.backgroundColor = theme.list.plainBackgroundColor
        self.headerView.backgroundColor = theme.rootController.navigationBar.opaqueBackgroundColor
        self.headerSeparator.backgroundColor = theme.list.itemPlainSeparatorColor
        self.accountsSeparator.backgroundColor = theme.list.itemPlainSeparatorColor
        self.nameLabel.textColor = theme.list.itemPrimaryTextColor
        self.phoneLabel.textColor = theme.list.itemSecondaryTextColor
        self.expandArrowView.tintColor = theme.list.itemSecondaryTextColor
        for row in self.menuRows {
            row.updateTheme(theme, isNightOn: row === self.nightModeRow ? theme.overallDarkAppearance : nil)
        }
        self.updateHeaderContent()
        self.rebuildAccountRows()
    }

    public func present(in container: UIView, animated: Bool) {
        self.frame = container.bounds
        self.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(self)
        self.setNeedsLayout()
        self.layoutIfNeeded()
        self.applyProgress(0.0)
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0.0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                self.applyProgress(1.0)
            })
        } else {
            self.applyProgress(1.0)
        }
    }

    public func updateInteractiveProgress(_ progress: CGFloat) {
        let clamped = max(0.0, min(1.0, progress))
        self.applyProgress(clamped)
    }

    public func finishInteractive(open: Bool) {
        if open {
            UIView.animate(withDuration: 0.3, delay: 0.0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                self.applyProgress(1.0)
            })
        } else {
            self.dismiss(animated: true, completion: nil)
        }
    }

    public func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
        guard !self.isDismissing else {
            return
        }
        self.isDismissing = true
        if animated {
            UIView.animate(withDuration: 0.28, delay: 0.0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0.3, options: [.beginFromCurrentState], animations: {
                self.applyProgress(0.0)
            }, completion: { _ in
                self.removeFromSuperview()
                self.onDismissed()
                completion?()
            })
        } else {
            self.applyProgress(0.0)
            self.removeFromSuperview()
            self.onDismissed()
            completion?()
        }
    }

    private func applyProgress(_ progress: CGFloat) {
        self.currentProgress = progress
        let width = self.drawerWidth(for: self.bounds.width)
        self.panelView.frame = CGRect(x: -width * (1.0 - progress), y: 0.0, width: width, height: self.bounds.height)
        self.dimView.alpha = progress
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        self.dimView.frame = self.bounds
        let width = self.drawerWidth(for: self.bounds.width)
        self.panelView.frame = CGRect(x: -width * (1.0 - self.currentProgress), y: 0.0, width: width, height: self.bounds.height)
        self.scrollView.frame = self.panelView.bounds

        let topInset = self.safeAreaInsets.top
        let bottomInset = self.safeAreaInsets.bottom
        let leftInset = self.safeAreaInsets.left
        let contentWidth = width - leftInset

        let headerHeight: CGFloat = topInset + 140.0
        self.headerView.frame = CGRect(x: 0.0, y: 0.0, width: width, height: headerHeight)
        self.avatarNode.frame = CGRect(x: leftInset + 16.0, y: topInset + 16.0, width: 64.0, height: 64.0)
        self.expandArrowView.frame = CGRect(x: width - 38.0, y: topInset + 98.0, width: 22.0, height: 22.0)
        self.nameLabel.frame = CGRect(x: leftInset + 16.0, y: topInset + 90.0, width: max(0.0, contentWidth - 62.0), height: 22.0)
        self.phoneLabel.frame = CGRect(x: leftInset + 16.0, y: topInset + 114.0, width: max(0.0, contentWidth - 62.0), height: 18.0)

        let sepHeight = UIScreenPixel
        self.headerSeparator.frame = CGRect(x: 0.0, y: headerHeight, width: width, height: sepHeight)

        var y = headerHeight + sepHeight
        let rowHeight: CGFloat = 50.0
        let accountsHeight: CGFloat = self.accountsExpanded ? CGFloat(self.accountRowViews.count) * rowHeight : 0.0
        self.accountsContainer.frame = CGRect(x: leftInset, y: y, width: contentWidth, height: accountsHeight)
        for (idx, rowView) in self.accountRowViews.enumerated() {
            rowView.frame = CGRect(x: 0.0, y: CGFloat(idx) * rowHeight, width: contentWidth, height: rowHeight)
        }
        y += accountsHeight

        self.accountsSeparator.isHidden = !self.accountsExpanded
        if self.accountsExpanded {
            self.accountsSeparator.frame = CGRect(x: 0.0, y: y, width: width, height: sepHeight)
            y += sepHeight
        }

        y += 6.0
        for row in self.menuRows {
            row.frame = CGRect(x: leftInset, y: y, width: contentWidth, height: rowHeight)
            y += rowHeight
        }

        self.scrollView.contentSize = CGSize(width: width, height: y + bottomInset + 16.0)
    }

    @objc private func dimTapped() {
        self.dismiss(animated: true)
    }

    @objc private func headerTapped() {
        self.accountsExpanded.toggle()
        UIView.animate(withDuration: 0.25, delay: 0.0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0.2, options: [.beginFromCurrentState], animations: {
            self.expandArrowView.transform = self.accountsExpanded ? CGAffineTransform(rotationAngle: .pi) : .identity
            self.setNeedsLayout()
            self.layoutIfNeeded()
        })
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let width = self.drawerWidth(for: self.bounds.width)
        guard width > 0.0 else {
            return
        }
        let translation = recognizer.translation(in: self).x
        switch recognizer.state {
        case .changed:
            let progress = max(0.0, min(1.0, 1.0 + translation / width))
            self.applyProgress(progress)
        case .ended, .cancelled:
            let velocity = recognizer.velocity(in: self).x
            let shouldOpen = velocity > 300.0 || (velocity > -300.0 && self.currentProgress > 0.5)
            self.finishInteractive(open: shouldOpen)
        default:
            break
        }
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    override public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }
}
