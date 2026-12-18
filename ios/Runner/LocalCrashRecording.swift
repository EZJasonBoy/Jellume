import CrashReporter
import Foundation

/// Local recording only. Never return exception reasons, paths, other
/// threads, registers, or the original crash report over the method channel.
enum LocalCrashRecording {
  private static var recorder: PLCrashReporter?

  static func start() -> String? {
    guard recorder == nil,
          let reporter = PLCrashReporter(configuration: PLCrashReporterConfig()) else { return nil }
    recorder = reporter
    let previous = readPrevious(reporter)
    try? reporter.enableAndReturnError()
    return previous
  }

  private static func readPrevious(_ reporter: PLCrashReporter) -> String? {
    guard reporter.hasPendingCrashReport() else { return nil }
    defer { reporter.purgePendingCrashReport() }
    guard let data = try? reporter.loadPendingCrashReportDataAndReturnError(),
          let report = try? PLCrashReport(data: data),
          let threads = report.threads as? [PLCrashReportThreadInfo],
          let crashed = threads.first(where: { $0.crashed }),
          let stack = crashed.stackFrames as? [PLCrashReportStackFrameInfo] else { return nil }

    var frames = [[String: Any]]()
    var images = [UInt64: [String: Any]]()
    for frame in stack.prefix(64).reversed() {
      let address = frame.instructionPointer
      var item: [String: Any] = ["instruction_addr": hex(address)]
      if let image = report.image(forAddress: address), let name = image.imageName {
        let module = (name as NSString).lastPathComponent
        item["package"] = module
        item["image_addr"] = hex(image.imageBaseAddress)
        if image.hasImageUUID, let uuid = image.imageUUID {
          images[image.imageBaseAddress] = [
            "type": "macho", "code_file": module, "image_size": image.imageSize,
            "debug_id": uuid, "image_addr": hex(image.imageBaseAddress),
          ]
        }
      }
      frames.append(item)
    }
    let selected: [String: Any] = [
      "platform": "cocoa", "type": report.signalInfo?.name ?? "Signal",
      "timestamp": Int64((report.systemInfo?.timestamp ?? Date()).timeIntervalSince1970 * 1000),
      "release": report.applicationInfo?.applicationMarketingVersion ?? "",
      "dist": report.applicationInfo?.applicationVersion ?? "",
      "frames": frames, "images": Array(images.values),
    ]
    guard let encoded = try? JSONSerialization.data(withJSONObject: selected) else { return nil }
    return String(data: encoded, encoding: .utf8)
  }

  private static func hex(_ number: UInt64) -> String {
    "0x" + String(number, radix: 16)
  }
}
