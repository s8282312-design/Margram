import Foundation
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import PromptUI
import UndoUI
import SGStrings
import AyuSpotify

public var ayuGramMakeSpotifyPlayer: ((AccountContext, NavigationController?) -> ViewController)?

func ayuGramSpotifyStatusText(locale: String) -> String {
    switch AyuSpotify.shared.connection {
    case .unavailable:
        return i18n("Ayu.Spotify.Status.Unavailable", locale)
    case .notConfigured:
        return i18n("Ayu.Spotify.Status.NotConfigured", locale)
    case .disconnected:
        return i18n("Ayu.Spotify.Status.Disconnected", locale)
    case .connecting:
        return i18n("Ayu.Spotify.Status.Connecting", locale)
    case .connected:
        return i18n("Ayu.Spotify.Status.Connected", locale)
    }
}

func ayuGramOpenSpotifyPlayer(context: AccountContext, present: @escaping (ViewController) -> Void) {
    guard let make = ayuGramMakeSpotifyPlayer else {
        return
    }
    let navigationController = context.sharedContext.mainWindow?.viewController as? NavigationController
    navigationController?.view.endEditing(true)
    present(make(context, navigationController))
}

private func ayuGramSpotifyToast(context: AccountContext, text: String, present: @escaping (ViewController) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return true }))
}

private func ayuGramSpotifyIsValidClientId(_ value: String) -> Bool {
    if value.count != 32 {
        return false
    }
    return value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
}

private func ayuGramSpotifyClientIdPrompt(context: AccountContext, present: @escaping (ViewController) -> Void, completion: (() -> Void)?) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let locale = presentationData.strings.baseLanguageCode
    present(promptController(context: context, text: i18n("Ayu.Spotify.ClientIdInfo", locale), value: AyuSpotify.shared.clientId, placeholder: "Client ID", characterLimit: 64, apply: { value in
        guard let value else {
            return
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !ayuGramSpotifyIsValidClientId(trimmed) {
            ayuGramSpotifyToast(context: context, text: i18n("Ayu.Spotify.ClientIdInvalid", locale), present: present)
            return
        }
        AyuSpotify.shared.clientId = trimmed
        NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
        if !trimmed.isEmpty {
            ayuGramSpotifyToast(context: context, text: i18n("Ayu.Spotify.ClientIdSaved", locale), present: present)
            completion?()
        }
    }))
}

private func ayuGramSpotifyInstructions(context: AccountContext, present: @escaping (ViewController) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let locale = presentationData.strings.baseLanguageCode
    let redirect = AyuSpotify.redirectURL.absoluteString
    let bundleId = Bundle.main.bundleIdentifier ?? ""
    let text = i18n("Ayu.Spotify.Instructions", locale, redirect, bundleId)
    present(textAlertController(context: context, title: i18n("Ayu.Spotify.InstructionsTitle", locale), text: text, actions: [
        TextAlertAction(type: .defaultAction, title: i18n("Ayu.Spotify.OpenDashboard", locale), action: {
            context.sharedContext.applicationBindings.openUrl("https://developer.spotify.com/dashboard")
        }),
        TextAlertAction(type: .genericAction, title: i18n("Ayu.Spotify.CopyRedirect", locale), action: {
            UIPasteboard.general.string = redirect
            ayuGramSpotifyToast(context: context, text: i18n("Ayu.Spotify.Copied", locale), present: present)
        }),
        TextAlertAction(type: .genericAction, title: i18n("Ayu.Spotify.CopyBundleId", locale), action: {
            UIPasteboard.general.string = bundleId
            ayuGramSpotifyToast(context: context, text: i18n("Ayu.Spotify.Copied", locale), present: present)
        }),
        TextAlertAction(type: .genericAction, title: i18n("Ayu.Spotify.SetClientId", locale), action: {
            ayuGramSpotifyClientIdPrompt(context: context, present: present, completion: nil)
        }),
        TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Close, action: {})
    ], actionLayout: .vertical))
}

public func ayuGramSpotifySettingsMenu(context: AccountContext, present: @escaping (ViewController) -> Void) {
    ayuGramSpotifySettingsMenu(context: context, showPlayer: false, present: present)
}

func ayuGramSpotifySettingsMenu(context: AccountContext, showPlayer: Bool, present: @escaping (ViewController) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let locale = presentationData.strings.baseLanguageCode
    let spotify = AyuSpotify.shared
    if !spotify.isAvailable {
        present(textAlertController(context: context, title: "Spotify", text: i18n("Ayu.Spotify.UnavailableInfo", locale), actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]))
        return
    }
    var actions: [TextAlertAction] = []
    if spotify.isConfigured {
        if showPlayer && ayuGramMakeSpotifyPlayer != nil {
            actions.append(TextAlertAction(type: .defaultAction, title: i18n("Ayu.Spotify.OpenPlayer", locale), action: {
                ayuGramOpenSpotifyPlayer(context: context, present: present)
            }))
        }
        if spotify.connection == .connected || spotify.connection == .connecting || spotify.hasSession {
            actions.append(TextAlertAction(type: .destructiveAction, title: i18n("Ayu.Spotify.Disconnect", locale), action: {
                spotify.disconnect()
            }))
        } else {
            actions.append(TextAlertAction(type: showPlayer ? .genericAction : .defaultAction, title: i18n("Ayu.Spotify.Connect", locale), action: {
                spotify.connect()
            }))
        }
        actions.append(TextAlertAction(type: .genericAction, title: i18n("Ayu.Spotify.ClientId", locale), action: {
            ayuGramSpotifyClientIdPrompt(context: context, present: present, completion: nil)
        }))
    } else {
        actions.append(TextAlertAction(type: .defaultAction, title: i18n("Ayu.Spotify.SetClientId", locale), action: {
            ayuGramSpotifyClientIdPrompt(context: context, present: present, completion: {
                spotify.connect()
            })
        }))
    }
    actions.append(TextAlertAction(type: .genericAction, title: i18n("Ayu.Spotify.HowTo", locale), action: {
        ayuGramSpotifyInstructions(context: context, present: present)
    }))
    actions.append(TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}))

    var text = i18n("Ayu.Spotify.Info", locale) + "\n\n" + i18n("Ayu.Spotify.StatusLine", locale, ayuGramSpotifyStatusText(locale: locale))
    if let error = spotify.lastError {
        switch error {
        case .notInstalled:
            text += "\n" + i18n("Ayu.Spotify.NotInstalled", locale)
        case let .authorization(reason):
            text += "\n" + i18n("Ayu.Spotify.AuthFailed", locale) + (reason.isEmpty ? "" : " (" + reason + ")")
        case .connection:
            text += "\n" + i18n("Ayu.Spotify.ConnectionFailed", locale)
        }
    }
    present(textAlertController(context: context, title: "Spotify", text: text, actions: actions, actionLayout: .vertical))
}
