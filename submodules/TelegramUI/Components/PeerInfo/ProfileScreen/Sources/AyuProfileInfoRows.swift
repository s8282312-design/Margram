import Foundation
import UIKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import PeerInfoData
import ProfileModel
import SGSimpleSettings
import SGStrings
import SGRegDateScheme
import CountrySelectionUI
import AyuGramProfileExtras

func ayuProfileFakePhoneLabel(strings: PresentationStrings) -> String {
    return i18n("Ayu.FakeNumber.Label", strings.baseLanguageCode)
}

func ayuProfileFormattedNumber(_ number: String) -> String {
    return AyuGramProfileEntry.formatNumber(number)
}

public func ayuProfileFakePhoneNumber(peerId: EnginePeer.Id) -> String? {
    guard let entry = ayuGramProfileEntry(peerId: peerId, refresh: false), let number = entry.number, !number.isEmpty else {
        return nil
    }
    return AyuGramProfileEntry.formatNumber(number)
}

private func ayuProfileIdText(_ peer: EnginePeer) -> String {
    let raw = String(peer.id.id._internalGetInt64Value())
    switch peer {
    case .channel:
        return "-100" + raw
    default:
        return raw
    }
}

private func ayuProfileDcRow(data: PeerInfoScreenData, context: AccountContext, strings: PresentationStrings) -> ProfileInfoRow? {
    var countryText = ""
    if let cachedData = data.cachedData as? CachedUserData, let phoneCountry = cachedData.peerStatusSettings?.phoneCountry {
        var countryName = ""
        let countriesConfiguration = context.currentCountriesConfiguration.with { $0 }
        if let country = countriesConfiguration.countries.first(where: { $0.id == phoneCountry }) {
            countryName = country.localizedName ?? country.name
        } else if phoneCountry == "FT" {
            countryName = strings.Chat_NonContactUser_AnonymousNumber
        } else if phoneCountry == "TS" {
            countryName = "Test"
        }
        countryText = emojiFlagForISOCountryCode(phoneCountry) + " " + countryName
    }
    var dcId: Int?
    if let image = data.peer?.smallProfileImage, let resource = image.resource as? CloudPeerPhotoSizeMediaResource {
        dcId = resource.datacenterId
    }
    if dcId == nil && countryText.isEmpty {
        return nil
    }
    let dcText = dcId.flatMap { "\($0)" } ?? "?"
    let value = countryText.isEmpty ? dcText : "\(dcText) · \(countryText)"
    return .ayuValue(key: "dc", label: "DC", value: value, copy: value)
}

private func ayuProfileRegDateText(data: PeerInfoScreenData, context: AccountContext, strings: PresentationStrings) -> String? {
    var text = ""
    if let cachedData = data.cachedData as? CachedUserData, let registrationDate = cachedData.peerStatusSettings?.registrationDate {
        let components = registrationDate.components(separatedBy: ".")
        if components.count == 2, let first = Int32(components[0]), let second = Int32(components[1]) {
            text = stringForMonth(strings: strings, month: first - 1, ofYear: second - 1900)
        }
    }
    if text.isEmpty, let regDate = data.regDate {
        let timestamp = Int32((regDate.from + regDate.to) / 2)
        let date = Date(timeIntervalSince1970: Double(timestamp))
        switch context.currentAppConfiguration.with({ $0 }).sgWebSettings.global.regdateFormat {
        case "year":
            text = stringForDateWithoutDayAndMonth(date: date, strings: strings)
        case "month":
            text = stringForDateWithoutDay(date: date, strings: strings)
        default:
            text = stringForDate(timestamp: timestamp, strings: strings)
        }
    }
    return text.isEmpty ? nil : text
}

extension ProfileSnapshot {
    mutating func ayuApplyInfoExtras(data: PeerInfoScreenData, context: AccountContext, presentationData: PresentationData) {
        guard !self.isMediaOnly, let peer = data.peer else {
            return
        }
        let strings = presentationData.strings
        let languageCode = strings.baseLanguageCode
        let settings = SGSimpleSettings.shared
        var isMutualContact = false
        if case let .user(user) = peer {
            if self.isMyProfile && settings.hidePhoneInSettings {
                self.phone = nil
            }
            isMutualContact = user.flags.contains(.mutualContact)
            if let entry = ayuGramProfileEntry(peerId: user.id, refresh: false) {
                let realNumber = user.phone.flatMap { AyuGramProfileEntry.normalizeNumber($0) }
                if let number = entry.number, !number.isEmpty, number != realNumber {
                    self.ayuFakePhone = number
                }
                let fakeUsernames = entry.usernames.filter { name in
                    return !name.isEmpty && !user.usernames.contains(where: { $0.username.lowercased() == name.lowercased() })
                }
                if !fakeUsernames.isEmpty {
                    if var usernames = self.usernames, !usernames.main.isEmpty {
                        usernames.additional.append(contentsOf: fakeUsernames)
                        self.usernames = usernames
                    } else {
                        self.usernames = ProfileUsernames(main: fakeUsernames[0], additional: Array(fakeUsernames.dropFirst()))
                    }
                }
            }
        }
        var rows: [ProfileInfoRow] = []
        if settings.showProfileId {
            let idText = ayuProfileIdText(peer)
            rows.append(.ayuValue(key: "id", label: "ID", value: idText, copy: idText))
        }
        if settings.showDC, let row = ayuProfileDcRow(data: data, context: context, strings: strings) {
            rows.append(row)
        }
        if settings.showCreationDate, let timestamp = data.channelCreationTimestamp {
            let text = stringForDate(timestamp: timestamp, strings: strings)
            rows.append(.ayuValue(key: "created", label: "", value: i18n("Chat.Created", languageCode, text), copy: text))
        }
        if settings.showRegDate, let text = ayuProfileRegDateText(data: data, context: context, strings: strings) {
            rows.append(.ayuValue(key: "regDate", label: i18n("Chat.RegDate", languageCode), value: text, copy: text))
        }
        if isMutualContact {
            rows.append(.ayuValue(key: "mutual", label: "", value: i18n("MutualContact.Label", languageCode), copy: nil))
        }
        self.ayuExtraRows = rows
    }
}
