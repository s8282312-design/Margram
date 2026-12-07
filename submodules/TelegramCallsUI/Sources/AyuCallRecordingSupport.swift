import Foundation
import UIKit
import Display
import TelegramCore
import AccountContext
import TelegramPresentationData
import TelegramVoip
import PresentationDataUtils

func ayuCallRecordingAlert(sharedContext: SharedAccountContext, strings: PresentationStrings, forceTheme: PresentationTheme? = nil, start: @escaping (Bool) -> Void) -> ViewController {
    let code = strings.baseLanguageCode
    let russian = code == "ru" || code == "be"
    let ukrainian = code == "uk"
    let title = ukrainian ? "Запис дзвінка" : (russian ? "Запись звонка" : "Record call")
    let text = ukrainian ? "Запис розмови без згоди співрозмовників у багатьох країнах незаконний. Попередьте їх. Сигнал на початку запису почують усі. Запис збережеться в Обраному." : (russian ? "Запись разговора без согласия собеседников во многих странах незаконна. Предупредите их. Сигнал в начале записи услышат все. Запись сохранится в Избранном." : "Recording a conversation without the other people's consent is illegal in many countries. Let them know. Everyone hears the beep at the start. The recording is saved to Saved Messages.")
    let withBeep = ukrainian ? "Записувати із сигналом" : (russian ? "Записывать с сигналом" : "Record with a beep")
    let withoutBeep = ukrainian ? "Записувати без сигналу" : (russian ? "Записывать без сигнала" : "Record without a beep")
    return textAlertController(sharedContext: sharedContext, forceTheme: forceTheme, title: title, text: text, actions: [
        TextAlertAction(type: .defaultAction, title: withBeep, action: {
            start(true)
        }),
        TextAlertAction(type: .genericAction, title: withoutBeep, action: {
            start(false)
        }),
        TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {})
    ])
}

func ayuCallRecordingMenuTitle(strings: PresentationStrings) -> String {
    let code = strings.baseLanguageCode
    if AyuCallRecording.isRecording {
        return code == "uk" ? "Зупинити запис на телефон" : ((code == "ru" || code == "be") ? "Остановить запись на телефон" : "Stop recording on this phone")
    }
    return code == "uk" ? "Записати на телефон" : ((code == "ru" || code == "be") ? "Записать на телефон" : "Record on this phone")
}

func ayuFinishCallRecording(context: AccountContext, peerTitle: String, languageCode code: String) {
    AyuCallRecording.stop(completion: { url, duration in
        guard let url else {
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm"
        let stamp = formatter.string(from: Date())
        let label = code == "uk" ? "Запис дзвінка" : ((code == "ru" || code == "be") ? "Запись звонка" : "Call recording")
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
        let id = Int64.random(in: Int64.min ... Int64.max)
        let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: LocalFileReferenceMediaResource(localFilePath: url.path, randomId: id), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "audio/mp4", size: size, attributes: [.FileName(fileName: url.lastPathComponent), .Audio(isVoice: false, duration: Int(duration.rounded()), title: peerTitle.isEmpty ? label : label + " · " + peerTitle, performer: stamp, waveform: nil)], alternativeRepresentations: [])
        let caption = label + (peerTitle.isEmpty ? "" : " · " + peerTitle) + " · " + stamp
        let _ = enqueueMessages(account: context.account, peerId: context.account.peerId, messages: [.message(text: caption, attributes: [], inlineStickers: [:], mediaReference: .standalone(media: file), threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])]).startStandalone()
    })
}
