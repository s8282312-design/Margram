import Foundation
import UIKit
import Display

/// Steps a `ProfileMotion` on the shared display link while any of its channels moves, with the frames' real intervals
/// (slowed by Slow Animations, as every Core Animation animation Display makes). The link exists only while something
/// moves.
public final class ProfileMotionDriver {
    private let motion: ProfileMotion
    private var link: SharedDisplayLinkDriver.Link?
    private var lastTime: Double?
    private var observers: [NSObjectProtocol] = []

    public var limitsFrameRate = false {
        didSet {
            if self.limitsFrameRate != oldValue {
                self.restartLink()
            }
        }
    }

    public init(motion: ProfileMotion) {
        self.motion = motion
        motion.needsFrames = { [weak self] in
            self?.wake()
        }
        let names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange
        ]
        for name in names {
            self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: { [weak self] _ in
                self?.restartLink()
            }))
        }
    }

    deinit {
        for observer in self.observers {
            NotificationCenter.default.removeObserver(observer)
        }
        self.link?.invalidate()
    }

    private var framesPerSecond: SharedDisplayLinkDriver.FramesPerSecond {
        let tier = AyuGramThermalBudget.tier
        if tier >= .serious {
            return .fps(30)
        }
        if self.limitsFrameRate || tier == .fair {
            return .fps(60)
        }
        return .max
    }

    private func restartLink() {
        guard let link = self.link else {
            return
        }
        link.invalidate()
        self.link = nil
        self.wake()
    }

    /// Runs the link if a channel moves. `ProfileMotion.animate` calls it.
    public func wake() {
        if self.link != nil || !self.motion.isRunning {
            return
        }
        // The first frame advances nothing: the motion starts on screen where it starts.
        self.lastTime = nil
        self.link = SharedDisplayLinkDriver.shared.add(framesPerSecond: self.framesPerSecond, { [weak self] _ in
            self?.frame(at: SharedDisplayLinkDriver.shared.lastTargetTimestamp ?? CACurrentMediaTime())
        })
    }

    /// The step between two display link frames, from their target timestamps (final review I5): the frames' own
    /// interval, not the time the callbacks happened to run. The first frame advances nothing.
    static func frameInterval(previousTarget: Double?, target: Double) -> Double {
        guard let previousTarget else {
            return 0.0
        }
        return max(0.0, target - previousTarget)
    }

    private func frame(at time: Double) {
        let dt = ProfileMotionDriver.frameInterval(previousTarget: self.lastTime, target: time)
        self.lastTime = time
        let factor = UIView.animationDurationFactor()
        self.motion.step(factor > 0.0 ? dt / factor : dt)
        if !self.motion.isRunning {
            self.link?.invalidate()
            self.link = nil
            self.lastTime = nil
        }
    }
}
