import UIKit
import UniformTypeIdentifiers

/// "Share → Arion": hands the shared link to the app, which opens it as it
/// does a link on Android.
class ShareViewController: UIViewController {
  private var handed = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if handed { return }
    handed = true
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let providers = items.flatMap { $0.attachments ?? [] }
    // A link as such, else one inside shared text.
    let type = [UTType.url, UTType.plainText].first { type in
      providers.contains { $0.hasItemConformingToTypeIdentifier(type.identifier) }
    }
    guard let type, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) else {
      return done()
    }
    provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
      let text = (item as? URL)?.absoluteString ?? item as? String ?? ""
      DispatchQueue.main.async {
        self.open(text)
        self.done()
      }
    }
  }

  private func open(_ text: String) {
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    let found = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .compactMap { $0.url }
      .first { $0.scheme == "https" || $0.scheme == "http" }
    var link = URLComponents()
    link.scheme = "arion"
    link.host = "open"
    // Everything but letters and digits escaped: the link has its own "&".
    if let found, let value = found.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
      link.percentEncodedQuery = "link=" + value
    } else if let code = text.range(of: #"\b[0-9A-Za-z]{4}-[0-9A-Za-z]{4}-[0-9A-Za-z]{4}-[0-9A-Za-z]\b"#, options: .regularExpression) {
      // The code of a Jam invite.
      link.percentEncodedQuery = "jam=" + text[code]
    } else {
      return
    }
    guard let url = link.url else { return }
    // An extension has no call of its own for opening its app: the app's is
    // closed to extensions by name, so it is looked up.
    let selector = NSSelectorFromString("openURL:options:completionHandler:")
    typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
    var responder: UIResponder? = self
    while let current = responder {
      if current is UIApplication, current.responds(to: selector) {
        unsafeBitCast(current.method(for: selector), to: Open.self)(current, selector, url as NSURL, NSDictionary(), nil)
        return
      }
      responder = current.next
    }
  }

  private func done() {
    extensionContext?.completeRequest(returningItems: nil)
  }
}
