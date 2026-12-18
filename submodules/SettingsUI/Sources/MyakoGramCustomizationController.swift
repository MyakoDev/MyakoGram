import Foundation
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramPresentationData
import AccountContext

func myakoGramCustomizationController(context: AccountContext, openSnow: @escaping () -> Void) -> ViewController {
    return MyakoGramCustomizationController(context: context, mode: .root, openSnow: openSnow)
}

private enum MyakoGramCustomizationMode: Equatable { case root, background, effects, fonts }

private final class MyakoGramCustomizationController: ViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let context: AccountContext
    private let mode: MyakoGramCustomizationMode
    private let openSnow: () -> Void
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let backgroundPreview = MyakoGramChatListBackgroundView(frame: .zero)
    private var data: PresentationData
    private var disposable: Disposable?
    private var selectedInterface: String
    private var selectedMessages: String
    private var importing = false

    init(context: AccountContext, mode: MyakoGramCustomizationMode, openSnow: @escaping () -> Void) {
        self.context = context; self.mode = mode; self.openSnow = openSnow
        data = context.sharedContext.currentPresentationData.with { $0 }
        selectedInterface = MyakoGramAppearance.shared.settings.interfaceFont
        selectedMessages = MyakoGramAppearance.shared.settings.messageFont
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationTheme: data.theme, presentationStrings: data.strings, style: .glass))
        self._hasGlassStyle = true
        table.dataSource = self; table.delegate = self
        table.contentInsetAdjustmentBehavior = .never
        disposable = (context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else { return }
            self.data = value
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationTheme: value.theme, presentationStrings: value.strings, style: .glass), transition: .immediate)
            if self.isViewLoaded { self.refresh() }
        })
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { disposable?.dispose() }

    private func tr(_ ru: String, _ en: String) -> String {
        let code = data.strings.primaryComponent.languageCode.lowercased()
        return code.hasPrefix("ru") || (!code.hasPrefix("en") && data.strings.baseLanguageCode.lowercased().hasPrefix("ru")) ? ru : en
    }
    private var choices: [(id: String, name: String)] {
        return [("system", tr("Стандартный", "Default")), ("monocraft", "Monocraft")] + MyakoGramAppearance.shared.settings.fonts.map { ($0.id, $0.name) }
    }
    override func loadDisplayNode() {
        super.loadDisplayNode()
        displayNode = ASDisplayNode()
        displayNode.view.addSubview(table)
        refresh()
    }
    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = navigationLayout(layout: layout).navigationFrame.maxY
        table.frame = CGRect(x: 0, y: top, width: layout.size.width, height: max(0, layout.size.height - top))
        table.contentInset = UIEdgeInsets(top: 0, left: layout.safeInsets.left, bottom: layout.intrinsicInsets.bottom, right: layout.safeInsets.right)
        table.verticalScrollIndicatorInsets = table.contentInset
        table.horizontalScrollIndicatorInsets = table.contentInset
    }
    private func refresh() {
        let theme = data.theme
        displayNode.backgroundColor = theme.list.blocksBackgroundColor
        table.backgroundColor = theme.list.blocksBackgroundColor
        table.separatorColor = theme.list.itemBlocksSeparatorColor
        table.tintColor = theme.list.itemAccentColor
        backgroundPreview.update(dark: theme.overallDarkAppearance, baseColor: theme.chatList.backgroundColor)
        if mode == .background { backgroundPreview.isHidden = false }
        switch mode {
        case .root: navigationItem.title = tr("Кастомизация", "Customization")
        case .background: navigationItem.title = tr("Фон списка чатов", "Chat List Background")
        case .effects: navigationItem.title = tr("Визуальные эффекты", "Visual Effects")
        case .fonts:
            navigationItem.title = tr("Шрифты", "Fonts")
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: tr("Применить", "Apply"), style: .done, target: self, action: #selector(applyFonts))
            navigationItem.rightBarButtonItem?.isEnabled = !importing && (selectedInterface != MyakoGramAppearance.shared.settings.interfaceFont || selectedMessages != MyakoGramAppearance.shared.settings.messageFont)
        }
        table.reloadData()
    }
    func numberOfSections(in tableView: UITableView) -> Int {
        switch mode { case .root, .effects: return 1; case .background, .fonts: return 4 }
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch mode {
        case .root: return 3
        case .effects: return 1
        case .background: return section == 0 || section == 2 ? 1 : 2
        case .fonts: return section == 0 ? 1 : (section == 3 ? 3 : choices.count)
        }
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 && (mode == .background || mode == .fonts) { return tr("Предпросмотр", "Preview") }
        if mode == .fonts { if section == 1 { return tr("Интерфейс", "Interface") }; if section == 2 { return tr("Сообщения", "Messages") } }
        return nil
    }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if mode == .background && section == 1 { return tr("Размытие смягчает детали фотографии. Непрозрачность регулирует видимость фото на фоне текущей темы.", "Blur softens photo details. Opacity controls how much of the photo shows over the current theme.") }
        if mode == .background && section == 2 { return tr("Это же фото и размытие в личных переписках, только на этом устройстве. После отключения вернутся прежние обои чатов.", "Use the same photo and blur in private conversations on this device only. Turn off to restore previous chat wallpapers.") }
        if mode == .fonts && section == 3 { return tr("TTF и OTF до 5 МБ, до 8 импортированных шрифтов. Предпросмотр не меняет оформление до нажатия «Применить». Для отсутствующих символов используется системная подстановка. Monocraft: SIL OFL 1.1.", "TTF and OTF up to 5 MB; up to 8 imported fonts. Preview does not change appearance until Apply. Missing glyphs use system fallback. Monocraft: SIL OFL 1.1.") }
        return nil
    }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if mode == .background && indexPath.section == 0 { return 188 }
        if mode == .background && indexPath.section == 1 { return 80 }
        if mode == .fonts && indexPath.section == 0 { return 122 }
        return 52
    }
    func tableView(_ tableView: UITableView, cellForRowAt index: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = data.theme.list.itemBlocksBackgroundColor
        cell.textLabel?.textColor = data.theme.list.itemPrimaryTextColor
        cell.textLabel?.font = Font.regular(16)
        cell.detailTextLabel?.textColor = data.theme.list.itemSecondaryTextColor
        cell.detailTextLabel?.font = Font.regular(14)
        if index.section == 0 && (mode == .background || mode == .fonts) {
            cell.selectionStyle = .none
            if mode == .background {
                backgroundPreview.removeFromSuperview()
                cell.contentView.addSubview(backgroundPreview)
                backgroundPreview.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([backgroundPreview.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 12), backgroundPreview.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -12), backgroundPreview.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10), backgroundPreview.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10)])
                backgroundPreview.layer.cornerRadius = 12
                backgroundPreview.update(dark: data.theme.overallDarkAppearance, baseColor: data.theme.chatList.backgroundColor)
                backgroundPreview.isHidden = false
                let label = UILabel()
                label.text = tr("Чаты · Новое сообщение", "Chats · New message")
                label.font = Font.medium(16); label.textColor = data.theme.list.itemPrimaryTextColor
                cell.contentView.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: cell.contentView.centerXAnchor), label.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor), label.widthAnchor.constraint(lessThanOrEqualTo: cell.contentView.widthAnchor, constant: -40)])
            } else {
                let interface = UILabel(), message = UILabel()
                interface.text = tr("Интерфейс · MyakoGram", "Interface · MyakoGram")
                message.text = tr("Привет! Hello! 0123456789", "Hello! Привет! 0123456789")
                interface.font = MyakoGramAppearance.shared.font(choice: selectedInterface, size: 16) ?? UIFont.systemFont(ofSize: 16)
                message.font = MyakoGramAppearance.shared.font(choice: selectedMessages, size: 17) ?? UIFont.systemFont(ofSize: 17)
                for (offset, label) in [interface, message].enumerated() {
                    label.textColor = data.theme.list.itemPrimaryTextColor; label.numberOfLines = 2
                    cell.contentView.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
                    NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16), label.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16), label.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: CGFloat(12 + offset * 50)), label.heightAnchor.constraint(equalToConstant: 48)])
                }
            }
            return cell
        }
        switch mode {
        case .root:
            cell.textLabel?.text = [tr("Фон списка чатов", "Chat List Background"), tr("Визуальные эффекты", "Visual Effects"), tr("Шрифты", "Fonts")][index.row]
            cell.accessoryType = .disclosureIndicator
        case .effects:
            cell.textLabel?.text = tr("Падающие снежинки", "Falling Snowflakes"); cell.accessoryType = .disclosureIndicator
        case .background:
            if index.section == 1 {
                let settings = MyakoGramAppearance.shared.settings
                let slider = UISlider(); slider.tag = index.row
                slider.minimumValue = 0; slider.maximumValue = 1
                slider.value = Float(index.row == 0 ? settings.backgroundOpacity : settings.backgroundBlur)
                slider.isEnabled = settings.backgroundFile != nil
                slider.addTarget(self, action: #selector(previewSlider(_:)), for: .valueChanged)
                slider.addTarget(self, action: #selector(saveSlider(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
                cell.textLabel?.text = index.row == 0 ? tr("Непрозрачность фото", "Photo Opacity") : tr("Размытие", "Blur")
                cell.textLabel?.font = Font.regular(14)
                cell.textLabel?.numberOfLines = 2
                let control = UIView(frame: CGRect(x: 0, y: 0, width: 160, height: 40))
                slider.frame = control.bounds; control.addSubview(slider); cell.accessoryView = control
                cell.selectionStyle = .none
            } else if index.section == 2 {
                let settings = MyakoGramAppearance.shared.settings
                let control = UISwitch()
                control.isOn = settings.useBackgroundInChats
                control.isEnabled = settings.backgroundFile != nil
                control.onTintColor = data.theme.list.itemAccentColor
                control.addTarget(self, action: #selector(toggleSharedBackground(_:)), for: .valueChanged)
                cell.textLabel?.text = tr("Единый фон в личных чатах", "Same Background in Private Chats")
                cell.textLabel?.font = Font.regular(14); cell.textLabel?.numberOfLines = 2
                cell.accessoryView = control; cell.selectionStyle = .none
            } else {
                cell.textLabel?.text = index.row == 0 ? tr("Выбрать изображение", "Choose Image") : tr("Вернуть стандартный фон", "Restore Default Background")
                cell.textLabel?.textColor = index.row == 0 ? data.theme.list.itemAccentColor : .systemRed
            }
        case .fonts:
            if index.section == 1 || index.section == 2 {
                let choice = choices[index.row]
                cell.textLabel?.text = choice.name
                cell.accessoryType = choice.id == (index.section == 1 ? selectedInterface : selectedMessages) ? .checkmark : .none
            } else {
                cell.textLabel?.text = [tr("Импортировать TTF / OTF", "Import TTF / OTF"), tr("Вернуть стандартные шрифты", "Restore Default Fonts"), tr("Лицензия Monocraft", "Monocraft License")][index.row]
                cell.textLabel?.textColor = data.theme.list.itemAccentColor
            }
        }
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt index: IndexPath) {
        tableView.deselectRow(at: index, animated: true)
        guard !importing else { return }
        switch mode {
        case .root:
            let next: MyakoGramCustomizationMode = [.background, .effects, .fonts][index.row]
            (navigationController as? NavigationController)?.pushViewController(MyakoGramCustomizationController(context: context, mode: next, openSnow: openSnow))
        case .effects: openSnow()
        case .background:
            guard index.section == 3 else { return }
            if index.row == 0 { chooseImage() } else { MyakoGramAppearance.shared.resetBackground(); refresh() }
        case .fonts:
            if index.section == 1 { selectedInterface = choices[index.row].id; refresh() }
            else if index.section == 2 { selectedMessages = choices[index.row].id; refresh() }
            else if index.section == 3 {
                if index.row == 0 { chooseFont() }
                else if index.row == 1 { selectedInterface = "system"; selectedMessages = "system"; applyFonts() }
                else {
                    let text = Bundle.main.url(forResource: "Monocraft-OFL", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "Monocraft — SIL Open Font License 1.1"
                    (navigationController as? NavigationController)?.pushViewController(MyakoGramFontLicenseController(data: data, text: text))
                }
            }
        }
    }
    @objc private func applyFonts() {
        MyakoGramAppearance.shared.update { $0.interfaceFont = selectedInterface; $0.messageFont = selectedMessages }
        refresh()
    }
    @objc private func previewSlider(_ slider: UISlider) {
        let settings = MyakoGramAppearance.shared.settings
        backgroundPreview.preview(opacity: CGFloat(slider.tag == 0 ? Double(slider.value) : settings.backgroundOpacity), blur: CGFloat(slider.tag == 1 ? Double(slider.value) : settings.backgroundBlur))
    }
    @objc private func saveSlider(_ slider: UISlider) {
        MyakoGramAppearance.shared.update { if slider.tag == 0 { $0.backgroundOpacity = Double(slider.value) } else { $0.backgroundBlur = Double(slider.value) } }
        refresh()
    }
    @objc private func toggleSharedBackground(_ control: UISwitch) {
        MyakoGramAppearance.shared.update { $0.useBackgroundInChats = control.isOn }
        refresh()
    }
    private func finishImport(_ error: Error?) {
        importing = false; table.isUserInteractionEnabled = true; refresh()
        if let error {
            let detail: String
            let kind = error as? MyakoGramAppearanceImportError
            if kind == .fontLimit { detail = tr("Можно импортировать до 8 шрифтов.", "You can import up to 8 fonts.") }
            else if kind == .tooLarge { detail = tr("Файл слишком большой: шрифт — до 5 МБ, изображение — до 50 МБ.", "File too large: fonts up to 5 MB, images up to 50 MB.") }
            else { detail = tr("Не удалось прочитать файл. Выберите другое изображение или шрифт TTF/OTF.", "Cannot read this file. Choose another image or TTF/OTF font.") }
            let alert = UIAlertController(title: tr("Импорт", "Import"), message: detail, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default)); present(alert, animated: true)
        }
    }
    private func chooseFont() {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) { picker = UIDocumentPickerViewController(forOpeningContentTypes: [.font], asCopy: true) }
        else { picker = UIDocumentPickerViewController(documentTypes: ["public.truetype-ttf-font", "public.opentype-font"], in: .import) }
        picker.delegate = self; picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        importing = true; table.isUserInteractionEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: Error?
            do { _ = try MyakoGramAppearance.shared.importFont(from: url) } catch { failure = error }
            DispatchQueue.main.async { self?.finishImport(failure) }
        }
    }
    private func chooseImage() {
        if #available(iOS 14.0, *) {
            var configuration = PHPickerConfiguration(); configuration.selectionLimit = 1; configuration.filter = .images
            let picker = PHPickerViewController(configuration: configuration); picker.delegate = self
            present(picker, animated: true)
        } else {
            let picker = UIImagePickerController(); picker.sourceType = .photoLibrary; picker.delegate = self
            present(picker, animated: true)
        }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage else { return }
        importing = true; table.isUserInteractionEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            var failure: Error?
            do {
                guard let data = image.jpegData(compressionQuality: 0.9) else { throw MyakoGramAppearanceImportError.invalidImage }
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                try MyakoGramAppearance.shared.importBackground(from: url)
            } catch { failure = error }
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { self?.finishImport(failure) }
        }
    }
}

@available(iOS 14.0, *)
extension MyakoGramCustomizationController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return }
        importing = true; table.isUserInteractionEnabled = false
        provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, error in
            var failure = error
            if let url { do { try MyakoGramAppearance.shared.importBackground(from: url) } catch { failure = error } }
            else if failure == nil { failure = MyakoGramAppearanceImportError.invalidImage }
            DispatchQueue.main.async { self?.finishImport(failure) }
        }
    }
}

private final class MyakoGramFontLicenseController: ViewController {
    private let textView = UITextView()
    init(data: PresentationData, text: String) {
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationTheme: data.theme, presentationStrings: data.strings, style: .glass))
        navigationItem.title = "Monocraft · SIL OFL 1.1"
        textView.text = text; textView.isEditable = false; textView.dataDetectorTypes = []
        textView.font = UIFont.systemFont(ofSize: 14)
        textView.textColor = data.theme.list.itemPrimaryTextColor; textView.backgroundColor = data.theme.list.blocksBackgroundColor
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadDisplayNode() { super.loadDisplayNode(); displayNode = ASDisplayNode(); displayNode.view.addSubview(textView) }
    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = navigationLayout(layout: layout).navigationFrame.maxY
        textView.frame = CGRect(x: 0, y: top, width: layout.size.width, height: max(0, layout.size.height - top))
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 16 + layout.safeInsets.left, bottom: 12 + layout.intrinsicInsets.bottom, right: 16 + layout.safeInsets.right)
    }
}
