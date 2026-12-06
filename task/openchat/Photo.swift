import AppKit
import ApplicationServices
import ScreenCaptureKit
import Vision

// ScreenCaptureKit and Vision work with a single in-memory image. This file has no
// file-writing, clipboard, or network path. The caller checks the exact room name.
enum RoomPhotoOCR {
    static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// Only these identifiers from Vision's supported vocabulary may reach the review UI.
// Broad tags such as “ticket” identify an object, not the issuer, fare, place, or person.
enum RoomPhotoHints {
    static let names = [
        "aircraft": "항공기", "airplane": "항공기", "airport": "공항",
        "train_real": "열차", "train_station": "기차역", "cruise_ship": "크루즈선",
        "luggage": "여행 가방", "suitcase": "여행 가방", "map": "지도", "ticket": "티켓",
        "beach": "해변", "mountain": "산",
    ]

    static func select(_ observations: [(id: String, confidence: Float)]) -> [String] {
        let eligible = observations.filter { $0.confidence >= 0.85 && names[$0.id] != nil }
            .sorted { a, b in a.confidence == b.confidence ? a.id < b.id : a.confidence > b.confidence }
        var hints: [String] = []
        for observation in eligible {
            guard let name = names[observation.id], !hints.contains(name) else { continue }
            hints.append(name)
            if hints.count == 3 { break }
        }
        return hints
    }

    static func classify(_ image: CGImage) throws -> [String] {
        let request = VNClassifyImageRequest()
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return select((request.results ?? []).map { ($0.identifier, $0.confidence) })
    }
}

private final class PhotoResult<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: T?
    func store(_ value: T) { lock.lock(); defer { lock.unlock() }; result = value }
    func read() -> T? { lock.lock(); defer { lock.unlock() }; return result }
}

private enum PhotoUI {
    static func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }
    static func string(_ e: AXUIElement, _ key: String) -> String { attr(e, key) as? String ?? "" }
    static func single(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = attr(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func windows(_ app: AXUIElement) -> [AXUIElement]? { attr(app, "AXWindows") as? [AXUIElement] }
    static func belongs(_ e: AXUIElement, to ancestor: AXUIElement) -> Bool {
        var next: AXUIElement? = e
        for _ in 0..<32 {
            guard let x = next else { break }
            if CFEqual(x, ancestor) { return true }
            next = single(x, "AXParent")
        }
        return false
    }
    static func rect(_ e: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = attr(e, "AXPosition"), CFGetTypeID(pv) == AXValueGetTypeID(),
              AXValueGetValue(pv as! AXValue, .cgPoint, &p),
              let sv = attr(e, "AXSize"), CFGetTypeID(sv) == AXValueGetTypeID(),
              AXValueGetValue(sv as! AXValue, .cgSize, &s), s.width > 0, s.height > 0 else { return nil }
        return CGRect(origin: p, size: s)
    }
    static var inputIdleSeconds: Double {
        let signals: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        return signals.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }
    static func active(_ pid: pid_t) -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    static func focused(_ app: AXUIElement, _ win: AXUIElement, _ pid: pid_t) -> Bool {
        active(pid) && single(app, "AXFocusedWindow").map { CFEqual($0, win) } == true
    }
    // Returning a single new window avoids capturing a previously open viewer or another chat.
    static func newFocused(_ app: AXUIElement, before: [AXUIElement], pid: pid_t) -> AXUIElement? {
        guard let all = windows(app) else { return nil }
        let added = all.filter { w in !before.contains { CFEqual(w, $0) } }
        guard added.count == 1, let w = added.first, focused(app, w, pid) else { return nil }
        return w
    }
    static func wait<T>(_ seconds: Double, _ block: () -> T?) -> T? {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if let value = block() { return value }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }
    static func open(_ e: AXUIElement, room: AXUIElement, app: AXUIElement, pid: pid_t) -> Bool {
        guard focused(app, room, pid), belongs(e, to: room) else { return false }
        let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
        if result == .success || result == .cannotComplete { return true }
        guard result == .actionUnsupported || result == .notImplemented,
              let frame = rect(e), focused(app, room, pid) else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, belongs(hit, to: e) else { return false }
        for count: Int64 in 1...2 {
            guard focused(app, room, pid) else { return count == 2 }
            for type: CGEventType in [.leftMouseDown, .leftMouseUp] {
                guard let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return false }
                ev.setIntegerValueField(.mouseEventClickState, value: count)
                ev.postToPid(pid)
            }
            if count == 1 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06)) }
        }
        return true
    }
    struct Viewer {
        var verified = false
        var busy = false
        var image: CGRect?
    }
    static func inspect(_ window: AXUIElement) -> Viewer {
        guard let bounds = rect(window) else { return Viewer() }
        var pending = [window], count = 0, controls = Set<String>(), imageRects = [CGRect](), busy = false
        let photoControls: Set<String> = ["회전", "확대", "축소", "원래 크기", "화면 맞춤", "Rotate", "Zoom In", "Zoom Out", "Actual Size", "Fit to Window"]
        while let node = pending.popLast(), count < 200 {
            count += 1
            let role = string(node, "AXRole")
            if ["AXTable", "AXList", "AXOutline", "AXTextArea"].contains(role) { continue }
            let names = ["AXTitle", "AXDescription", "AXHelp"].map { string(node, $0) }
            if role == "AXButton" || role == "AXMenuButton" { controls.formUnion(names.filter { photoControls.contains($0) }) }
            if role == "AXProgressIndicator" { busy = true }
            if role == "AXStaticText" {
                let value = string(node,"AXValue")
                if ["불러오는 중", "만료", "불러오는데 실패", "loading", "expired", "failed to load"].contains(where: { value.localizedCaseInsensitiveContains($0) }) { busy = true }
            }
            if role == "AXImage", let r = rect(node), r.width >= 96, r.height >= 64,
               bounds.contains(r), r.width * r.height >= 0.12 * bounds.width * bounds.height { imageRects.append(r) }
            pending.append(contentsOf: attr(node, "AXChildren") as? [AXUIElement] ?? [])
        }
        let title = string(window, "AXTitle")
        let photoTitle = title.hasSuffix("님의 사진") || title == "앨범" || title == "Album"
        // Two distinct viewer controls are a stronger identity signal than a user-supplied window title.
        let verified = controls.count >= 2 || (photoTitle && controls.count == 1)
        return Viewer(verified: verified, busy: busy, image: imageRects.count == 1 ? imageRects[0] : nil)
    }
    static func scWindows() -> [SCWindow]? {
        let box = PhotoResult<[SCWindow]>()
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in box.store(content?.windows ?? []) }
        return wait(3) { box.read() }
    }
    static func sameBounds(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX-b.minX) <= 2 && abs(a.minY-b.minY) <= 2 && abs(a.width-b.width) <= 2 && abs(a.height-b.height) <= 2
    }
    static func capture(window: SCWindow, imageArea: CGRect) -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale), 2)
        config.width = max(1, Int((window.frame.width * scale).rounded()))
        config.height = max(1, Int((window.frame.height * scale).rounded()))
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.includeChildWindows = false
        let box = PhotoResult<Result<CGImage, Error>>()
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
            if let image { box.store(.success(image)) } else { box.store(.failure(error ?? CocoaError(.fileReadUnknown))) }
        }
        guard let captured = wait(4, { box.read() }), let image = try? captured.get() else { return nil }
        let sx = CGFloat(image.width)/window.frame.width, sy = CGFloat(image.height)/window.frame.height
        let local = CGRect(x: (imageArea.minX-window.frame.minX)*sx, y: (imageArea.minY-window.frame.minY)*sy,
                           width: imageArea.width*sx, height: imageArea.height*sy).integral
        return image.cropping(to: local)
    }
    static func thumbnail(_ image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: 32*32)
        let ok = pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32)); return true
        }
        return ok ? pixels : nil
    }
}

func readOpenedPhoto(_ photo: AXUIElement, roomWindow: AXUIElement, app: AXUIElement, pid: pid_t) -> (status: String, text: String) {
    guard CGPreflightScreenCaptureAccess() else { return ("permission_required", "") }
    guard PhotoUI.inputIdleSeconds > 0.5, PhotoUI.focused(app, roomWindow, pid), let before = PhotoUI.windows(app),
          let previousSC = PhotoUI.scWindows(), previousSC.contains(where: { $0.owningApplication?.processID == pid }),
          PhotoUI.open(photo, room: roomWindow, app: app, pid: pid) else { return ("retry", "") }
    let openedAt = ProcessInfo.processInfo.systemUptime
    func uninterrupted() -> Bool {
        PhotoUI.inputIdleSeconds >= ProcessInfo.processInfo.systemUptime - openedAt
    }
    let oldIDs = Set(previousSC.map { $0.windowID })
    guard let viewer = PhotoUI.wait(3, {
        guard uninterrupted(), let win = PhotoUI.newFocused(app, before: before, pid: pid), PhotoUI.inspect(win).verified else { return nil as AXUIElement? }
        return win
    }) else { return ("unavailable", "") }
    // Only our newly opened and still-focused viewer is eligible for closing. Never refocus the room over a user switch.
    defer {
        if uninterrupted(), let owned = PhotoUI.newFocused(app, before: before, pid: pid), CFEqual(owned, viewer),
           let close = PhotoUI.single(viewer, "AXCloseButton") { _ = AXUIElementPerformAction(close, kAXPressAction as CFString) }
    }
    guard let frame = PhotoUI.rect(viewer), let windows = PhotoUI.scWindows() else { return ("retry", "") }
    let matches = windows.filter { $0.owningApplication?.processID == pid && !oldIDs.contains($0.windowID) && $0.windowLayer == 0 && PhotoUI.sameBounds($0.frame, frame) }
    guard matches.count == 1 else { return ("unavailable", "") }
    let window = matches[0]
    func photoFrame() -> CGRect? {
        guard uninterrupted(), PhotoUI.focused(app, viewer, pid), let bounds = PhotoUI.rect(viewer), PhotoUI.sameBounds(bounds, frame) else { return nil }
        let state = PhotoUI.inspect(viewer)
        return state.verified && !state.busy ? state.image : nil
    }
    // Two equal, non-flat frames prevent a blank loading surface from being recorded as a text-free photo.
    var previous: [UInt8]?
    guard let stable: CGImage = PhotoUI.wait(7, {
        guard let box = photoFrame(), let image = PhotoUI.capture(window: window, imageArea: box),
              photoFrame() == box, let sig = PhotoUI.thumbnail(image),
              let darkest = sig.min(), let lightest = sig.max(), Int(lightest) - Int(darkest) >= 12 else { previous = nil; return nil }
        defer { previous = sig }
        return sig == previous ? image : nil
    }) else { return ("retry", "") }
    do {
        let text = try RoomPhotoOCR.recognize(stable)
        guard uninterrupted(), PhotoUI.focused(app, viewer, pid) else { return ("retry", "") }
        if !text.isEmpty { return ("ok", text) }
        let hints = try RoomPhotoHints.classify(stable)
        guard uninterrupted(), PhotoUI.focused(app, viewer, pid) else { return ("retry", "") }
        return hints.isEmpty ? ("no_text", "") : ("visual_hint", hints.joined(separator: " · "))
    } catch { return ("retry", "") }
}
