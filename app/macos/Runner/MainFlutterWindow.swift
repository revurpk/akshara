import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private let speech = SystemSpeech()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    speech.register(messenger: flutterViewController.engine.binaryMessenger)

    self.delegate = self
    super.awakeFromNib()
  }

  // Closing the window quits the app. Quitting first lets the app ask about
  // unsaved changes, while its window is still there.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(nil)
    return false
  }
}
