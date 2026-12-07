import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import SGSimpleSettings
import SGStrings

struct AyuProfileDesignInfo: Equatable {
    let layout: [String: AyuGramProfileLayoutItem]
    let designing: Bool
    let avatarScale: CGFloat
    let titleScale: CGFloat

    var isEmpty: Bool {
        return !self.designing && self.layout.isEmpty && self.avatarScale == 1.0 && self.titleScale == 1.0
    }
}

final class AyuProfileDesignerContext: NSObject, UIGestureRecognizerDelegate {
    weak var core: ProfilePageCore?
    var info: AyuProfileDesignInfo?
    var frames: [String: CGRect] = [:]
    var recognizers: [UIGestureRecognizer] = []
    weak var gestureView: UIView?
    var outline: CAShapeLayer?
    var savedScrollEnabled: Bool?
    var effectsPaused = false
    var fastPassScheduled = false
    var observer: NSObjectProtocol?
    var opacity: [ObjectIdentifier: (base: Float, applied: Float)] = [:]
    var serverText: String?
    var serverPresence: EnginePeer.Presence?
    var serverPresenceReceivedAt: Date?
    var serverPresenceInFlight = false
    var serverPresenceTimer: SwiftSignalKit.Timer?
    let serverPresenceDisposable = MetaDisposable()
    var lastLayoutWidth: CGFloat = 0.0
    private var panStartItem: AyuGramProfileLayoutItem?
    private var panStartKey: String?
    private var panStartWidth: CGFloat = 0.0
    private var pinchStartItem: AyuGramProfileLayoutItem?
    private var pinchStartKey: String?

    static let hitOrder: [String] = ["server", "balance", "status", "title", "music", "buttons", "avatar", "bubbles"]

    deinit {
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
        self.serverPresenceDisposable.dispose()
        self.serverPresenceTimer?.invalidate()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let ownsFirst = self.recognizers.contains(where: { $0 === gestureRecognizer })
        let ownsSecond = self.recognizers.contains(where: { $0 === otherGestureRecognizer })
        return ownsFirst && ownsSecond
    }

    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let view = recognizer.view, self.info?.designing == true else {
            return
        }
        AyuGramProfileDesigner.shared.selected = self.hit(recognizer.location(in: view))
    }

    @objc func panned(_ recognizer: UIPanGestureRecognizer) {
        guard let view = recognizer.view, self.info?.designing == true, let width = self.core?.pageScroller.bounds.width, width > 0.0 else {
            return
        }
        let designer = AyuGramProfileDesigner.shared
        switch recognizer.state {
        case .began:
            let point = recognizer.location(in: view)
            let target: String?
            if let selected = designer.selected, let frame = self.frames[selected], frame.insetBy(dx: -12.0, dy: -12.0).contains(point) {
                target = selected
            } else {
                target = self.hit(point)
                if let target {
                    designer.selected = target
                }
            }
            self.panStartKey = target
            self.panStartItem = target.map { designer.item($0) }
            self.panStartWidth = width
        case .changed:
            guard let key = self.panStartKey ?? designer.selected, let start = self.panStartItem else {
                return
            }
            let referenceWidth = self.panStartWidth > 0.0 ? self.panStartWidth : width
            let translation = recognizer.translation(in: view)
            designer.update(key) { item in
                item.x = start.x + Double(translation.x / referenceWidth)
                item.y = start.y + Double(translation.y / referenceWidth)
            }
        case .ended, .cancelled, .failed:
            self.panStartKey = nil
            self.panStartItem = nil
            self.panStartWidth = 0.0
            self.core?.pageMotion.inputsChanged()
        default:
            break
        }
    }

    @objc func pinched(_ recognizer: UIPinchGestureRecognizer) {
        guard let view = recognizer.view, self.info?.designing == true else {
            return
        }
        let designer = AyuGramProfileDesigner.shared
        switch recognizer.state {
        case .began:
            var target = designer.selected
            if target == nil {
                target = self.hit(recognizer.location(in: view))
                designer.selected = target
            }
            self.pinchStartKey = target
            self.pinchStartItem = target.map { designer.item($0) }
        case .changed:
            guard let key = self.pinchStartKey ?? designer.selected, let start = self.pinchStartItem else {
                return
            }
            let scale = Double(recognizer.scale)
            designer.update(key) { item in
                item.scale = start.scale * scale
            }
        case .ended, .cancelled, .failed:
            self.pinchStartKey = nil
            self.pinchStartItem = nil
            self.core?.pageMotion.inputsChanged()
        default:
            break
        }
    }

    func hit(_ point: CGPoint) -> String? {
        for key in AyuProfileDesignerContext.hitOrder {
            if let frame = self.frames[key], frame.insetBy(dx: -12.0, dy: -12.0).contains(point) {
                return key
            }
        }
        return nil
    }
}

extension ProfilePageCore {
    func ayuRefreshDesignInfo() {
        let designer = self.ayuDesigner
        if designer.observer == nil {
            designer.observer = NotificationCenter.default.addObserver(forName: AyuGramProfileDesigner.didChange, object: nil, queue: .main, using: { [weak self] _ in
                guard let self else {
                    return
                }
                let previous = self.ayuDesigner.info
                self.ayuRefreshDesignInfo()
                let current = self.ayuDesigner.info
                if previous?.designing == true && current?.designing == true {
                    self.ayuScheduleDesignerFastPass()
                } else if previous != nil || current != nil {
                    self.pageMotion.inputsChanged()
                }
            })
        }
        let info = self.controller?.ayuDesignInfo()
        designer.info = (info?.isEmpty ?? true) ? nil : info
        let isDesigning = designer.info?.designing == true
        self.ayuUpdateDesignerEffectsPaused(isDesigning)
        if !isDesigning {
            self.ayuRemoveDesignerGestures()
        }
    }

    func ayuDesignFactor(scroll: CGFloat, expand: CGFloat) -> CGFloat {
        if self.isEditing {
            return 0.0
        }
        let collapse: CGFloat = self.collapsedScroll > 1.0 ? max(0.0, min(1.0, scroll / self.collapsedScroll)) : 0.0
        return (1.0 - collapse) * (1.0 - max(0.0, min(1.0, expand)))
    }

    func ayuDesignPose(_ key: String, factor: CGFloat) -> ProfileHeaderView.AyuDesignPose {
        guard let info = self.ayuDesigner.info else {
            return .identity
        }
        let item = info.layout[key] ?? .identity
        let width = self.pageScroller.bounds.width
        var target: CGFloat = item.hidden ? 0.0 : CGFloat(item.alpha)
        if info.designing && item.hidden {
            target = 0.25
        }
        var scale = 1.0 + (CGFloat(item.scale) - 1.0) * factor
        if key == "title" {
            scale *= 1.0 + (info.titleScale - 1.0) * factor
        }
        return ProfileHeaderView.AyuDesignPose(offset: CGPoint(x: CGFloat(item.x) * width * factor, y: CGFloat(item.y) * width * factor), scale: scale, alpha: max(0.0, 1.0 + (target - 1.0) * factor))
    }

    func ayuHeaderDesignPoses(factor: CGFloat) -> [String: ProfileHeaderView.AyuDesignPose] {
        guard self.ayuDesigner.info != nil else {
            return [:]
        }
        var result: [String: ProfileHeaderView.AyuDesignPose] = [:]
        for key in ["avatar", "title", "status", "server"] {
            let pose = self.ayuDesignPose(key, factor: factor)
            if pose != .identity {
                result[key] = pose
            }
        }
        return result
    }

    private func ayuDesignSetAlpha(_ layer: CALayer, _ value: CGFloat) {
        let designer = self.ayuDesigner
        let key = ObjectIdentifier(layer)
        let current = layer.opacity
        var base = current
        if let entry = designer.opacity[key], abs(entry.applied - current) < 0.001 {
            base = entry.base
        } else if current < 0.001 {
            base = 1.0
        }
        if value >= 0.999 {
            if designer.opacity.removeValue(forKey: key) != nil {
                layer.opacity = base
            }
            return
        }
        let applied = base * Float(max(0.0, value))
        layer.opacity = applied
        designer.opacity[key] = (base, applied)
    }

    private func ayuDesignTransform(_ pose: ProfileHeaderView.AyuDesignPose, pivot: CGPoint) -> CATransform3D {
        if pose.offset == CGPoint() && pose.scale == 1.0 {
            return CATransform3DIdentity
        }
        var transform = CATransform3DMakeTranslation(pose.offset.x + pivot.x, pose.offset.y + pivot.y, 0.0)
        transform = CATransform3DScale(transform, pose.scale, pose.scale, 1.0)
        transform = CATransform3DTranslate(transform, -pivot.x, -pivot.y, 0.0)
        return transform
    }

    private func ayuDesignApply(_ view: UIView, pose: ProfileHeaderView.AyuDesignPose, pivot: CGPoint = CGPoint()) {
        let transform = self.ayuDesignTransform(pose, pivot: pivot)
        if !CATransform3DEqualToTransform(view.layer.sublayerTransform, transform) {
            view.layer.sublayerTransform = transform
        }
        self.ayuDesignSetAlpha(view.layer, pose.alpha)
    }

    private func ayuDesignApplyView(_ view: UIView, pose: ProfileHeaderView.AyuDesignPose) {
        if !CATransform3DIsIdentity(view.layer.sublayerTransform) {
            view.layer.sublayerTransform = CATransform3DIdentity
        }
        let transform = pose.transform
        if view.transform != transform {
            view.transform = transform
        }
        self.ayuDesignSetAlpha(view.layer, pose.alpha)
    }

    func ayuOrbitContainerScale(_ container: UIView) -> CGFloat {
        let t = container.layer.sublayerTransform
        if CATransform3DIsIdentity(t) {
            return 1.0
        }
        return max(0.001, hypot(t.m11, t.m12))
    }

    func ayuOrbitContainerPoint(_ point: CGPoint, from view: UIView, container: UIView) -> CGPoint {
        let local = view.convert(point, to: container)
        let t = container.layer.sublayerTransform
        if CATransform3DIsIdentity(t) {
            return local
        }
        let affine = CATransform3DGetAffineTransform(t)
        let inverted = affine.inverted()
        let mid = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
        let shifted = CGPoint(x: local.x - mid.x, y: local.y - mid.y).applying(inverted)
        return CGPoint(x: shifted.x + mid.x, y: shifted.y + mid.y)
    }

    private func ayuUpdateDesignerEffectsPaused(_ paused: Bool) {
        let designer = self.ayuDesigner
        if designer.effectsPaused == paused {
            return
        }
        designer.effectsPaused = paused
        if paused {
            self.giftOrbits?.isPageVisible = false
            self.musicPulse?.setActive(false)
            self.host?.pageCoreSetDesignerPaused(true)
            designer.serverPresenceTimer?.invalidate()
            designer.serverPresenceTimer = nil
        } else {
            self.giftOrbits?.isPageVisible = self.giftOrbitsVisible
            self.musicPulse?.setActive(self.giftOrbitsVisible)
            if self.giftOrbitsVisible {
                self.wakeMusicTicker()
            }
            self.host?.pageCoreSetDesignerPaused(false)
            self.ayuUpdateServerPresence()
        }
    }

    private func ayuScheduleDesignerFastPass() {
        let designer = self.ayuDesigner
        if designer.fastPassScheduled {
            return
        }
        designer.fastPassScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            self.ayuDesigner.fastPassScheduled = false
            guard self.ayuDesigner.info?.designing == true else {
                return
            }
            let currentWidth = self.pageScroller.bounds.width
            if self.ayuDesigner.lastLayoutWidth > 0.0 && abs(currentWidth - self.ayuDesigner.lastLayoutWidth) > 0.5 {
                self.ayuDesigner.lastLayoutWidth = currentWidth
                self.pageMotion.inputsChanged()
                return
            }
            let factor = self.ayuDesignFactor(scroll: self.pageScroller.offset, expand: self.pageMotion.state.expand)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.headerView.ayuDesignPoses = self.ayuHeaderDesignPoses(factor: factor)
            self.headerView.ayuApplyDesignPosesOnly()
            self.ayuApplyPageDesign(factor: factor)
            CATransaction.commit()
        }
    }

    private func ayuDesignRect(_ rect: CGRect, pose: ProfileHeaderView.AyuDesignPose) -> CGRect {
        let size = CGSize(width: rect.width * pose.scale, height: rect.height * pose.scale)
        return CGRect(x: rect.midX + pose.offset.x - size.width / 2.0, y: rect.midY + pose.offset.y - size.height / 2.0, width: size.width, height: size.height)
    }

    func ayuApplyPageDesign(factor: CGFloat) {
        let hasInfo = self.ayuDesigner.info != nil
        let buttonsView = self.host?.pageCoreIslandAnchorView
        if !hasInfo && self.ayuDesigner.opacity.isEmpty && self.ayuDesigner.frames.isEmpty {
            for view in [self.balancePillView as UIView?, self.musicIslandView as UIView?, buttonsView].compactMap({ $0 }) {
                if !CATransform3DIsIdentity(view.layer.sublayerTransform) {
                    view.layer.sublayerTransform = CATransform3DIdentity
                }
                if view.transform != .identity {
                    view.transform = .identity
                }
            }
            if let buttonsView {
                buttonsView.isUserInteractionEnabled = true
            }
            for view in [self.giftOrbits?.backContainer, self.giftOrbits?.frontContainer].compactMap({ $0 }) {
                if !CATransform3DIsIdentity(view.layer.sublayerTransform) {
                    view.layer.sublayerTransform = CATransform3DIdentity
                }
            }
            return
        }
        let balancePose = self.ayuDesignPose("balance", factor: factor)
        let musicPose = self.ayuDesignPose("music", factor: factor)
        let bubblesPose = self.ayuDesignPose("bubbles", factor: factor)
        let buttonsPose = self.ayuDesignPose("buttons", factor: factor)
        if let view = self.balancePillView {
            self.ayuDesignApplyView(view, pose: balancePose)
        }
        if let view = self.musicIslandView {
            self.ayuDesignApplyView(view, pose: musicPose)
        }
        if let buttonsView {
            self.ayuDesignApplyView(buttonsView, pose: buttonsPose)
            buttonsView.isUserInteractionEnabled = self.ayuDesigner.info?.designing == true ? false : (buttonsPose.alpha > 0.01)
        }
        var avatarPivot: CGPoint?
        if let orbits = self.giftOrbits {
            let avatar = self.headerView.avatarContainer
            for container in [orbits.backContainer, orbits.frontContainer] {
                let bounds = container.bounds
                let pivotInContainer = avatar.superview?.convert(avatar.center, to: container) ?? CGPoint(x: bounds.midX, y: bounds.midY)
                let pivot = CGPoint(x: pivotInContainer.x - bounds.midX, y: pivotInContainer.y - bounds.midY)
                avatarPivot = pivotInContainer
                self.ayuDesignApply(container, pose: bubblesPose, pivot: pivot)
            }
        }
        guard let designing = self.ayuDesigner.info?.designing, designing, let gestureView = self.ayuDesignerGestureView() else {
            self.ayuRemoveDesignerGestures()
            return
        }
        self.ayuDesigner.lastLayoutWidth = self.pageScroller.bounds.width
        var frames: [String: CGRect] = [:]
        for key in ["avatar", "title", "status", "server"] {
            if let rect = self.headerView.ayuDesignFrame(key, in: gestureView), rect.width > 1.0, rect.height > 1.0 {
                frames[key] = rect
            }
        }
        if let view = self.balancePillView, view.superview != nil, !view.isHidden {
            frames["balance"] = view.convert(view.bounds, to: gestureView)
        }
        if let view = self.musicIslandView, view.superview != nil, !view.isHidden {
            frames["music"] = view.convert(view.bounds, to: gestureView)
        }
        if let buttonsView, buttonsView.superview != nil, !buttonsView.isHidden, buttonsView.bounds.width > 1.0, buttonsView.bounds.height > 1.0 {
            frames["buttons"] = buttonsView.convert(buttonsView.bounds, to: gestureView)
        }
        if let orbits = self.giftOrbits, let pivot = avatarPivot, orbits.frontContainer.superview != nil {
            let center = orbits.frontContainer.convert(pivot, to: gestureView)
            let radius: CGFloat = 130.0
            frames["bubbles"] = self.ayuDesignRect(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2.0, height: radius * 2.0), pose: bubblesPose)
        }
        self.ayuDesigner.frames = frames
        self.ayuInstallDesignerGestures(on: gestureView)
        self.ayuUpdateDesignerOutline(in: gestureView)
    }

    private func ayuDesignerGestureView() -> UIView? {
        return self.pageScroller.superview
    }

    private func ayuInstallDesignerGestures(on view: UIView) {
        let designer = self.ayuDesigner
        if !designer.recognizers.isEmpty, designer.gestureView === view {
            return
        }
        self.ayuRemoveDesignerGestures()
        let tap = UITapGestureRecognizer(target: designer, action: #selector(AyuProfileDesignerContext.tapped(_:)))
        let pan = UIPanGestureRecognizer(target: designer, action: #selector(AyuProfileDesignerContext.panned(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: designer, action: #selector(AyuProfileDesignerContext.pinched(_:)))
        for recognizer in [tap, pan, pinch] as [UIGestureRecognizer] {
            recognizer.cancelsTouchesInView = true
            recognizer.delegate = designer
            view.addGestureRecognizer(recognizer)
        }
        designer.recognizers = [tap, pan, pinch]
        designer.gestureView = view
        if designer.savedScrollEnabled == nil {
            designer.savedScrollEnabled = self.pageScroller.isScrollEnabled
        }
        self.pageScroller.isScrollEnabled = false
        if abs(self.pageScroller.offset) > 0.5 {
            self.pageScroller.setOffset(0.0)
            self.pageMotion.inputsChanged()
        }
    }

    func ayuRemoveDesignerGestures() {
        let designer = self.ayuDesigner
        if let view = designer.gestureView {
            for recognizer in designer.recognizers {
                view.removeGestureRecognizer(recognizer)
            }
        }
        designer.recognizers = []
        designer.gestureView = nil
        if let saved = designer.savedScrollEnabled {
            designer.savedScrollEnabled = nil
            self.pageScroller.isScrollEnabled = saved
        }
        designer.outline?.removeFromSuperlayer()
        designer.outline = nil
        designer.frames = [:]
    }

    private func ayuUpdateDesignerOutline(in view: UIView) {
        let designer = self.ayuDesigner
        guard let selected = AyuGramProfileDesigner.shared.selected, let frame = designer.frames[selected] else {
            designer.outline?.removeFromSuperlayer()
            designer.outline = nil
            return
        }
        let outline: CAShapeLayer
        if let current = designer.outline {
            outline = current
        } else {
            outline = CAShapeLayer()
            outline.fillColor = UIColor.clear.cgColor
            outline.lineWidth = 2.0
            outline.lineDashPattern = [6, 4]
            designer.outline = outline
        }
        if outline.superlayer !== view.layer || view.layer.sublayers?.last !== outline {
            outline.removeFromSuperlayer()
            view.layer.addSublayer(outline)
        }
        outline.strokeColor = (self.presentationData?.theme.list.itemAccentColor ?? .white).cgColor
        outline.frame = view.bounds
        outline.path = UIBezierPath(roundedRect: frame.insetBy(dx: -6.0, dy: -6.0), cornerRadius: 10.0).cgPath
    }

    func ayuUpdateServerPresence() {
        let designer = self.ayuDesigner
        guard let context = self.context, self.controller?.ayuShowsServerPresence == true else {
            designer.serverPresenceTimer?.invalidate()
            designer.serverPresenceTimer = nil
            designer.serverText = nil
            return
        }
        if designer.effectsPaused {
            designer.serverText = self.ayuServerPresenceText()
            return
        }
        if designer.serverPresenceTimer == nil {
            let timer = SwiftSignalKit.Timer(timeout: 5.0, repeat: true, completion: { [weak self] in
                guard let self, self.pageScroller.window != nil, !AyuGramRenderGate.isSuspended, UIApplication.shared.applicationState == .active, AyuGramThermalBudget.tier != .critical else {
                    return
                }
                self.ayuRequestServerPresence(context: context)
            }, queue: .mainQueue())
            designer.serverPresenceTimer = timer
            timer.start()
            self.ayuRequestServerPresence(context: context)
        }
        designer.serverText = self.ayuServerPresenceText()
    }

    private func ayuServerPresenceText() -> String? {
        let designer = self.ayuDesigner
        guard let presentationData = self.presentationData, let presence = designer.serverPresence, let receivedAt = designer.serverPresenceReceivedAt, Date().timeIntervalSince(receivedAt) < 30.0 else {
            return nil
        }
        let (status, _) = stringAndActivityForUserPresence(strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat, presence: presence, relativeTo: Int32(Date().timeIntervalSince1970), expanded: true)
        return i18n("Ayu.ServerPresence", presentationData.strings.baseLanguageCode, status)
    }

    private func ayuRequestServerPresence(context: AccountContext) {
        let designer = self.ayuDesigner
        if designer.serverPresenceInFlight {
            if designer.serverText != self.ayuServerPresenceText() {
                self.host?.pageCoreNeedsUpdate(transition: .immediate)
            }
            return
        }
        designer.serverPresenceInFlight = true
        designer.serverPresenceDisposable.set((context.engine.peers.ayuAccountServerPresence()
        |> deliverOnMainQueue).startStrict(next: { [weak self] presence in
            guard let self else {
                return
            }
            if let presence {
                self.ayuDesigner.serverPresence = presence
                self.ayuDesigner.serverPresenceReceivedAt = Date()
            }
            if self.ayuDesigner.serverText != self.ayuServerPresenceText() {
                self.host?.pageCoreNeedsUpdate(transition: .immediate)
            }
        }, completed: { [weak self] in
            self?.ayuDesigner.serverPresenceInFlight = false
        }))
    }
}
