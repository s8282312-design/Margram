import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import UndoUI
import SGStrings
import SGSimpleSettings

func ayuProfileCopyText(environment: ProfileActionEnvironment, text: String) {
    guard !text.isEmpty else {
        return
    }
    UIPasteboard.general.string = text
    environment.toast(.copy(text: environment.presentationData.strings.Conversation_TextCopied))
}

func ayuProfileShowFakePhone(environment: ProfileActionEnvironment, number: String) {
    let presentationData = environment.presentationData
    let languageCode = presentationData.strings.baseLanguageCode
    let actionSheet = ActionSheetController(presentationData: presentationData)
    actionSheet.setItemGroups([
        ActionSheetItemGroup(items: [
            ActionSheetTextItem(title: "⚠️ " + i18n("Ayu.FakeNumber.Title", languageCode), font: .large, parseMarkdown: false),
            ActionSheetTextItem(title: i18n("Ayu.FakeNumber.Text", languageCode, AyuGramProfileEntry.formatNumber(number)), parseMarkdown: false)
        ]),
        ActionSheetItemGroup(items: [
            ActionSheetButtonItem(title: presentationData.strings.Common_Close, color: .accent, action: { [weak actionSheet] in
                actionSheet?.dismissAnimated()
            })
        ])
    ])
    environment.present(actionSheet, in: .window(.root))
}
