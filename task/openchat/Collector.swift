import AppKit
import ApplicationServices
import Foundation

// Reads the message table of the configured open room in the logged-in user's GUI session.
let room = "♣ 마일리지  캐치 ♣ 여행, 마일리지, 항공사, 소통, 카드, 라운지, 호텔, 상테크"
let fm = FileManager.default
let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MileCatchOpenChat", isDirectory: true)
let kakaoID = "com.kakao.KakaoTalkMac"
struct Failure: Error { let code: String; init(_ code: String) { self.code = code } }
func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}
func field(_ element: AXUIElement, _ key: String) -> String { (attribute(element,key) as? String ?? "").precomposedStringWithCanonicalMapping }
func child(_ element: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(element,key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element,"AXChildren") as? [AXUIElement] ?? [] }
func label(_ element: AXUIElement, _ text: String) -> Bool { ["AXTitle","AXDescription","AXValue","AXHelp"].contains { field(element,$0) == text } }
func focusedWindow(_ app: AXUIElement) -> AXUIElement? { child(app,"AXFocusedWindow") }
func isLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String:Any],
          session[kCGSessionOnConsoleKey as String] as? Bool == true else { return true }
    return session["CGSSessionScreenIsLocked"] as? Bool == true
}

func exactRoom(_ app: AXUIElement) throws -> AXUIElement {
    let windows = attribute(app,"AXWindows") as? [AXUIElement] ?? []
    // Only window roles and titles are inspected until the target is unique.
    let matches = windows.filter { field($0,"AXRole") == "AXWindow" && field($0,"AXTitle") == room }
    guard matches.count == 1 else { throw Failure("unique_target_room_window_required") }
    return matches[0]
}

func messageTable(_ window: AXUIElement) throws -> AXUIElement {
    var tables: [AXUIElement] = [], stack = [window]
    while let node = stack.popLast() {
        switch field(node,"AXRole") {
        case "AXTable": tables.append(node)
        case "AXSheet": continue
        case "AXWindow" where !CFEqual(node,window): continue
        case "AXList", "AXOutline", "AXBrowser": continue
        default: stack.append(contentsOf: children(node))
        }
    }
    guard tables.count == 1 else { throw Failure("unique_room_message_table_required") }
    return tables[0]
}

private let dateRE = try! NSRegularExpression(pattern: #"^\s*(?:\d{4}\s*년\s*\d{1,2}\s*월\s*\d{1,2}\s*일|\d{4}[./-]\s*\d{1,2}[./-]\s*\d{1,2}\.?)(?:\s*[\(\[]?[월화수목금토일](?:요일)?[\)\]]?)?\s*$"#)
private let timeRE = try! NSRegularExpression(pattern: #"(?:(?:오전|오후|AM|PM)\s*)?\b\d{1,2}:\d{2}(?::\d{2})?(?:\s*(?:AM|PM))?"#, options: [.caseInsensitive])
private func match(_ regex: NSRegularExpression, _ text: String) -> String? {
    guard let result = regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
          let indices = Range(result.range,in:text) else { return nil }
    return String(text[indices])
}
private func contents(_ n: AXUIElement) -> String {
    for key in ["AXValue","AXTitle","AXDescription"] {
        let value = field(n,key).trimmingCharacters(in:.whitespacesAndNewlines)
        if !value.isEmpty { return value }
    }
    return ""
}
private func photoLabel(_ n: AXUIElement) -> String? {
    for key in ["AXDescription","AXTitle","AXValue","AXHelp"] {
        let value = field(n,key)
        if value == "사진" || value.range(of: #"^사진 [1-9][0-9]*장$"#,options:.regularExpression) != nil {
            return value
        }
    }
    return nil
}

private struct Item {
    var data: [String:String]
    let row: AXUIElement
    let photo: AXUIElement?
}
private struct Parsed {
    var items: [Item] = []
    var divider: String?
    var placeholder = false
    var partial = false
}
private func parseRow(_ row: AXUIElement, day: String) -> Parsed {
    var out = Parsed(), visited = 0
    guard let rowChildren = attribute(row,"AXChildren") as? [AXUIElement] else {
        out.partial = true
        return out
    }
    var stack = Array(rowChildren.reversed())
    // A cleared room exposes one AXRow with a single empty AXCell. Check all
    // content fields explicitly so a failed AX read never becomes an empty room.
    func hasNoContent(_ node: AXUIElement) -> Bool {
        for key in ["AXValue","AXTitle","AXDescription"] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(node,key as CFString,&value)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, let str = value as? String, str.isEmpty else { return false }
        }
        return true
    }
    if rowChildren.count == 1, field(row,"AXRole") == "AXRow", hasNoContent(row),
       let cell = rowChildren.first, field(cell,"AXRole") == "AXCell", hasNoContent(cell),
       let nested = attribute(cell,"AXChildren") as? [AXUIElement], nested.isEmpty {
        out.placeholder = true
        return out
    }
    var labels: [String] = [], bodies: [String] = [], photos: [(AXUIElement,String)] = [], time = ""
    var hasProfile = false
    if stack.isEmpty {
        out.placeholder = field(row,"AXRole") == "AXRow" && hasNoContent(row)
        return out
    }
    while let n = stack.popLast() {
        visited += 1
        if visited > 160 { out.partial = true; break }
        switch field(n,"AXRole") {
        case "AXTextArea":
            let body = contents(n)
            if !body.isEmpty { bodies.append(body) }
        case "AXStaticText":
            let text = contents(n)
            if let timestamp = match(timeRE,text), text.hasPrefix(timestamp) {
                time = timestamp
            } else if !text.isEmpty && !text.hasPrefix("안읽음") { labels.append(text) }
        case "AXImage", "AXButton":
            if let title = photoLabel(n) { photos.append((n,title)) }
            else if label(n,"프로필") { hasProfile = true }
        case "AXCell", "AXGroup", "AXScrollArea", "AXLayoutArea", "AXUnknown":
            stack.append(contentsOf:children(n).reversed())
        default: break
        }
    }
    if bodies.isEmpty && photos.isEmpty {
        if let divider = labels.first(where:{ match(dateRE,$0) != nil }) { out.divider = divider }
        return out
    }
    let author = hasProfile ? (labels.first ?? "") : ""
    let meta = ["day":day, "author":author, "time":time]
    if !bodies.isEmpty {
        var item = meta; item["kind"] = "text"; item["text"] = bodies.joined(separator:"\n")
        out.items.append(Item(data:item,row:row,photo:nil))
    }
    for (media,title) in photos {
        var item = meta; item["kind"] = "photo"; item["text"] = title
        out.items.append(Item(data:item,row:row,photo:media))
    }
    return out
}

private func frame(_ element: AXUIElement) -> CGRect? {
    var point = CGPoint.zero, size = CGSize.zero
    guard let p = attribute(element,"AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
          let s = attribute(element,"AXSize"), CFGetTypeID(s) == AXValueGetTypeID(),
          AXValueGetValue(p as! AXValue,.cgPoint,&point), AXValueGetValue(s as! AXValue,.cgSize,&size),
          size.width > 0, size.height > 0 else { return nil }
    return CGRect(origin:point,size:size)
}
private func verifiedPhoto(_ element: AXUIElement, _ window: AXUIElement, _ app: AXUIElement) -> Bool {
    guard !isLocked(), (attribute(app,"AXFrontmost") as? Bool) == true,
          let focus = focusedWindow(app), CFEqual(focus,window), let f = frame(element), let wf = frame(window),
          photoLabel(element) != nil else { return false }
    let pt = CGPoint(x:f.midX,y:f.midY)
    guard wf.contains(pt) else { return false }
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(pt.x),Float(pt.y),&hit) == .success else { return false }
    for _ in 0..<8 {
        guard let h = hit else { break }
        if CFEqual(h,element) { return true }
        hit = child(h,"AXParent")
    }
    return false
}
private func callReview(_ command: String, _ items: [Item], _ coverage: [String:Any]) throws -> [String:Any] {
    let input = try JSONSerialization.data(withJSONObject:["room":room,"rows":items.map(\.data),"coverage":coverage])
    let p = Process(), stdin = Pipe(), stdout = Pipe()
    p.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
    p.arguments = [root.appendingPathComponent("direct_review.py").path,command]
    p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
    try p.run()
    try stdin.fileHandleForWriting.write(contentsOf:input)
    try stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0, let reply = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        else { throw Failure("direct_review_"+command+"_failed") }
    return reply
}

private func ownsRoomFocus(_ window: AXUIElement, _ app: AXUIElement) -> Bool {
    !isLocked() && field(window,"AXTitle") == room && (attribute(app,"AXFrontmost") as? Bool) == true &&
        focusedWindow(app).map { CFEqual($0,window) } == true
}
private func inputCounters() -> [UInt32] {
    let kinds: [CGEventType] = [.leftMouseDown,.rightMouseDown,.otherMouseDown,.mouseMoved,
                                .leftMouseDragged,.rightMouseDragged,.scrollWheel,.keyDown,.flagsChanged]
    return kinds.map { CGEventSource.counterForEventType(.hidSystemState,eventType:$0) }
}
private func hasModalWindow(_ app: AXUIElement) -> Bool {
    let windows = (attribute(app,"AXWindows") as? [AXUIElement] ?? []) + [focusedWindow(app)].compactMap { $0 }
    return windows.contains { w in
        field(w,"AXRole") == "AXSheet" || ["AXDialog","AXSystemDialog"].contains(field(w,"AXSubrole")) ||
            (attribute(w,"AXModal") as? Bool) == true ||
            !(attribute(w,"AXSheets") as? [AXUIElement] ?? []).isEmpty ||
            children(w).contains { field($0,"AXRole") == "AXSheet" }
    }
}
private func revealPhoto(_ photo:AXUIElement, row:AXUIElement, window:AXUIElement, app:AXUIElement) {
    for target in [photo,row] {
        guard ownsRoomFocus(window,app), !verifiedPhoto(photo,window,app) else { return }
        var actions: CFArray?
        if AXUIElementCopyActionNames(target,&actions) == .success,
           (actions as? [String] ?? []).contains("AXScrollToVisible") {
            _ = AXUIElementPerformAction(target,"AXScrollToVisible" as CFString)
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.15))
        }
    }
}

// Only a planned photo batch takes foreground ownership. Keep a snapshot of
// hardware input counters; a user click, keystroke or mouse movement ends it.
private func readPhotos(_ indices:[Int], items:inout [Item], window:AXUIElement, app:AXUIElement, pid:pid_t) {
    guard !indices.isEmpty else { return }
    func mark(_ i:Int, _ reason:String) {
        items[i].data["photoStatus"] = "deferred"
        items[i].data["photoReason"] = reason
    }
    guard CGPreflightScreenCaptureAccess() else {
        for i in indices { mark(i,"permission_required") }
        return
    }
    let initialInput = inputCounters()
    let previous = NSWorkspace.shared.frontmostApplication
    let previousRoom = focusedWindow(app)
    let shouldActivate = !ownsRoomFocus(window,app)
    if shouldActivate {
        guard previous != nil, !isLocked(), !hasModalWindow(app), let unique = try? exactRoom(app),
              CFEqual(unique,window), let proc = NSRunningApplication(processIdentifier:pid) else {
            for i in indices { mark(i,"room_background") }; return
        }
        _ = proc.activate(options:[])
        _ = AXUIElementSetAttributeValue(app,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(window,kAXMainAttribute as CFString,kCFBooleanTrue)
        _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString)
        let deadline = Date(timeIntervalSinceNow:3)
        while !ownsRoomFocus(window,app) && Date() < deadline && inputCounters() == initialInput {
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1))
        }
    }
    defer {
        if shouldActivate && inputCounters() == initialInput && ownsRoomFocus(window,app),
           let previous = previous, !previous.isTerminated {
            // Restore only the exact pre-existing window reference, without reading its contents.
            if previous.processIdentifier == pid {
                if let old = previousRoom, !CFEqual(old,window) {
                    _ = AXUIElementSetAttributeValue(old,kAXMainAttribute as CFString,kCFBooleanTrue)
                    _ = AXUIElementPerformAction(old,kAXRaiseAction as CFString)
                }
            } else {
                _ = previous.activate(options:[])
            }
        }
    }
    for i in indices {
        guard let photo = items[i].photo else { continue }
        guard inputCounters() == initialInput else { mark(i,"user_intervened"); continue }
        guard ownsRoomFocus(window,app), let current = try? exactRoom(app), CFEqual(current,window)
            else { mark(i,"room_background"); continue }
        revealPhoto(photo,row:items[i].row,window:window,app:app)
        guard inputCounters() == initialInput else { mark(i,"user_intervened"); continue }
        guard verifiedPhoto(photo,window,app) else { mark(i,"offscreen"); continue }
        let result = readOpenedPhoto(photo,roomWindow:window,app:app,pid:pid)
        items[i].data["photoReason"] = result.status
        switch result.status {
        case "ok" where !result.text.isEmpty:
            items[i].data["photoStatus"] = "ok"; items[i].data["ocr"] = result.text
        case "visual_hint" where !result.text.isEmpty:
            items[i].data["photoStatus"] = "visual_hint"; items[i].data["visual"] = result.text
        case "no_text": items[i].data["photoStatus"] = "no_text"
        case "permission_required","unavailable": mark(i,result.status)
        default: items[i].data["photoStatus"] = "failed"
        }
    }
}

// Emits type/shape diagnostics for one row only. Never print authors, text,
// identifiers, URLs, descriptions, filenames, or numeric attribute values.
private func roomLayout(_ app:AXUIElement) throws {
    let win = try exactRoom(app), table = try messageTable(win)
    let rows = attribute(table,"AXRows") as? [AXUIElement]
    let visible = attribute(table,"AXVisibleRows") as? [AXUIElement]
    print("room_layout rows=\(rows?.count ?? -1) visible=\(visible?.count ?? -1)")
    guard let sample = (rows ?? visible)?.first else { return }
    var stack:[(AXUIElement,Int)] = [(sample,0)]
    var count = 0
    while let (node,depth) = stack.popLast(), count < 32 {
        count += 1
        let rawRole = field(node,"AXRole")
        let role = rawRole.range(of:#"^AX[A-Za-z]{1,40}$"#,options:.regularExpression) != nil ? rawRole : "unclassified"
        var shapes:[String] = []
        for attr in ["AXValue","AXTitle","AXDescription","AXIdentifier","AXSelected","AXChildren","AXVisibleChildren","AXContents","AXCells","AXRows","AXDisclosing"] {
            var obj:CFTypeRef?
            let status = AXUIElementCopyAttributeValue(node,attr as CFString,&obj)
            var settable:DarwinBoolean = false
            let setStatus = AXUIElementIsAttributeSettable(node,attr as CFString,&settable)
            var shape = "err\(status.rawValue)"
            if status == .success, let obj = obj {
                let id = CFGetTypeID(obj)
                if id == CFArrayGetTypeID() { shape = "array\((obj as? [Any])?.count ?? -1)" }
                else if id == CFStringGetTypeID() { shape = (obj as? String)?.isEmpty == true ? "emptyString" : "string" }
                else if id == CFBooleanGetTypeID() { shape = "boolean" }
                else if id == CFNumberGetTypeID() { shape = "number" }
                else if id == AXUIElementGetTypeID() { shape = "element" }
                else { shape = "type\(id)" }
            }
            shapes.append("\(attr)=\(shape)" + ((setStatus == .success && settable.boolValue) ? "*" : ""))
        }
        var actions:CFArray?
        _ = AXUIElementCopyActionNames(node,&actions)
        print("row_layout depth=\(depth) role=\(role) actions=\((actions as? [String])?.count ?? -1) " + shapes.joined(separator:" "))
        if depth < 5 { stack.append(contentsOf:children(node).reversed().map { ($0,depth+1) }) }
    }
}

private func collect(_ app: AXUIElement, _ pid: pid_t) throws {
    let window = try exactRoom(app), table = try messageTable(window)
    let visible = attribute(table,"AXVisibleRows") as? [AXUIElement]
    var rows = attribute(table,"AXRows") as? [AXUIElement]
    if rows == nil {
        let direct = children(table).filter { field($0,"AXRole") == "AXRow" }
        if !direct.isEmpty { rows = direct } else if let v = visible, !v.isEmpty { rows = v }
    }
    guard let rows = rows else { throw Failure("room_rows_unavailable") }
    var items: [Item] = [], day = "", skipped = 0, dividers = 0, blanks = 0
    var partialRead = false
    for (index,row) in rows.enumerated() {
        if index % 25 == 0 && field(window,"AXTitle") != room { throw Failure("target_room_changed") }
        guard !isLocked() else { throw Failure("mac_locked_or_logged_out") }
        let parsed = parseRow(row,day:day)
        if let date = parsed.divider { day = date; dividers += 1 }
        if parsed.placeholder { blanks += 1 }
        if parsed.partial { partialRead = true }
        if parsed.items.isEmpty && parsed.divider == nil { skipped += 1 }
        items += parsed.items
    }
    let confirmedEmpty = rows.isEmpty || (rows.count == 1 && blanks == 1)
    print("room_rows materialized=\(rows.count) visible=\(visible?.count ?? -1) messages=\(items.count) dates=\(dividers) skipped=\(skipped) placeholders=\(blanks)")
    guard !items.isEmpty || confirmedEmpty || dividers == rows.count else { throw Failure("room_rows_unrecognized") }
    // AXRows is the client's materialized history. It supplies no guarantee of a complete past transcript.
    let coverage: [String:Any] = ["partial":!confirmedEmpty,"confirmedEmpty":confirmedEmpty,
        "materializedRows":rows.count,"visibleRows":visible?.count ?? -1,"skipped":skipped,"partialRowRead":partialRead]
    guard let same = try? exactRoom(app), CFEqual(same,window) else { throw Failure("target_room_changed") }
    let plan = try callReview("plan",items,coverage)
    guard let indices = plan["photoIndexes"] as? [Int],
          indices.allSatisfy({items.indices.contains($0) && items[$0].photo != nil})
        else { throw Failure("invalid_photo_plan") }
    readPhotos(indices,items:&items,window:window,app:app,pid:pid)
    let counts = try callReview("ingest",items,coverage).filter { $0.value is NSNumber }
    let data = try JSONSerialization.data(withJSONObject:counts,options:.sortedKeys)
    print("ingested \(String(decoding:data,as:UTF8.self))")
    print("collection_completed")
}

@main struct Collector {
    static func main() {
        umask(0o077); signal(SIGPIPE,SIG_IGN)
        let args = Set(CommandLine.arguments.dropFirst())
        var delivery: Process?
        var result: Int32 = 0
        do {
            if args.contains("--request-photo-access") {
                guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw Failure("photo_access_required") }
                print("photo_access_granted"); return
            }
            if args.contains("--check-photo-access") {
                guard CGPreflightScreenCaptureAccess() else { print("photo_access_required"); exit(1) }
                print("photo_access_granted"); return
            }
            // Approved deliveries remain independent of whether KakaoTalk can be observed.
            if args.isEmpty || args == Set(["--request-access"]) {
                let worker = Process()
                worker.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
                worker.arguments = [root.appendingPathComponent("publisher.py").path,"drain"]
                do { try worker.run(); delivery = worker } catch { print("publisher_retry_deferred") }
            }
            let ask = args.contains("--request-access")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:ask] as CFDictionary
            guard AXIsProcessTrustedWithOptions(options) else { throw Failure("accessibility_permission_required") }
            if args.contains("--check-access") { print("accessibility_granted"); return }
            guard !isLocked() else { throw Failure("mac_locked_or_logged_out") }
            guard let proc = NSRunningApplication.runningApplications(withBundleIdentifier:kakaoID).first else { throw Failure("kakaotalk_not_running") }
            print("run \(ISO8601DateFormatter().string(from:Date()))")
            let app = AXUIElementCreateApplication(proc.processIdentifier)
            if args.contains("--room-layout") { try roomLayout(app); return }
            try collect(app,proc.processIdentifier)
        } catch {
            let code = (error as? Failure)?.code ?? "direct_read_io_error"
            print("stopped \(code)"); result = 1
        }
        // Keep launchd's job alive for delivery even when the observation failed.
        if let pending = delivery { pending.waitUntilExit() }
        if result != 0 { exit(result) }
    }
}
