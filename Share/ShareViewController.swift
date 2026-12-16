import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let status = UILabel()
    private let close = UIButton(type: .system)
    private var started = false
    private var document = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let icon = UIImageView(image: UIImage(systemName: "bookmark.fill"))
        icon.tintColor = .systemTeal
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        status.font = .preferredFont(forTextStyle: .headline)
        status.numberOfLines = 0
        status.textAlignment = .center
        status.text = "Saving to Folio…"
        close.setTitle("Done", for: .normal)
        close.addTarget(self, action: #selector(done), for: .touchUpInside)
        close.isHidden = true
        let stack = UIStackView(arrangedSubviews: [icon, status, close])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28)
        ])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let root = Bridge.group else { finish(ImportIssue.group); return }
        document = providers.contains {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) &&
                !$0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        }
        Receiver.accept(providers, root: root, document: { [weak self] in self?.document = true }) { [weak self] error in self?.finish(error) }
    }
    private func finish(_ error: Error?) {
        let message = document ? "Open Folio → … → Documents and tap Import shared documents." : "Saved to your inbox. Open Folio to import it."
        status.text = error?.localizedDescription ?? message
        close.isHidden = false
        if error == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.done() } }
    }
    @objc private func done() {
        guard !close.isHidden else { return }
        close.isHidden = true
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
