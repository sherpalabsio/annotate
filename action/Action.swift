import Cocoa

@objc(ActionRequestHandler)
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
  func beginRequest(with context: NSExtensionContext) {
    NSWorkspace.shared.open(URL(string: "annotate://finder")!)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
  }
}
