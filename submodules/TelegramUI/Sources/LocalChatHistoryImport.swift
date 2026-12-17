import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import LegacyUI
import TelegramPresentationData

private func encodeLocalHistory(_ value: PostboxCoding) -> Data {
    let encoder = PostboxEncoder(); encoder.encodeRootObject(value); return encoder.makeData()
}

struct LocalChatHistoryDestination {
    let store: LocalDemoStore
    let snapshot: () -> LocalDemoChat?
    let transfersReservations: Bool
    let save: ([LocalDemoMessage], [String]) throws -> Void
}

// One staged, cancellable import per destination. Files are reserved until the
// single atomic store update succeeds; cancel/failure leaves history untouched.
final class LocalChatHistoryImport {
    private let context: AccountContext
    private let destination: LocalChatHistoryDestination
    private let store: LocalDemoStore
    private let peer: PeerId
    private let count: Int?
    private let lightweight: Bool
    private let request = MetaDisposable()
    private let fetch = MetaDisposable()
    private var records: [(Message, LocalDemoMessage)] = []
    private var tokens: [String] = []
    private var seen = Set<Int32>()
    private var scanned = 0
    private var skipped = 0
    private var missing = 0
    private var stopped = false
    var changed: (String) -> Void = { _ in }
    var finished: () -> Void = {}
    private var ru: Bool { context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") } }
    init(context: AccountContext, destination: LocalChatHistoryDestination, peer: PeerId, count: Int?, lightweight: Bool) {
        self.context = context; self.destination = destination; self.store = destination.store; self.peer = peer; self.count = count; self.lightweight = lightweight
        seen = Set(destination.snapshot()?.messages.filter { $0.importedPeer == peer.toInt64() }.compactMap(\.importedMessage) ?? [])
    }
    deinit { request.dispose(); fetch.dispose(); store.releaseFiles(tokens) }
    func cancel() {
        guard !stopped else { return }; stopped = true
        request.set(nil); fetch.set(nil); store.releaseFiles(tokens); tokens = []
        finished()
    }
    func start() { page(0) }
    private func end(_ text: String) { changed(text); cancel() }
    private func page(_ offset: Int32) {
        guard !stopped, destination.snapshot() != nil else { cancel(); return }
        changed(ru ? "Читаем историю… \(scanned)" : "Reading history… \(scanned)")
        request.set((localHistoryPage(account: context.account, peerId: peer, offset: offset) |> deliverOnMainQueue).start(next: { [weak self] page in
            guard let self, !self.stopped else { return }
            let capacity = 5000 - (self.destination.snapshot()?.messages.count ?? 0)
            if offset == 0, self.count == nil, page.total > capacity {
                self.end(self.ru ? "В истории \(page.total) записей. Доступно \(capacity) мест (предел 5000). Выберите количество; полный импорт не выполнен." : "History has \(page.total) records; \(capacity) slots remain (limit 5000). Select a count; full import was not performed."); return
            }
            let selected = page.messages.sorted { $0.id.id > $1.id.id }.prefix(max(0, (self.count ?? Int.max) - self.scanned))
            self.scanned += selected.count
            for message in selected {
                guard self.seen.insert(message.id.id).inserted else { continue }
                guard !message.flags.contains(.CopyProtected), !message.attributes.contains(where: { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }), !message.media.contains(where: { $0 is TelegramMediaAction }) else { self.skipped += 1; continue }
                var record = LocalDemoMessage()
                record.text = message.text; record.outgoing = !message.flags.contains(.Incoming)
                record.date = Date(timeIntervalSince1970: TimeInterval(message.timestamp)); record.read = true
                record.importedPeer = self.peer.toInt64(); record.importedMessage = message.id.id
                if let entities = message.attributes.first(where: { $0 is TextEntitiesMessageAttribute }) { record.entityData = encodeLocalHistory(entities) }
                self.records.append((message, record))
            }
            guard self.records.count <= capacity else { self.end(self.ru ? "Недостаточно места в переписке. Импорт отменён." : "Not enough message slots. Import cancelled."); return }
            if self.count.map({ self.scanned >= $0 }) == true || page.messages.isEmpty || page.nextOffset == nil {
                self.copyMessage(0)
            } else if let next = page.nextOffset, next > 0, offset == 0 || next < offset {
                self.page(next)
            } else { self.copyMessage(0) }
        }, error: { [weak self] _ in
            guard let self else { return }; self.end(self.ru ? "Не удалось прочитать историю. Изменения не сохранены." : "Could not read history. No changes were saved.")
        }))
    }
    private func copyMessage(_ index: Int) {
        guard !stopped, destination.snapshot() != nil else { cancel(); return }
        guard index < records.count else { commit(); return }
        changed(ru ? "Сохраняем: \(index + 1) из \(records.count)" : "Saving: \(index + 1) of \(records.count)")
        let message = records[index].0
        let media = message.media.filter { $0 is TelegramMediaImage || $0 is TelegramMediaFile }
        let inline = Array(message.associatedMedia.values).filter { $0 is TelegramMediaFile }
        let tokenStart = tokens.count
        copyMedia(media + inline, message: message, output: []) { [weak self] result in
            guard let self, !self.stopped else { return }
            self.records[index].1.mediaData = Array(result.prefix(media.count)).compactMap { $0.map(encodeLocalHistory) }
            self.records[index].1.inlineMediaData = Array(result.dropFirst(media.count)).compactMap { $0.map(encodeLocalHistory) }
            self.records[index].1.attachments = Array(self.tokens.dropFirst(tokenStart))
            self.records[index].1.lightweightMedia = self.lightweight && media.contains { ($0 as? TelegramMediaFile)?.isSticker != true && ($0 as? TelegramMediaFile)?.isCustomEmoji != true }
            if result.contains(where: { $0 == nil }) { self.missing += 1 }
            if self.records[index].1.text.isEmpty && (self.records[index].1.mediaData ?? []).isEmpty {
                self.records[index].1.text = self.ru ? "Вложение недоступно" : "Attachment unavailable"
            }
            // Yield between records, including all-text histories.
            DispatchQueue.main.async { [weak self] in self?.copyMessage(index + 1) }
        }
    }
    private func copyMedia(_ remaining: [Media], message: Message, output: [Media?], done: @escaping ([Media?]) -> Void) {
        guard !stopped else { return }
        guard let media = remaining.first else { done(output); return }
        let resource: TelegramMediaResource
        if let file = media as? TelegramMediaFile { resource = file.resource }
        else if let image = media as? TelegramMediaImage, let rep = image.representations.max(by: { $0.dimensions.width < $1.dimensions.width }) { resource = rep.resource }
        else { copyMedia(Array(remaining.dropFirst()), message: message, output: output + [nil], done: done); return }
        if lightweight, (media as? TelegramMediaFile)?.isSticker != true, (media as? TelegramMediaFile)?.isCustomEmoji != true {
            // Download previews only. This branch never requests file.resource.
            let store = self.store
            request.set(localChatLightweightMedia(context: context, store: store, media: media, message: message).start(next: { [weak self, store] result in
                let (value, files) = result
                guard let self, !self.stopped else { store.releaseFiles(files); return }
                self.tokens.append(contentsOf: files)
                DispatchQueue.main.async { [weak self] in self?.copyMedia(Array(remaining.dropFirst()), message: message, output: output + [value], done: done) }
            }))
            return
        }
        fetch.set(fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .other, userContentType: .other, reference: .media(media: .message(message: MessageReference(message), media: media), resource: resource)).start())
        request.set((context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> map { Optional($0.path) } |> take(1) |> timeout(60, queue: .mainQueue(), alternate: .single(nil)) |> deliverOnMainQueue).start(next: { [weak self] path in
            guard let self, !self.stopped else { return }
            self.fetch.set(nil)
            var value: Media?
            if let path, let token = try? self.store.importFile(URL(fileURLWithPath: path), ext: media is TelegramMediaImage ? "jpg" : "bin", reserve: true), let url = try? self.store.file(token) {
                self.tokens.append(token)
                let local = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: LocalDemoStore.resourceNumber(token))
                if let file = media as? TelegramMediaFile { value = file.withUpdatedResource(local).withUpdatedPreviewRepresentations([]) }
                else if let image = media as? TelegramMediaImage, let rep = image.representations.max(by: { $0.dimensions.width < $1.dimensions.width }) {
                    value = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: LocalDemoStore.resourceNumber(token)), representations: [TelegramMediaImageRepresentation(dimensions: rep.dimensions, resource: local, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)], immediateThumbnailData: image.immediateThumbnailData, reference: nil, partialReference: nil, flags: [])
                }
            }
            DispatchQueue.main.async { [weak self] in self?.copyMedia(Array(remaining.dropFirst()), message: message, output: output + [value], done: done) }
        }))
    }
    private func commit() {
        guard let chat = destination.snapshot() else { cancel(); return }
        var replies = Dictionary(uniqueKeysWithValues: chat.messages.filter { $0.importedPeer == peer.toInt64() }.compactMap { value in value.importedMessage.map { ($0, value.id) } })
        for (_, value) in records { if let id = value.importedMessage { replies[id] = value.id } }
        var values: [LocalDemoMessage] = []
        for (message, original) in records {
            var value = original
            if let reply = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first, reply.messageId.peerId == peer { value.replyTo = replies[reply.messageId.id] }
            values.append(value)
        }
        do {
            try destination.save(values, tokens)
            if destination.transfersReservations { tokens = [] }
            end(ru ? "Импортировано: \(values.count). Пропущено защищённых/служебных: \(skipped). Без вложений: \(missing)." : "Imported: \(values.count). Protected/service items skipped: \(skipped). Missing attachments: \(missing).")
        } catch { end(ru ? "Не удалось сохранить импорт. Переписка не изменена." : "Could not save import. Conversation unchanged.") }
    }
}

private final class LocalHistoryImportForm: UITableViewController {
    let ru: Bool
    let count = UITextField()
    let all = UISwitch()
    let lightweight = UISwitch()
    let consent = UISwitch()
    let status = UILabel()
    var close: (() -> Void)?
    var run: ((Int?, Bool) -> Void)?
    var cancelImport: (() -> Void)?
    init(russian: Bool) { ru = russian; super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { cancelImport?() }
    override func viewDidLoad() {
        super.viewDidLoad(); title = ru ? "Импортировать переписку" : "Import Conversation"
        count.keyboardType = .numberPad; count.text = "100"; count.textAlignment = .right
        status.numberOfLines = 0; status.text = ru ? "До 5000 сообщений. Лёгкие вложения: уменьшенные фото, для видео — один кадр с исходной длительностью без звука и скачивания оригинала. Файлы без превью остаются недоступными; стикеры сохраняются полностью. Защищённые и исчезающие записи пропускаются. Импорт не отмечает сообщения прочитанными." : "Up to 5000 messages. Lightweight attachments use smaller photos and one still frame with the original video duration, without audio or downloading the original. Files without previews remain unavailable; stickers are saved in full. Protected and disappearing items are skipped. Import does not mark messages read."
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: ru ? "Импорт" : "Import", style: .done, target: self, action: #selector(start))
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        all.addTarget(self, action: #selector(toggle), for: .valueChanged)
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 5 }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil); cell.selectionStyle = .none; cell.textLabel?.numberOfLines = 0
        switch indexPath.row {
        case 0: cell.textLabel?.text = ru ? "Последних сообщений" : "Recent Messages"; count.frame = CGRect(x: 0, y: 0, width: 70, height: 40); cell.accessoryView = count
        case 1: cell.textLabel?.text = ru ? "Вся переписка" : "Entire Conversation"; cell.accessoryView = all
        case 2: cell.textLabel?.text = ru ? "Лёгкие вложения" : "Lightweight Attachments"; cell.accessoryView = lightweight
        case 3: cell.textLabel?.text = ru ? "У меня есть согласие участников на локальное копирование переписки и вложений." : "I have participants’ consent to copy this conversation and attachments locally."; cell.accessoryView = consent
        default: cell.textLabel?.text = status.text
        }
        return cell
    }
    @objc private func toggle() { count.isEnabled = !all.isOn }
    @objc private func start() {
        guard consent.isOn, all.isOn || Int(count.text ?? "").map({ (1...5000).contains($0) }) == true else {
            let alert = UIAlertController(title: nil, message: ru ? "Подтвердите согласие и выберите количество от 1 до 5000." : "Confirm consent and choose 1–5000 messages.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default, handler: nil)); present(alert, animated: true); return
        }
        view.endEditing(true); navigationItem.rightBarButtonItem?.isEnabled = false
        count.isEnabled = false; all.isEnabled = false; consent.isEnabled = false; lightweight.isEnabled = false
        run?(all.isOn ? nil : Int(count.text ?? ""), lightweight.isOn)
    }
    @objc private func cancel() { close?() }
    func update(_ text: String) { status.text = text; tableView.reloadRows(at: [IndexPath(row: 4, section: 0)], with: .none) }
}

func localChatImportHistory(context: AccountContext, contents: LocalChatContents, controller: ViewController) {
    guard contents.historyImporter == nil else { return }
    let destination = LocalChatHistoryDestination(store: contents.store, snapshot: { [weak contents] in contents?.chat }, transfersReservations: false, save: { [weak contents] values, _ in
        guard let contents, var chat = contents.chat else { throw CocoaError(.fileNoSuchFile) }
        try chat.appendImportedMessages(values)
        try contents.store.update { chats in if let index = chats.firstIndex(where: { $0.id == contents.id }) { chats[index].messages = chat.messages } }
    })
    localChatImportHistory(context: context, destination: destination, controller: controller, activeChanged: { [weak contents] in contents?.historyImporter = $0 })
}

func localChatImportHistory(context: AccountContext, destination: LocalChatHistoryDestination, controller: ViewController, activeChanged: @escaping (LocalChatHistoryImport?) -> Void, sourceSelected: ((EnginePeer) -> Void)? = nil) {
    let data = context.sharedContext.currentPresentationData.with { $0 }; let ru = data.strings.baseLanguageCode.hasPrefix("ru")
    let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.onlyPrivateChats, .excludeSecretChats, .doNotSearchMessages], hasGlobalSearch: false, title: ru ? "Исходный чат" : "Source Chat"))
    picker.peerSelected = { [weak picker, weak controller] peer, _ in
        guard let controller, peer.id.namespace == Namespaces.Peer.CloudUser else { return }
        sourceSelected?(peer)
        let _ = (picker?.navigationController as? NavigationController)?.popViewController(animated: true)
        let form = LocalHistoryImportForm(russian: ru)
        form.overrideUserInterfaceStyle = data.theme.overallDarkAppearance ? .dark : .light
        let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
        form.close = { [weak legacy, weak form] in form?.cancelImport?(); legacy?.dismiss() }
        form.run = { [weak form] count, lightweight in
            guard let form, form.cancelImport == nil else { return }
            let importer = LocalChatHistoryImport(context: context, destination: destination, peer: peer.id, count: count, lightweight: lightweight)
            activeChanged(importer)
            form.cancelImport = { [weak importer] in importer?.cancel() }
            let forwardProgress = importer.changed
            importer.changed = { [weak form] text in forwardProgress(text); form?.update(text) }
            importer.finished = { [weak form] in form?.cancelImport = nil; activeChanged(nil) }
            importer.start()
        }
        legacy.bind(controller: UINavigationController(rootViewController: form)); controller.present(legacy, in: .window(.root))
    }
    controller.push(picker)
}
