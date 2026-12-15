import Foundation
import UIKit
import PhotosUI

// Reusable UIKit adapters. Asset bytes are handed to the caller, never uploaded.
final class LocalChatAssetPicker: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let controller: UIViewController
    var close: (() -> Void)?
    private let completion: (URL?) -> Void
    init(completion: @escaping (URL?) -> Void) {
        self.completion = completion
        if #available(iOS 14.0, *) {
            var configuration = PHPickerConfiguration(); configuration.selectionLimit = 1; configuration.filter = .images
            controller = PHPickerViewController(configuration: configuration)
        } else {
            let picker = UIImagePickerController(); picker.sourceType = .photoLibrary; picker.allowsEditing = true; controller = picker
        }
        super.init()
        if #available(iOS 14.0, *), let picker = controller as? PHPickerViewController { picker.delegate = self }
        else if let picker = controller as? UIImagePickerController { picker.delegate = self }
    }
    private func finish(_ image: UIImage?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        if let image, let bytes = image.jpegData(compressionQuality: 0.9), (try? bytes.write(to: url, options: [.atomic, .completeFileProtection])) != nil { completion(url) }
        else { completion(nil) }
        close?()
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { finish((info[.editedImage] ?? info[.originalImage]) as? UIImage) }
    @available(iOS 14.0, *)
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { finish(nil); return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] value, _ in DispatchQueue.main.async { self?.finish(value as? UIImage) } }
    }
}
@available(iOS 14.0, *)
extension LocalChatAssetPicker: PHPickerViewControllerDelegate {}

func localChatCombinedDate(day: Date, time: Date, minimum: Date?, calendar: Calendar = .current) -> Date {
    var parts = calendar.dateComponents([.year, .month, .day], from: day)
    let clock = calendar.dateComponents([.hour, .minute], from: time)
    parts.hour = clock.hour; parts.minute = clock.minute; parts.second = 0
    let combined = calendar.date(from: parts) ?? day
    return min(Date(timeIntervalSince1970: TimeInterval(Int32.max)), max(minimum ?? Date(timeIntervalSince1970: 0), combined))
}

final class LocalChatDatePicker: UIViewController {
    var close: (() -> Void)?
    private let picker = UIDatePicker()
    private let timePicker = UIDatePicker()
    private let done: (Date) -> Void
    private let minimum: Date?
    init(date: Date, minimum: Date? = nil, done: @escaping (Date) -> Void) { self.done = done; self.minimum = minimum; super.init(nibName: nil, bundle: nil); picker.date = date; timePicker.date = date }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .systemBackground
        picker.datePickerMode = .date
        timePicker.datePickerMode = .time
        picker.minimumDate = minimum ?? Date(timeIntervalSince1970: 0); picker.maximumDate = Date(timeIntervalSince1970: TimeInterval(Int32.max))
        if #available(iOS 13.4, *) { picker.preferredDatePickerStyle = .wheels; timePicker.preferredDatePickerStyle = .wheels }
        let stack = UIStackView(arrangedSubviews: [picker, timePicker]); stack.axis = .vertical; stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor), stack.centerYAnchor.constraint(equalTo: view.centerYAnchor), stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24), picker.heightAnchor.constraint(equalToConstant: 170), timePicker.heightAnchor.constraint(equalToConstant: 150)])
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(save))
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
    }
    @objc private func save() { done(localChatCombinedDate(day: picker.date, time: timePicker.date, minimum: minimum)); close?() }
    @objc private func cancel() { close?() }
}
