import Foundation
import UIKit
import PhotosUI
import QuickLook

// UIKit editors embedded by the Telegram settings screen; no account/network API.
final class LocalDemoForm: UITableViewController, QLPreviewControllerDataSource {
    var chat: LocalDemoChat
    var message: LocalDemoMessage?
    let store: LocalDemoStore
    let ru: Bool
    var save: ((LocalDemoChat, LocalDemoMessage?) -> Bool)?
    var close: (() -> Void)?
    private var previewURL: URL?
    private var closed = false
    private let namesRU = ["Имя", "Фамилия", "Локальный username", "Локальный ID", "Описание", "Статус"]
    private let namesEN = ["First Name", "Last Name", "Local Username", "Local ID", "About", "Status"]
    init(chat: LocalDemoChat, message: LocalDemoMessage?, store: LocalDemoStore, ru: Bool) {
        self.chat = chat; self.message = message; self.store = store; self.ru = ru
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Локальный чат" : "Local Chat"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(commit))
    }
    @objc private func cancel() { closed = true; store.cleanup(); close?() }
    @objc private func commit() {
        view.endEditing(true)
        if message == nil && chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { showError(ru ? "Введите имя собеседника" : "Enter a name"); return }
        if let message, message.text.isEmpty && message.attachment == nil { showError(ru ? "Добавьте текст или медиа" : "Add text or media"); return }
        if save?(chat, message) == true { closed = true; close?() }
    }
    func showError(_ text: String) {
        let alert = UIAlertController(title: ru ? "Локальный чат" : "Local Chat", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default)); present(alert, animated: true)
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { message == nil ? 8 : 9 }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let row = indexPath.row
        if message == nil {
            if row < 6 {
                let values = [chat.firstName, chat.lastName, chat.username, chat.displayId, chat.bio, chat.status]
                let field = UITextField(); field.placeholder = (ru ? namesRU : namesEN)[row]; field.text = values[row]
                field.tag = row; field.autocorrectionType = .no; field.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
                field.frame = cell.contentView.bounds.insetBy(dx: 16, dy: 4); field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cell.contentView.addSubview(field)
            } else {
                cell.textLabel?.text = row == 6 ? (ru ? "Фотография профиля" : "Profile Photo") : (ru ? "Удалить фотографию" : "Remove Photo")
                if row == 6, let token = chat.avatar, let url = try? store.file(token) { cell.imageView?.image = UIImage(contentsOfFile: url.path) }
            }
        } else {
            switch row {
            case 0:
                let field = UITextView(); field.text = message?.text; field.font = .systemFont(ofSize: 17); field.backgroundColor = .clear
                field.frame = CGRect(x: 12, y: 4, width: tableView.bounds.width - 56, height: 112); field.autoresizingMask = .flexibleWidth
                field.delegate = self; cell.contentView.addSubview(field)
            case 1, 2:
                cell.textLabel?.text = row == 1 ? (ru ? "Исходящее" : "Outgoing") : (ru ? "Прочитано" : "Read")
                let toggle = UISwitch(); toggle.tag = row; toggle.isOn = row == 1 ? message!.outgoing : message!.read
                toggle.addTarget(self, action: #selector(toggleChanged(_:)), for: .valueChanged); cell.accessoryView = toggle
            case 3:
                let picker = UIDatePicker(); picker.datePickerMode = .dateAndTime; picker.date = message!.date
                picker.minimumDate = Date(timeIntervalSince1970: 0)
                picker.maximumDate = Date(timeIntervalSince1970: TimeInterval(Int32.max))
                if #available(iOS 13.4, *) { picker.preferredDatePickerStyle = .compact }
                picker.addTarget(self, action: #selector(dateChanged(_:)), for: .valueChanged)
                cell.textLabel?.text = ru ? "Дата и время" : "Date and Time"; cell.accessoryView = picker
            case 4:
                cell.textLabel?.text = ru ? "Ответ на сообщение" : "Reply to Message"
                cell.detailTextLabel?.text = chat.messages.first(where: { $0.id == message?.replyTo })?.text
            case 5:
                let field = UITextField(); field.placeholder = ru ? "Реакция (эмодзи)" : "Reaction (emoji)"; field.text = message?.reaction
                field.tag = 6; field.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
                field.frame = cell.contentView.bounds.insetBy(dx: 16, dy: 4); field.autoresizingMask = [.flexibleWidth, .flexibleHeight]; cell.contentView.addSubview(field)
            case 6: cell.textLabel?.text = ru ? "Фото или видео из галереи" : "Photo or Video from Gallery"
            case 7: cell.textLabel?.text = ru ? "Просмотреть медиа" : "View Media"
            default: cell.textLabel?.text = ru ? "Удалить медиа" : "Remove Media"
            }
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { message != nil && indexPath.row == 0 ? 120 : 54 }
    @objc private func fieldChanged(_ field: UITextField) {
        let text = String((field.text ?? "").prefix(field.tag == 4 ? 1000 : 256))
        switch field.tag { case 0: chat.firstName = text; case 1: chat.lastName = text; case 2: chat.username = text; case 3: chat.displayId = text; case 4: chat.bio = text; case 5: chat.status = text; default: message?.reaction = String(text.prefix(4)) }
    }
    @objc private func toggleChanged(_ toggle: UISwitch) { if toggle.tag == 1 { message?.outgoing = toggle.isOn } else { message?.read = toggle.isOn } }
    @objc private func dateChanged(_ picker: UIDatePicker) { message?.date = picker.date }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = indexPath.row
        if message == nil {
            if row == 6 { pickMedia() }
            if row == 7 { chat.avatar = nil; tableView.reloadData() }
        } else {
            if row == 4 {
                let alert = UIAlertController(title: ru ? "Ответ" : "Reply", message: nil, preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: ru ? "Без ответа" : "No Reply", style: .default, handler: { _ in self.message?.replyTo = nil; self.tableView.reloadData() }))
                for item in chat.messages.suffix(50) where item.id != message?.id {
                    alert.addAction(UIAlertAction(title: String(item.text.prefix(50)), style: .default, handler: { _ in self.message?.replyTo = item.id; self.tableView.reloadData() }))
                }
                alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
                alert.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath)
                present(alert, animated: true)
            }
            if row == 6 { pickMedia() }
            if row == 7, let token = message?.attachment, let url = try? store.file(token) {
                previewURL = url; let preview = QLPreviewController(); preview.dataSource = self; present(preview, animated: true)
            }
            if row == 8 { message?.attachment = nil; tableView.reloadData() }
        }
    }
    private func pickMedia() {
        if #available(iOS 14.0, *) {
            var config = PHPickerConfiguration(); config.selectionLimit = 1
            config.filter = message == nil ? .images : .any(of: [.images, .videos])
            let picker = PHPickerViewController(configuration: config); picker.delegate = self; present(picker, animated: true)
        } else { showError(ru ? "Выбор медиа доступен с iOS 14" : "Media selection requires iOS 14") }
    }
    @available(iOS 14.0, *)
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let video = message != nil && provider.hasItemConformingToTypeIdentifier("public.movie")
        provider.loadFileRepresentation(forTypeIdentifier: video ? "public.movie" : "public.image") { [weak self] url, error in
            guard let self else { return }
            guard let url, error == nil else { DispatchQueue.main.async { self.showError(self.ru ? "Не удалось прочитать медиа" : "Could not read media") }; return }
            // The provider's temporary file is valid only during this callback.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (video ? ".mov" : ".jpg"))
            do { try FileManager.default.copyItem(at: url, to: copy) }
            catch { DispatchQueue.main.async { self.showError(self.ru ? "Не удалось скопировать медиа" : "Could not copy media") }; return }
            DispatchQueue.main.async {
                defer { try? FileManager.default.removeItem(at: copy) }
                guard !self.closed else { return }
                do {
                    let token = try self.store.importFile(copy, ext: video ? "mov" : "jpg")
                    if self.message != nil {
                        self.message?.attachment = token; self.message?.video = video
                        if !video, let image = UIImage(contentsOfFile: copy.path) { self.message?.width = Int32(min(16000, image.size.width)); self.message?.height = Int32(min(16000, image.size.height)) }
                    } else { self.chat.avatar = token }
                    self.tableView.reloadData()
                } catch { self.showError(self.ru ? "Не удалось сохранить медиа (до 200 МБ)" : "Could not save media (up to 200 MB)") }
            }
        }
    }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewURL == nil ? 0 : 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { return previewURL! as NSURL }
}
extension LocalDemoForm: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { message?.text = String(textView.text.prefix(16000)) }
}

@available(iOS 14.0, *)
extension LocalDemoForm: PHPickerViewControllerDelegate {}
