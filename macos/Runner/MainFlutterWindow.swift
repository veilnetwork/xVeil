import Cocoa
import Security
import Darwin
import IOKit.ps
import FlutterMacOS
import AVFoundation

// Finder launches can inherit a 256-descriptor soft limit. Each embedded
// node needs sockets plus separate Tokio IPC handles during startup.
// Change only this process, before Flutter starts any Dart isolates.
func prepareNodeFileLimit() {
  var limit = rlimit()
  guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
  let target = min(rlim_t(4096), limit.rlim_max)
  guard limit.rlim_cur < target else { return }
  limit.rlim_cur = target
  _ = setrlimit(RLIMIT_NOFILE, &limit)
}

// Quick unlock stores only local classic Keychain items. Never search
// synchronized records or accept an arbitrary service from the caller.
func removeLocalQuickUnlock(_ key: String, biometric: Bool) -> OSStatus {
  let slot = biometric ? #"[.]bio[.][A-Za-z0-9+/=_-]{1,64}"# : ""
  let pattern = #"^xveil[.]quick[.]v1[.][a-f0-9]{64}"# + slot + #"\z"#
  guard key.utf8.count <= 160,
        key.range(of: pattern, options: .regularExpression) != nil
  else { return errSecParam }
  let query: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: biometric ? "xveil.quick.bio.v1" : "xveil.quick.pattern.v1",
    kSecAttrAccount: key,
    kSecAttrSynchronizable: false
  ]
  return SecItemDelete(query as CFDictionary)
}

class MainFlutterWindow: NSWindow {
  private let callActivity = CallActivity()

  override func awakeFromNib() {
    prepareNodeFileLimit()
    // Forward the command line to the Dart entrypoint. The Linux and Windows
    // runners do this for free; macOS drops argv unless it is handed to the
    // Dart project explicitly, so without this `xveil --profile debug` starts
    // on the default profile and looks like the flag was ignored.
    //
    // Launchd strips its own arguments before argv reaches us, except for the
    // process-serial-number flag it passes when an app is opened from Finder;
    // it is not ours and Dart must not see it.
    let project = FlutterDartProject()
    project.dartEntrypointArguments = CommandLine.arguments
      .dropFirst()
      .filter { !$0.hasPrefix("-psn_") }
    let flutterViewController = FlutterViewController(project: project)
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    let power = FlutterMethodChannel(
      name: "xveil/power",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    power.setMethodCallHandler { call, result in
      guard call.method == "onBattery" || call.method == "externalPower" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
      else { result(false); return }
      if call.method == "externalPower" {
        if #available(macOS 12.0, *), ProcessInfo.processInfo.isLowPowerModeEnabled {
          result(false)
          return
        }
        result(source as String == kIOPSACPowerValue)
      } else {
        result(source as String == kIOPSBatteryPowerValue)
      }
    }

    let quickUnlock = FlutterMethodChannel(
      name: "xveil/quick_unlock",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    quickUnlock.setMethodCallHandler { call, result in
      guard call.method == "remove",
            let args = call.arguments as? [String: Any],
            let key = args["key"] as? String,
            let biometric = args["biometric"] as? Bool
      else { result(FlutterMethodNotImplemented); return }
      DispatchQueue.global(qos: .userInitiated).async {
        let status = removeLocalQuickUnlock(key, biometric: biometric)
        DispatchQueue.main.async {
          if status == errSecSuccess || status == errSecItemNotFound {
            result(true)
          } else {
            result(FlutterError(code: "local_keychain_delete", message: nil, details: Int(status)))
          }
        }
      }
    }

    // Calls (Phase 3): the canonical macOS way to trigger the microphone/camera
    // TCC prompt is AVCaptureDevice.requestAccess — WebRTC's ADM reaching
    // CoreAudio directly does not reliably present it. Dart calls this before
    // starting the media engine.
    let permChannel = FlutterMethodChannel(
      name: "xveil/media_permissions",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    permChannel.setMethodCallHandler { call, result in
      let media: AVMediaType = (call.arguments as? [String: Any])?["type"] as? String == "video"
        ? .video : .audio
      switch call.method {
      case "status":
        result(Self.statusString(AVCaptureDevice.authorizationStatus(for: media)))
      case "request":
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized:
          result(true)
        case .denied:
          result(false)
        case .restricted:
          result("restricted")
        case .notDetermined:
          AVCaptureDevice.requestAccess(for: media) { granted in
            DispatchQueue.main.async {
              if !granted && AVCaptureDevice.authorizationStatus(for: media) == .restricted {
                result("restricted")
              } else {
                result(granted)
              }
            }
          }
        @unknown default:
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let networkChannel = FlutterMethodChannel(
      name: "xveil/call_network",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    networkChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "call_network", message: "Call network host unavailable", details: nil))
        return
      }
      do {
        switch call.method {
        case "setActive":
          guard let active = (call.arguments as? [String: Any])?["active"] as? Bool else {
            throw CallActivityRetirementError.unavailable
          }
          result(self.callActivity.setActive(active))
        case "isActive":
          result(self.callActivity.isActive)
        case "retire":
          result(try CallActivity.retireResources())
        case "verifyRetirement", "releaseRetirement":
          guard let token = (call.arguments as? [String: Any])?["token"] as? String else {
            throw CallActivityRetirementError.unavailable
          }
          if call.method == "verifyRetirement" {
            try CallActivity.verifyRetirement(token)
          } else {
            try CallActivity.releaseRetirement(token)
          }
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "call_network", message: "Network resource operation unavailable", details: nil))
      }
    }

    // Media epic: grab ONE representative frame of a video the user is
    // SENDING (their own plaintext source file) so the message can carry a
    // micro-thumb. Runs off the main thread — AVAssetImageGenerator decodes.
    let thumbChannel = FlutterMethodChannel(
      name: "xveil/video_thumb",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    thumbChannel.setMethodCallHandler { call, result in
      guard call.method == "frame",
            let args = call.arguments as? [String: Any],
            let path = args["path"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let maxDim = args["maxDim"] as? Int ?? 64
      DispatchQueue.global(qos: .utility).async {
        let frame = Self.grabVideoFrame(path: path, maxDim: maxDim)
        DispatchQueue.main.async {
          if let frame = frame {
            result(FlutterStandardTypedData(bytes: frame))
          } else {
            // No decodable frame is a normal outcome (unsupported codec,
            // audio-only container) — null, not an error.
            result(nil)
          }
        }
      }
    }

    // Native half of core/secure_screen.dart on macOS. `sharingType = .none`
    // is the documented way to say "no other process may read this window's
    // contents" — it is what takes the window out of a screen share and out of
    // another app's window capture, and it is the nearest thing macOS has to
    // FLAG_SECURE. Same channel and same counted hold as Android and iOS, and
    // scoped the same way for the same reason: set permanently it would take
    // this app's own screen sharing out of its own screen share.
    //
    // Honest about its reach: it stops other processes reading the window.
    // Whether it also removes the window from a whole-display recording has
    // varied by macOS release and is NOT verified here, so the Dart shutter
    // stays where it is rather than being retired in favour of this.
    let secureChannel = FlutterMethodChannel(
      name: "xveil/secure_screen",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    secureChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "setSecure",
            let secure = (call.arguments as? [String: Any])?["secure"] as? Bool else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.sharingType = secure ? .none : .readOnly
      result(nil)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  /// First decodable frame of the video at [path], downscaled so its longest
  /// side is [maxDim], PNG-encoded. Nil on any failure — the thumb is always
  /// optional.
  private static func grabVideoFrame(path: String, maxDim: Int) -> Data? {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true // respect rotation metadata
    gen.maximumSize = CGSize(width: maxDim, height: maxDim)
    // A hair in (0.1s) rather than 0: many encodes open on a black/blank
    // frame; tolerance-free would fail on short clips, so keep the default
    // tolerances and let the generator pick the nearest sync frame.
    let time = CMTime(seconds: 0.1, preferredTimescale: 600)
    guard let cg = try? gen.copyCGImage(at: time, actualTime: nil) else {
      return nil
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.representation(using: .png, properties: [:])
  }

  private static func statusString(_ s: AVAuthorizationStatus) -> String {
    switch s {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }
}
