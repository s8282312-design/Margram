import Foundation
import SGSimpleSettings

public enum AyuAndroidUI {
    @inline(__always)
    public static var isEnabled: Bool {
        return AyuLegacyUI.isEnabled && AyuAndroidUILaunch.isEnabled
    }
}
