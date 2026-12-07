import UIKit
import AyuSpotifyRemote

@objc(Application) class Application: UIApplication {
    override init() {
        super.init()
        ayuSpotifyRegisterBackend()
    }

    override func sendEvent(_ event: UIEvent) {
        super.sendEvent(event)
    }
}
