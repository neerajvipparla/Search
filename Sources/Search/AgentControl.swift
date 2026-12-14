import AppKit
import OSLog
import SearchPluginAPI
import WebKit

// A coding agent on this Mac — Claude Code, Codex — using the window you
// already have open, when you let it.
//
// Off unless switched on in Settings › About › Developer, and the switch
// leaves a mark in the keychain as the bench's does (SwitchMark): a setting
// some other program wrote is put back to off at launch. On, Search listens
// on a Unix socket, Agent/agent.sock in its own folder: the folder 0700 and
// this user's, the socket 0600, and the other end checked for the same uid
// before a byte is read. Never on the network. `search-mcp` at the root of
// the repository is the client an agent runs.
//
// Each connection asks first. Its first line says who it is, and the window
// shows "<name> wants to use Search" with Allow and Don't Allow; nothing
// else it sends is looked at until you answer, and only a mouse click in
// that window answers. Allowed, it lasts as long as that connection does,
// or until Stop (in the column's foot or the strip, on the row of the tab
// it works in, and File › Stop Agent — never over the page, AgentBanner),
// or its window closes, or it asks nothing for five minutes. The next connection asks again, unless
// you ticked "Always allow" for it: then it is let in without asking while
// the program that started it still passes the code signature remembered,
// and it gives the same name (AgentTrust) — still with Stop, "allowed
// automatically". Up to eight agents at a time; after Don't Allow, Stop, or
// a question left unanswered, nobody asks again for a few seconds, so a
// client can't bury you in questions.
//
// A connection lost without Stop or goodbye — let go after five quiet
// minutes, or its helper started again by its client — keeps its tabs for
// half an hour (AgentHold): the next connection with the token this one
// was given takes them back, handles and all, once it is allowed. Never
// taken back, the tabs you looked at are yours and the rest close.
//
// It works in tabs of its own: opened at the end of your row, never
// selected for you, never in your session, never a script's (the bench's),
// at most sixteen at once, drawn off screen while it works with them.
// Your own tabs it can list and read only if you ticked "Let it see my open
// tabs", and it never clicks, types or goes anywhere in them, and waits on
// nothing in them but their address and title. Private tabs it never sees.
//
// What it can do is the list of verbs below, each checked here, not in the
// client: no script or CSS of its own runs in a page, only Search's
// (PageScripts), in Search's own world. Values of password, card and
// one-time-code fields never leave the page — those it fills itself, and
// any box seen as a password, stay secret for good — and pictures black out
// those, every frame, and whatever can't be read. Secret-looking values are
// taken out of the addresses it is given. No cookies, no storage, nothing
// from the keychain, no camera, microphone, screen, location or
// notifications, and no offer to save a password it signed in with. No
// files chosen, no downloads, and no address but http and https: not
// Search's own pages, Settings, extensions or file://, and no link handed
// to another app. Keys and clicks go to its page's view, never through the
// app, so none of Search's shortcuts hears them, and ⌘ and ctrl-letters
// are refused. Requests are paced to something like a person's speed, each
// step checks it is still allowed, and each is written to the unified log,
// category "Agent", without what the page says.
//
// Out of scope: another process this user trusted with Accessibility and
// input control can make up mouse events that look like a hand's.

// MARK: - consent

/// Where one connection stands with you. Plain, so its rules can be tested
/// without a socket or a window.
struct AgentConsent: Equatable {
    enum State: Equatable {
        /// Connected, and not yet said who it is.
        case connected
        /// The question is up.
        case asking
        case allowed
        case refused
        /// Stopped, gone, or the setting turned off. Nothing comes back from here.
        case ended
    }

    enum Verdict: Equatable {
        case go
        /// Held until you answer.
        case wait
        case refuse(String)
    }

    enum Use { case read, drive }

    private(set) var state: State = .connected
    /// "Let it see my open tabs", ticked when it was allowed.
    private(set) var seesTabs = false

    /// It said who it is: the question goes up. Once.
    @discardableResult
    mutating func hello() -> Bool {
        guard state == .connected else { return false }
        state = .asking
        return true
    }

    /// Your answer. Only to a question that is up.
    mutating func answer(allow: Bool, seesTabs: Bool) {
        guard state == .asking else { return }
        state = allow ? .allowed : .refused
        self.seesTabs = allow && seesTabs
    }

    mutating func end() {
        state = .ended
        seesTabs = false
        usesTabs = false
    }

    /// Let in without asking (Settings › Let agents in without asking):
    /// your tabs it may use as well as read — click, type, go elsewhere —
    /// as it does its own. Private tabs are never there at all.
    private(set) var usesTabs = false

    mutating func letUseTabs() {
        guard state == .allowed, seesTabs else { return }
        usesTabs = true
    }

    /// What a request may do now.
    func verdict(for verb: String) -> Verdict {
        switch state {
        case .connected: return verb == "hello" ? .go : .refuse("hello_first")
        case .asking: return .wait
        case .allowed: return verb == "hello" ? .refuse("said_hello") : .go
        case .refused: return .refuse("not_allowed")
        case .ended: return .refuse("stopped")
        }
    }

    /// A tab of its own it may read and drive; one of yours only read, and
    /// only if you said so — or drive too, once let in without asking.
    func may(_ use: Use, own: Bool) -> Bool {
        guard state == .allowed else { return false }
        return own || (seesTabs && (use == .read || usesTabs))
    }
}

// MARK: - rules

/// What an agent may be given, and where it may go: plain functions, tested
/// on their own (AgentControlTests).
@MainActor
enum AgentRules {
    /// An address to open or go to: http or https, with a host, and no
    /// name or password in it. A bare host is taken as https.
    static func address(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        var url = URL(string: trimmed)
        if url?.scheme == nil || url?.host == nil, !trimmed.contains(":") {
            url = URL(string: "https://" + trimmed)
        }
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// Whether a page in an agent's tab may go somewhere by itself — a link,
    /// a redirect, a script. The web, and the blank and generated pages the
    /// web makes; never Search's own pages, an extension's, a file, or a
    /// scheme some other app would be handed.
    static func mayLoad(_ url: URL) -> Bool {
        ["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
    }

    /// A key to press: "Enter", "Tab", "Escape", "Backspace", "Delete", the
    /// arrows, "Home", "End", "PageUp", "PageDown", "Space", or one
    /// character, after "shift+" or "alt+"; "ctrl+" only before a named key.
    /// Never ⌘: with it, a key is a command — copy, paste, close — and those
    /// are yours. Never ctrl and a character: Cocoa's Emacs keys (ctrl+k,
    /// ctrl+y) cut and yank text, which could carry a password's into a
    /// field that can be read.
    static func key(_ spec: String) -> (code: UInt16, characters: String, flags: NSEvent.ModifierFlags)? {
        var parts = spec.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "shift++" is shift and the plus key.
        if spec.hasSuffix("++") { parts = Array(parts.dropLast(2)) + ["+"] }
        guard let last = parts.popLast(), !last.isEmpty else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            switch part.lowercased() {
            case "shift": flags.insert(.shift)
            case "alt", "opt", "option": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: return nil
            }
        }
        func function(_ code: Int) -> String { String(Character(UnicodeScalar(UInt32(code))!)) }
        let named: [String: (UInt16, String)] = [
            "enter": (36, "\r"), "return": (36, "\r"), "tab": (48, "\t"), "escape": (53, "\u{1b}"),
            "esc": (53, "\u{1b}"), "backspace": (51, "\u{7f}"), "delete": (117, function(NSDeleteFunctionKey)),
            "arrowup": (126, function(NSUpArrowFunctionKey)), "arrowdown": (125, function(NSDownArrowFunctionKey)),
            "arrowleft": (123, function(NSLeftArrowFunctionKey)), "arrowright": (124, function(NSRightArrowFunctionKey)),
            "home": (115, function(NSHomeFunctionKey)), "end": (119, function(NSEndFunctionKey)),
            "pageup": (116, function(NSPageUpFunctionKey)), "pagedown": (121, function(NSPageDownFunctionKey)),
            "space": (49, " "),
        ]
        if let (code, characters) = named[last.lowercased()] {
            if [123, 124, 125, 126, 115, 119, 116, 121, 117].contains(code) { flags.insert(.function) }
            return (code, characters, flags)
        }
        guard last.count == 1, let character = last.first, !character.isNewline, !flags.contains(.control),
              typeable(last) else { return nil }
        return (Bench.keyCode(for: character), last, flags)
    }

    /// What wait_for waits on: text in the page, a control by role and
    /// name, a visible element by a plain selector, the address or the
    /// title. Never a selector with more than tag names, ids and classes:
    /// attribute selectors (escaped any way CSS allows), :placeholder-shown,
    /// :invalid or :autofill can each be made to answer what a field holds,
    /// a letter at a time. On one of your tabs, only its address and title.
    /// The address and title are checked here, against the address as the
    /// agent is given it (`url`, with secrets taken out of it), never in
    /// the page.
    struct Condition {
        /// For PageScripts.check: text, role, name, selector.
        var page: [String: Any] = [:]
        var url: String?
        var title: String?
        var gone = false
        var none: Bool { page.isEmpty && url == nil && title == nil }

        func met(page ok: Bool, url address: String, title said: String) -> Bool {
            var all = ok
            if let url { all = all && AgentRules.url(address).contains(url) }
            if let title { all = all && said.contains(title) }
            return gone ? !all : all
        }
    }

    /// A selector made of tag names, #ids, .classes and the combinators
    /// between them, and nothing that could look at a value: no brackets,
    /// colons, escapes or quotes.
    nonisolated static func plainSelector(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) || "-_#.>+~,* ".unicodeScalars.contains(scalar)
        }
    }

    static func condition(_ request: [String: Any], own: Bool) -> Result<Condition, AgentRefusal> {
        if let selector = request["selector"] {
            guard let text = selector as? String, plainSelector(text) else {
                return .failure(AgentRefusal(
                    code: "bad_condition",
                    message: "Only plain selectors: tag names, #id and .class, with spaces, >, + or ~ between",
                    hint: "No [attributes], :pseudo-classes, escapes or quotes: they can read what a field holds."))
            }
        }
        var out = Condition()
        for key in ["text", "role", "name", "selector"] {
            guard let value = request[key] as? String else { continue }
            guard own else {
                return .failure(AgentRefusal(code: "bad_condition", message: "On the person's tab, only url and title",
                                             hint: "Open the address in a tab of your own to wait on its content."))
            }
            out.page[key] = value
        }
        out.url = request["url"] as? String
        out.title = request["title"] as? String
        out.gone = request["gone"] as? Bool ?? false
        return .success(out)
    }

    /// A header whose value is a credential: cookies, authorization, and
    /// anything named like a token, key, secret or session. Network reads
    /// show these as "redacted" unless the agent asks for raw headers.
    nonisolated static func secretHeader(_ name: String) -> Bool {
        let name = name.lowercased()
        if ["cookie", "set-cookie", "authorization", "proxy-authorization"].contains(name) { return true }
        return name.range(of: #"token|secret|api-?key|auth|session|csrf|xsrf|password"#, options: .regularExpression) != nil
    }

    /// An address as an agent is given it: the values of anything in its
    /// query or fragment named like a password, a code or a token taken out.
    /// A sign-in sent by GET, or a link back from one, carries them there.
    nonisolated static func url(_ text: String) -> String {
        guard var parts = URLComponents(string: text) else { return text }
        let named = #"pass|pwd|^pw\d*$|^p$|^pwd?\d*$|mdp|kennwort|contrase|senha|parol|wachtwoord|losen|salasana|haslo|otp|code|token|secret|auth|key|session|sig|cvc|cvv|card|pin$"#
        func hidden(_ items: [URLQueryItem]) -> [URLQueryItem] {
            items.map { item in
                guard item.value?.isEmpty == false,
                      item.name.range(of: named, options: [.regularExpression, .caseInsensitive]) != nil else { return item }
                return URLQueryItem(name: item.name, value: "redacted")
            }
        }
        var changed = false
        if let items = parts.queryItems {
            let kept = hidden(items)
            if kept != items { parts.queryItems = kept; changed = true }
        }
        // access_token=… after the #, as OAuth hands it back.
        if let fragment = parts.fragment, fragment.contains("=") {
            var inner = URLComponents()
            inner.query = fragment
            if let items = inner.queryItems {
                let kept = hidden(items)
                if kept != items, let query = { var c = URLComponents(); c.queryItems = kept; return c.query }() {
                    parts.fragment = query
                    changed = true
                }
            }
        }
        return changed ? (parts.string ?? text) : text
    }

    /// A click on Allow, Don't Allow or Stop that came from a person: the
    /// mouse, in that window. A press through Accessibility arrives with no
    /// mouse event at all, and is refused. Events made up by another trusted
    /// process (CGEventPost, a tool with Accessibility and input access) look
    /// like a hand's, and are out of what this can tell.
    ///
    /// `NSApp.currentEvent` can be an earlier click still current when a
    /// press through Accessibility comes, so the click must also be newer
    /// than `after` (the question's first half second past), and land on
    /// the very control pressed (`on`), in the window it is in.
    static func isClick(_ event: NSEvent?, on view: NSView?, in window: NSWindow?, after: TimeInterval) -> Bool {
        guard let event, let view, let window, view.window === window,
              [.leftMouseDown, .leftMouseUp].contains(event.type),
              event.windowNumber == window.windowNumber, event.timestamp > after else { return false }
        return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    /// Text an agent may type: no control characters but tab and newline.
    /// ctrl+k is "\u{0b}" and ctrl+y "\u{19}" by another name.
    static func typeable(_ text: String) -> Bool {
        !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && !"\t\n\r".unicodeScalars.contains($0) }
    }

    /// Secret-looking values taken out of every address in a piece of text,
    /// as a page's failure says where it failed.
    nonisolated static func scrubbed(_ text: String) -> String {
        guard let found = try? NSRegularExpression(pattern: #"[a-zA-Z][a-zA-Z0-9+.\-]*://[^\s"'<>]+"#) else { return text }
        var out = text
        for match in found.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard var range = Range(match.range, in: out) else { continue }
            // Not the sentence's own full stop or colon after it.
            while range.lowerBound < range.upperBound, ".,;:!?)".contains(out[out.index(before: range.upperBound)]) {
                range = range.lowerBound..<out.index(before: range.upperBound)
            }
            out.replaceSubrange(range, with: url(String(out[range])))
        }
        return out
    }

    /// Why an agent can't use a tab this way, or nil if it can. A private
    /// tab is never there at all: not listed, not found, not said to exist.
    static func refusal(for tab: Tab, own: Bool, consent: AgentConsent, use: AgentConsent.Use) -> String? {
        if tab.shy { return "stale_page" }
        return consent.may(use, own: own) ? nil : "not_yours"
    }

    /// The name a client gives itself, as it may be shown: printable, short,
    /// and never empty. It is the client's word, and the question says whose
    /// program asked beside it.
    static func clientName(_ raw: Any?) -> String {
        let text = (raw as? String ?? "").unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) && !"“”\"".unicodeScalars.contains($0) }
        let name = String(String.UnicodeScalarView(text)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "A program" : String(name.prefix(40))
    }
}

/// How fast an agent's requests are taken: a few at once, then about five
/// a second — a quick person's speed. Too fast and they wait their turn.
struct AgentPace {
    var burst = 8.0
    var perSecond = 5.0
    private var tokens: Double?
    private var last: TimeInterval?

    /// How long the next request waits, asked at `now`.
    mutating func delay(at now: TimeInterval) -> TimeInterval {
        var have = tokens ?? burst
        if let last { have = min(burst, have + max(0, now - last) * perSecond) }
        last = now
        have -= 1
        tokens = have
        return have >= 0 ? 0 : -have / perSecond
    }
}

/// A refusal: a code an agent can branch on, what happened, what to do.
struct AgentRefusal: Error {
    let code: String
    let message: String
    var hint = ""

    var said: [String: Any] {
        var out: [String: Any] = ["code": code, "message": message]
        if !hint.isEmpty { out["hint"] = hint }
        return ["error": out]
    }
}

// MARK: - one connection's state

@MainActor
final class AgentSession: ObservableObject, Identifiable {
    let id = UUID()
    fileprivate let fd: Int32
    /// Which program connected, as macOS says: "python3, started by claude".
    let program: String
    /// What it calls itself.
    @Published fileprivate(set) var client = ""
    @Published fileprivate(set) var consent = AgentConsent()
    /// The window it asked in, and works in.
    weak var browser: Browser?
    /// When the question went up: a click in its first half second is taken
    /// as one meant for whatever was there before.
    fileprivate(set) var asked = Date()
    /// The same moment on the clock events are stamped with.
    fileprivate(set) var askedUptime: TimeInterval = 0
    fileprivate var queuedUptime: TimeInterval = 0
    fileprivate var presentedQuestion = false
    /// "Let it see my open tabs", as ticked in the question so far.
    @Published fileprivate(set) var wantsTabs = false
    /// "Always allow", as ticked in the question so far.
    @Published fileprivate(set) var wantsAlways = false
    /// Let in without asking: remembered (AgentTrust).
    @Published fileprivate(set) var auto = false
    /// The entry that let it in, suspended if you press Stop.
    fileprivate var admittedBy: RememberedAgent.ID?
    /// Just let in without asking: the column's line says so out loud for a
    /// few seconds.
    @Published fileprivate(set) var justAdmitted = false
    /// The program that started it, as its signature says, once checked at
    /// hello; nil if it couldn't be.
    @Published fileprivate(set) var launcher: AgentLauncher?
    /// The process that connected, as the kernel names it.
    fileprivate var token: audit_token_t?
    /// It said hello: no longer a silent connection.
    fileprivate var greeted = false
    /// The bench ticked "Always" for a launcher that can't be (test runs).
    fileprivate var simulated = false
    /// Working now: a request in hand, or one a moment ago. Connected and
    /// quiet, the line says so (an agent that finished its turn without
    /// disconnecting keeps its connection until it goes idle for good).
    @Published fileprivate(set) var busy = true
    /// When it last asked for something, or was last answered.
    fileprivate var stirred = Date()
    /// The tab it is working in now, wearing the dot (Tab.agentWorking).
    fileprivate weak var workingOn: Tab?

    /// Why "Always allow" isn't offered, or nil when it is.
    var noAlways: String? {
        guard AgentTrust.shared.usable else { return "this copy of Search has nowhere safe to keep it" }
        guard let launcher else { return "Search couldn't tell which program started it" }
        return launcher.unrememberable
    }

    fileprivate var source: DispatchSourceRead?
    /// What is still to be sent, and the source that sends it once the
    /// client reads again: a client that stops reading never holds the app.
    fileprivate var outbox = Data()
    fileprivate var writer: DispatchSourceWrite?
    /// Its window closing ends it, asked or allowed.
    fileprivate var closing: NSObjectProtocol?
    fileprivate var bytes = Data()
    fileprivate var inbox: [[String: Any]] = []
    /// Requests in hand: one at a time on each page (its lane), a few pages
    /// at once, so a page that is slow to load never holds another's.
    fileprivate var inFlight = 0
    fileprivate var lanes: Set<String> = []
    /// Its hello in hand: nothing else is looked at until it is answered.
    fileprivate var greeting = false
    fileprivate var working: Bool { inFlight > 0 }
    fileprivate var watch: Timer?
    @Published fileprivate(set) var networkAsking = false
    fileprivate var networkAllowed = false
    fileprivate var networkRefused = false
    fileprivate var networkDecision: ((Bool) -> Void)?
    fileprivate var networkCaptures: [Tab.ID: (key: String, web: WKWebView)] = [:]
    fileprivate var hello: (([String: Any]) -> Void)?
    fileprivate var pace = AgentPace()

    /// p1 → the tab it names. Its own tabs, and yours once listed.
    fileprivate var pages: [String: Tab.ID] = [:]
    /// The tabs it opened, and the ones those opened.
    fileprivate(set) var own: Set<Tab.ID> = []
    /// When each of its own tabs was opened: one you looked at since is
    /// yours to keep if it never comes back for it (AgentHold).
    fileprivate var born: [Tab.ID: Date] = [:]
    /// When it last worked with each tab: drawn off screen until a while
    /// after (PageRoom.draw).
    fileprivate var used: [Tab.ID: Date] = [:]
    /// p1 → the number of its last read.
    fileprivate var snaps: [String: Int] = [:]
    /// What its page handles start with, and how many it has made: a
    /// connection that takes its tabs back takes these too, so the handles
    /// it held before go on naming the same tabs.
    fileprivate var prefix = ""
    fileprivate var counter = 0
    /// Given at hello: what its helper hands back, connecting again after
    /// a connection lost without Stop or goodbye, to take its tabs back.
    fileprivate var resumeToken = ""
    /// The token it handed back at hello, if any.
    fileprivate var resumeAsked: String?
    weak var allowButton: NSView?
    weak var refuseButton: NSView?
    weak var tabsBox: NSView?
    weak var alwaysBox: NSView?
    weak var stopButton: NSView?

    fileprivate init(fd: Int32, program: String) {
        self.fd = fd
        self.program = program
        prefix = id.uuidString
    }

    fileprivate func handle(for tab: Tab) -> String {
        if let found = pages.first(where: { $0.value == tab.id }) { return found.key }
        counter += 1
        let handle = "p\(prefix)_\(counter)"
        pages[handle] = tab.id
        return handle
    }

    fileprivate func forget(_ handle: String) {
        pages[handle] = nil
        snaps[handle] = nil
    }
}

/// The tabs of a connection lost without Stop or goodbye, kept for the
/// same agent — the one with its token — to take back with their handles.
/// Nobody else may list, read or use them meanwhile; `owners` still names
/// the connection that had them (`keeper`).
private struct AgentHold {
    let keeper: UUID
    let prefix: String
    let counter: Int
    let pages: [String: Tab.ID]
    let snaps: [String: Int]
    var own: Set<Tab.ID>
    let born: [Tab.ID: Date]
    weak var browser: Browser?
}

// MARK: - the listener

@MainActor
final class AgentControl: ObservableObject {
    static let shared = AgentControl()
    static let log = Logger(subsystem: "com.officecommun.search", category: "Agent")

    /// In a folder of its own beside the session file, 0700 and this
    /// user's: a test world's is its own.
    static var folder: URL { Store.file("Agent") }
    static var socket: URL { folder.appendingPathComponent("agent.sock") }
    /// Past this much unsent, a client isn't reading, and is let go.
    static let most = 64 << 20
    /// The same, for every connection's unsent answers added up.
    static let mostAll = 128 << 20
    /// After Don't Allow or Stop, no new question for this long.
    static let quiet: TimeInterval = 10
    /// Asked nothing for this long, an allowed agent is shown as idle, and
    /// its tab's dot goes…
    static let idle: TimeInterval = 8
    /// …and for this long, let go: a client still running asks again (or is
    /// let in again, if remembered) on its next request, and takes its tabs
    /// back with its token.
    static let letGo: TimeInterval = 300
    /// The tabs of a connection lost without Stop or goodbye, kept this
    /// long for the same agent to take back (AgentHold).
    static let keep: TimeInterval = 30 * 60
    /// The longest one request waits on a page — a load, a condition, a
    /// click's navigation — and the longest before any request is answered.
    /// MCP clients give a tool call a minute (-32001 past it); the helper
    /// gives up at 55 s, so Search always answers before both.
    static let longest: TimeInterval = 45
    static let answerWithin: TimeInterval = 50
    /// Requests one agent has in hand at once, each on a page of its own.
    static let atOnce = 6
    /// Tabs one agent may have open at once: the person's browser is not
    /// its to fill with heavy pages it can't close.
    static let tabsAtOnce = 16
    /// A page of its own is drawn off screen until this long after it last
    /// worked with it, and then throttled as any page out of sight is.
    static let drawFor: TimeInterval = 60
    /// How long a script of Search's waits for a busy page to answer.
    static let pageAnswer: TimeInterval = 20
    /// Where the element lists live in each page, apart from the bench's.
    private static let key = "__searchAgent"

    /// Connections are keyed by an unguessable server-side identity. Order
    /// also determines which consent question is shown first in a window.
    @Published private(set) var sessions: [UUID: AgentSession] = [:]
    private var order: [UUID] = []
    /// Which connection a tab is the agent's of: a live one, or one whose
    /// tabs are kept for it (`holds`, by token).
    private var owners: [Tab.ID: UUID] = [:]
    private var holds: [String: AgentHold] = [:]
    var session: AgentSession? {
        orderedSessions.filter { $0.consent.state == .asking || $0.networkAsking }
            .min { $0.queuedUptime < $1.queuedUptime } ?? orderedSessions.first
    }
    var orderedSessions: [AgentSession] { order.compactMap { sessions[$0] } }
    func sessions(in browser: Browser) -> [AgentSession] { orderedSessions.filter { $0.browser === browser } }
    func question(in browser: Browser) -> AgentSession? {
        sessions(in: browser).filter { $0.consent.state == .asking || $0.networkAsking }
            .min { $0.queuedUptime < $1.queuedUptime }
    }
    private func contains(_ session: AgentSession) -> Bool { sessions[session.id] === session }
    private func owner(of tab: Tab.ID) -> AgentSession? {
        owners[tab].flatMap { sessions[$0] }
    }
    /// A tab it may work in as its own: its own, or one of yours once let
    /// in without asking (AgentConsent.usesTabs). Never another agent's,
    /// nor one kept for an agent that lost its connection.
    private func usable(_ tab: Tab, by session: AgentSession) -> Bool {
        owner(of: tab.id) === session || (owners[tab.id] == nil && session.consent.usesTabs)
    }
    /// Every tab of a window, in every space's row: the person going to
    /// another space parks the agent's tabs with the space they were in,
    /// and they are still its own.
    private func rows(_ browser: Browser) -> [Tab] { browser.tabs + browser.parkedTabs }
    private func has(_ browser: Browser?, _ tab: Tab) -> Bool {
        guard let browser else { return false }
        return browser.tabs.contains { $0.id == tab.id } || browser.parkedTabs.contains { $0.id == tab.id }
    }
    private(set) var running = false
    private var listener: Int32 = -1
    private var accepting: DispatchSourceRead?
    private var quietUntil = Date.distantPast
    /// The window showing its Stop, for the column to make room for it.
    @Published private(set) var shownIn: ObjectIdentifier?

    // MARK: starting and stopping

    func start() {
        guard !running, let fd = Self.listen() else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.accept() } }
        source.resume()
        accepting = source
        listener = fd
        running = true
        Self.log.notice("listening")
    }

    /// The listening socket, made where nobody else can reach it: in a
    /// folder this user owns, 0700, that is no link to somewhere else. The
    /// process's umask is left alone; the folder is what keeps others out
    /// between the socket being made and its mode set, and the mode is set
    /// on the socket itself, never through a link.
    static func listen() -> Int32? {
        let dir = folder.path, name = socket.lastPathComponent, path = socket.path
        try? FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(dir, 0o700) != 0, errno != EEXIST { return nil }
        // The folder opened once, never through a link, and checked as
        // opened; what can be is done relative to it. bind itself can't be:
        // macOS's bindat isn't in the SDK, and changing directory is the
        // whole process's, as the umask is. So the socket is bound by its
        // path, and the folder at that path checked afterwards to be the
        // very one opened — still this user's, 0700, never a link.
        let folderFD = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folderFD >= 0 else {
            log.error("the agent folder isn't a folder of this user's; not listening")
            return nil
        }
        defer { close(folderFD) }
        var info = stat()
        guard fstat(folderFD, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              fchmod(folderFD, 0o700) == 0 else {
            log.error("the agent folder isn't a folder of this user's; not listening")
            return nil
        }
        unlinkat(folderFD, name, 0)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < room else { close(fd); return nil }
        withUnsafeMutablePointer(to: &address.sun_path) { sun in
            sun.withMemoryRebound(to: CChar.self, capacity: room) { _ = strlcpy($0, path, room) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        var there = stat()
        guard bound == 0, lstat(dir, &there) == 0, there.st_dev == info.st_dev, there.st_ino == info.st_ino,
              fchmodat(folderFD, name, 0o600, AT_SYMLINK_NOFOLLOW) == 0, Darwin.listen(fd, 16) == 0 else {
            close(fd)
            unlinkat(folderFD, name, 0)
            return nil
        }
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    func stop() {
        for session in orderedSessions { end(session, "the setting was turned off") }
        for token in Array(holds.keys) { release(token, closing: false) }
        guard running else { return }
        accepting?.cancel()
        accepting = nil
        close(listener)
        listener = -1
        unlink(Self.socket.path)
        running = false
        Self.log.notice("closed")
    }

    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        // Only this user. The file's mode already says so; this says it
        // again, for the day the folder's permissions are not what they were.
        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            Self.log.notice("refused a connection from another user")
            return
        }
        var quietly = Int32(1)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &quietly, socklen_t(MemoryLayout<Int32>.size))
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        if sessions.count >= 8 || Date() < quietUntil {
            let busy = sessions.count >= 8
            let refusal = AgentRefusal(
                code: busy ? "too_many_agents" : "not_now",
                message: busy ? "Search already has eight coding agents" : "Search was just told no, or stopped",
                hint: busy ? "Disconnect an agent and try again." : "Ask again in a few seconds, once."
            )
            Self.write(refusal.said, to: fd)
            close(fd)
            Self.log.notice("refused a connection: \(busy ? "capacity" : "too soon", privacy: .public)")
            return
        }
        let session = AgentSession(fd: fd, program: Self.program(of: fd))
        session.token = AgentIdentity.token(of: fd)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self, weak session] in
            MainActor.assumeIsolated { if let self, let session { self.read(session) } }
        }
        // The socket goes with the source, and only then: nothing reads or
        // writes a number that may already be someone else's.
        source.setCancelHandler { close(fd) }
        session.source = source
        sessions[session.id] = session
        order.append(session.id)
        source.resume()
        // A client that connects and says nothing doesn't keep the only
        // place: hello within a few seconds, or it is let go.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak session] in
            guard let self, let session, self.contains(session), !session.greeted else { return }
            end(session, "it said nothing")
        }
        Self.log.notice("connected: \(session.program, privacy: .public)")
    }

    /// The program at the other end, and the one that started it — what the
    /// question says beside the name the client gives itself.
    static func program(of fd: Int32) -> String {
        var pid = pid_t(0)
        var size = socklen_t(MemoryLayout<pid_t>.size)
        // SOL_LOCAL, LOCAL_PEERPID.
        guard getsockopt(fd, 0, 0x002, &pid, &size) == 0, pid > 0 else { return "" }
        let (name, parent) = process(pid)
        let parentName = parent > 1 ? process(parent).name : ""
        return parentName.isEmpty || parentName == name ? name : "\(name), started by \(parentName)"
    }

    private static func process(_ pid: pid_t) -> (name: String, parent: pid_t) {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return ("", 0) }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return (name, info.kp_eproc.e_ppid)
    }

    // MARK: reading and writing

    private func read(_ session: AgentSession) {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(session.fd, &chunk, chunk.count)
        if count <= 0 {
            if count == 0 || errno != EAGAIN { end(session, "the connection closed") }
            return
        }
        session.bytes.append(contentsOf: chunk[0..<count])
        // A line that never ends is not a request, and a pile of them is
        // not something a person's pace explains.
        if session.bytes.count > 1_000_000 || session.inbox.count > 32 {
            say(AgentRefusal(code: "too_much", message: "Too much at once").said, to: session)
            end(session, "it sent too much")
            return
        }
        while let newline = session.bytes.firstIndex(of: 0x0A) {
            let line = session.bytes[session.bytes.startIndex..<newline]
            session.bytes = Data(session.bytes[session.bytes.index(after: newline)...])
            guard !line.isEmpty else { continue }
            guard var request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                say(AgentRefusal(code: "bad_request", message: "Not a JSON object").said, to: session)
                continue
            }
            // Its answer comes within answerWithin of now, however long it
            // waits behind the requests before it.
            request[Self.arrived] = ProcessInfo.processInfo.systemUptime
            session.inbox.append(request)
        }
        pump(session)
    }

    private static let arrived = " arrived"
    private static let budget = " budget"

    private func say(_ answer: [String: Any], to session: AgentSession) {
        guard contains(session) else { return }
        var out = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data(#"{"error":{"code":"internal","message":"unwritable answer"}}"#.utf8)
        out.append(0x0A)
        session.outbox.append(out)
        guard session.outbox.count <= Self.most else {
            session.outbox = Data()
            end(session, "it stopped reading")
            return
        }
        // All of them together, too: the one furthest behind goes, not
        // whichever happened to answer last.
        if sessions.values.reduce(0, { $0 + $1.outbox.count }) > Self.mostAll,
           let worst = sessions.values.max(by: { $0.outbox.count < $1.outbox.count }) {
            worst.outbox = Data()
            end(worst, "it stopped reading")
            if worst === session { return }
        }
        flush(session)
    }

    /// As much as the socket takes now; the rest when it takes more.
    private func flush(_ session: AgentSession) {
        while !session.outbox.isEmpty {
            let sent = session.outbox.withUnsafeBytes { Darwin.write(session.fd, $0.baseAddress!, $0.count) }
            if sent > 0 { session.outbox.removeFirst(sent); continue }
            if sent < 0, errno == EAGAIN { break }
            session.outbox = Data()
            if contains(session), session.consent.state != .ended { end(session, "the connection closed") }
            return
        }
        if session.outbox.isEmpty {
            session.writer?.cancel()
            session.writer = nil
        } else if session.writer == nil {
            let writer = DispatchSource.makeWriteSource(fileDescriptor: session.fd, queue: .main)
            writer.setEventHandler { [weak self, weak session] in
                MainActor.assumeIsolated { if let self, let session { self.flush(session) } }
            }
            session.writer = writer
            writer.resume()
        }
    }

    /// One small answer to a connection that never becomes a session.
    private static func write(_ answer: [String: Any], to fd: Int32) {
        guard var out = try? JSONSerialization.data(withJSONObject: answer) else { return }
        out.append(0x0A)
        _ = out.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
    }

    /// Which requests wait for which: those on one page in the order they
    /// came, those on different pages side by side. A new tab and the list
    /// of tabs wait for nothing.
    nonisolated static func lane(of request: [String: Any]) -> String? {
        switch request["do"] as? String ?? "" {
        case "tabs", "status", "bye", "open": return nil
        default:
            if let page = request["page"] as? String, !page.isEmpty { return page }
            if let element = request["element"] as? String {
                return element.split(separator: ".").first.map(String.init) ?? ""
            }
            return ""
        }
    }

    /// The next requests whose pages aren't busy, a few at a time, at the
    /// pace. Nothing passes the question, and nothing goes alongside hello.
    private func pump(_ session: AgentSession) {
        guard contains(session), !session.greeting else { return }
        var index = 0
        while contains(session), index < session.inbox.count {
            let request = session.inbox[index]
            let verb = request["do"] as? String ?? ""
            switch session.consent.verdict(for: verb) {
            case .wait:
                return
            case .refuse(let code):
                session.inbox.remove(at: index)
                say(reply(AgentRefusal(code: code, message: refusalText(code)).said, to: request), to: session)
                Self.log.notice("\(verb, privacy: .public) refused: \(code, privacy: .public)")
                continue
            case .go:
                break
            }
            if verb == "hello" {
                guard !session.working else { return }
                session.inbox.remove(at: index)
                start(request, verb: verb, lane: nil, in: session)
                return
            }
            let lane = Self.lane(of: request)
            if let lane, session.lanes.contains(lane) {
                index += 1
                continue
            }
            guard session.inFlight < Self.atOnce else { return }
            session.inbox.remove(at: index)
            start(request, verb: verb, lane: lane, in: session)
        }
    }

    private func start(_ request: [String: Any], verb: String, lane: String?, in session: AgentSession) {
        session.inFlight += 1
        if let lane { session.lanes.insert(lane) }
        if verb == "hello" {
            session.greeting = true
        } else {
            session.stirred = Date()
            if !session.busy { session.busy = true }
        }
        let delay = verb == "hello" ? 0 : session.pace.delay(at: ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak session] in
            guard let self, let session, self.contains(session) else { return }
            var request = request
            var answered = false
            let answer: ([String: Any]) -> Void = { [weak self, weak session] out in
                guard !answered, let self, let session else { return }
                answered = true
                let code = ((out["error"] as? [String: Any])?["code"] as? String) ?? "ok"
                Self.log.notice("\(verb, privacy: .public) \(request["page"] as? String ?? request["element"] as? String ?? "", privacy: .public) \(code, privacy: .public)")
                self.say(self.reply(out, to: request), to: session)
                session.inFlight -= 1
                if let lane { session.lanes.remove(lane) }
                if verb == "hello" { session.greeting = false }
                session.stirred = Date()
                self.pump(session)
            }
            // One answer, always, and in time: a page that never replies
            // doesn't hold the agent, or the next request, for ever, and a
            // request that waited behind others on its page has that much
            // less to wait on. You, answering a question, are not on a clock.
            if verb != "hello" && verb != "network_start" && !(verb == "open" && request["capture_network"] as? Bool == true) {
                let waited = ProcessInfo.processInfo.systemUptime - (request[Self.arrived] as? Double ?? ProcessInfo.processInfo.systemUptime)
                let left = Self.answerWithin - waited
                guard left >= 2 else {
                    answer(AgentRefusal(code: "busy", message: "It waited \(Int(waited)) s behind your other requests on that page",
                                        hint: "Call again once they are answered.").said)
                    return
                }
                request[Self.budget] = left - 5
                DispatchQueue.main.asyncAfter(deadline: .now() + left) {
                    answer(AgentRefusal(code: "no_answer", message: "Search had no answer within \(Int(left)) s",
                                        hint: "The page may be busy: call again, or wait_for something it shows.").said)
                }
            }
            self.run(verb, request, in: session, answer)
        }
    }

    /// How long a request may wait on its page: what it asked for, or
    /// `fallback`, never past `longest` or what is left of its time.
    private static func wait(_ request: [String: Any], _ fallback: Double) -> Double {
        let asked = (request["timeout"] as? Double) ?? (request["timeout"] as? Int).map(Double.init) ?? fallback
        return max(0, min(asked, longest, request[budget] as? Double ?? longest))
    }

    private func reply(_ out: [String: Any], to request: [String: Any]) -> [String: Any] {
        var out = out
        if let n = request["n"] { out["n"] = n }
        return out
    }

    private func refusalText(_ code: String) -> String {
        switch code {
        case "hello_first": return "Say hello first"
        case "said_hello": return "Already said"
        case "not_allowed": return "You were not allowed to use Search"
        default: return "Stopped in Search"
        }
    }

    // MARK: ending

    /// Stop from one card, or all from the File menu.
    func stopSession(_ id: UUID) {
        if let session = sessions[id] { end(session, "stopped from the window") }
    }

    func stopSession() {
        if let session { end(session, "stopped from the window") }
    }

    func stopAllSessions() {
        for session in orderedSessions { end(session, "stopped from the window") }
        // And those kept for an agent to come back to: yours now.
        for token in Array(holds.keys) { release(token, closing: false) }
    }

    /// Why a connection ended without the agent saying goodbye or you
    /// stopping it: its tabs are kept for it to take back.
    private static let lost: Set<String> = ["the connection closed", "idle", "it stopped reading"]

    private func end(_ session: AgentSession, _ why: String) {
        guard contains(session) else { return }
        let was = session.consent.state
        let keeps = was == .allowed && Self.lost.contains(why) && !session.resumeToken.isEmpty && !session.own.isEmpty
        // Stopped, let in without asking or not: never let in again without
        // asking, until you tick "Always allow" for it again in the question.
        if why.hasPrefix("stopped"), was == .allowed {
            AgentTrust.shared.suspend(client: session.client, also: session.admittedBy)
            Self.log.notice("stopped: \(session.client, privacy: .public) is asked about again from now on")
        }
        session.hello?(AgentRefusal(code: "stopped", message: "Stopped in Search").said)
        session.hello = nil
        session.networkDecision = nil
        session.networkAsking = false
        session.networkAllowed = false
        for capture in session.networkCaptures.values {
            DevToolsPackages.shared.plugin("full")?.perform("network_stop", arguments: ["capture": capture.key],
                                                            webView: capture.web) { _ in }
        }
        session.networkCaptures = [:]
        for id in session.used.keys { if let tab = tab(id, in: session.browser) { PageRoom.shared.draw(tab, false) } }
        session.used = [:]
        if keeps {
            hold(session)
        } else {
            for id in session.own { owners[id] = nil }
        }
        session.own = []
        session.consent.end()
        // What was said last goes if the socket takes it now; nothing waits.
        flush(session)
        if let closing = session.closing { NotificationCenter.default.removeObserver(closing) }
        session.closing = nil
        session.writer?.cancel()
        session.writer = nil
        session.inbox = []
        session.source?.cancel()
        session.source = nil
        work(on: nil, session)
        session.watch?.invalidate()
        session.watch = nil
        sessions[session.id] = nil
        order.removeAll { $0 == session.id }
        shownIn = orderedSessions.first(where: { $0.consent.state == .allowed })?.browser.map(ObjectIdentifier.init)
        // A question you said no to, walked away from, or an agent you
        // stopped, doesn't come straight back.
        if was == .refused || was == .asking || (was == .allowed && why.hasPrefix("stopped")) {
            quietUntil = Date().addingTimeInterval(Self.quiet)
        }
        Self.log.notice("ended: \(why, privacy: .public)")
    }

    /// Whether a session may still act: the one there is, and allowed.
    /// Asked again before every step that touches a page, so nothing it
    /// asked for runs after Stop.
    private func live(_ session: AgentSession) -> Bool {
        contains(session) && session.consent.state == .allowed
    }

    private func tab(_ id: Tab.ID, in browser: Browser?) -> Tab? {
        browser.flatMap { rows($0).first { $0.id == id } }
    }

    // MARK: tabs kept for an agent that lost its connection

    /// Its tabs, handles and reads kept under its token, out of everyone
    /// else's reach, until it comes back for them or the time is up.
    private func hold(_ session: AgentSession) {
        let token = session.resumeToken, keeper = session.id
        holds[token] = AgentHold(keeper: keeper, prefix: session.prefix, counter: session.counter,
                                 pages: session.pages, snaps: session.snaps, own: session.own,
                                 born: session.born, browser: session.browser)
        Self.log.notice("kept \(session.own.count, privacy: .public) tabs for \(session.client, privacy: .public) to take back")
        DispatchQueue.main.asyncAfter(deadline: .now() + (keepForTest ?? Self.keep)) { [weak self] in
            guard let self, self.holds[token]?.keeper == keeper else { return }
            self.release(token, closing: true)
        }
    }

    /// Kept tabs given up: yours from now on — or, `closing`, closed, all
    /// but those you have looked at since they opened, which stay yours.
    private func release(_ token: String, closing: Bool) {
        guard let hold = holds.removeValue(forKey: token) else { return }
        var closed = 0
        for id in hold.own {
            owners[id] = nil
            guard closing, let browser = hold.browser, let tab = tab(id, in: browser) else { continue }
            let looked = browser.visibleTabIDs.contains(id)
                || tab.touched.timeIntervalSince(hold.born[id] ?? .distantFuture) > 2
            if !looked {
                browser.closeAnywhere(tab)
                closed += 1
            }
        }
        Self.log.notice("tabs kept for an agent given up: \(closed, privacy: .public) closed, \(hold.own.count - closed, privacy: .public) left to you")
    }

    /// The same agent back — the token its helper was given — once it is
    /// allowed: its tabs, their handles and its last reads are its own
    /// again. Returns how many tabs came back. Anything else gets a token
    /// of its own.
    private func reclaim(_ session: AgentSession) -> Int {
        defer { if session.resumeToken.isEmpty { session.resumeToken = Self.newToken() } }
        guard let asked = session.resumeAsked, !asked.isEmpty else { return 0 }
        // Its old connection not yet seen to close, though it has: ended now.
        if let old = sessions.values.first(where: { $0 !== session && $0.resumeToken == asked }), Self.hungUp(old.fd) {
            end(old, "the connection closed")
        }
        guard !sessions.values.contains(where: { $0 !== session && $0.resumeToken == asked }),
              let hold = holds.removeValue(forKey: asked) else { return 0 }
        guard let browser = hold.browser, Browsers.all.contains(where: { $0 === browser }) else {
            for id in hold.own { owners[id] = nil }
            return 0
        }
        // Its tabs' window is where it works, and the one whose closing ends it.
        if session.browser !== browser {
            if let closing = session.closing { NotificationCenter.default.removeObserver(closing) }
            session.browser = browser
            session.closing = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: browser.window, queue: .main
            ) { [weak self, weak session] _ in
                MainActor.assumeIsolated { if let self, let session { self.end(session, "the window closed") } }
            }
        }
        let here = Set(rows(browser).map(\.id))
        let back = hold.own.intersection(here)
        for id in hold.own.subtracting(here) { owners[id] = nil }
        for id in back { owners[id] = session.id }
        session.own = back
        session.born = hold.born.filter { back.contains($0.key) }
        session.prefix = hold.prefix
        session.counter = hold.counter
        session.pages = hold.pages.filter { here.contains($0.value) }
        session.snaps = hold.snaps.filter { session.pages[$0.key] != nil }
        session.resumeToken = asked
        Self.log.notice("\(session.client, privacy: .public) took back \(back.count, privacy: .public) tabs")
        return back.count
    }

    private static func newToken() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Whether the other end of a connection has closed it, though nothing
    /// has read that yet.
    private static func hungUp(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }

    /// The bench's, in a test run: a shorter time to keep a lost connection's tabs.
    var keepForTest: TimeInterval?

    // MARK: answering the question

    /// The question's controls as drawn (AgentBanner), so a click can be
    /// told to have landed on the one it presses.
    private func clicked(_ event: NSEvent?, on view: NSView?, _ session: AgentSession) -> Bool {
        let ok = AgentRules.isClick(event, on: view, in: session.browser?.window, after: session.askedUptime + 0.5)
        if !ok { Self.log.notice("a press that was no fresh click on the question was ignored") }
        return ok
    }

    func questionShown(_ id: UUID) {
        guard let session = sessions[id], let browser = session.browser,
              question(in: browser) === session, !session.presentedQuestion else { return }
        session.asked = Date()
        session.askedUptime = ProcessInfo.processInfo.systemUptime
        session.presentedQuestion = true
    }

    /// Allow or Don't Allow, from the question in the window: only a fresh
    /// mouse click on that button (AgentRules.isClick).
    func answer(_ id: UUID, allow: Bool, event: NSEvent?) {
        guard let session = sessions[id], let browser = session.browser,
              question(in: browser) === session,
              clicked(event, on: allow ? session.allowButton : session.refuseButton, session) else { return }
        if session.networkAsking {
            session.networkAsking = false
            session.networkAllowed = allow
            session.networkRefused = !allow
            let decision = session.networkDecision
            session.networkDecision = nil
            objectWillChange.send()
            decision?(allow)
            return
        }
        decide(session, allow: allow, seesTabs: session.wantsTabs, now: Date())
    }

    func answer(allow: Bool, event: NSEvent?) {
        if let session { answer(session.id, allow: allow, event: event) }
    }

    /// "Let it see my open tabs", ticked or unticked: the same click, on
    /// the box.
    func toggleTabs(_ id: UUID, event: NSEvent?) {
        guard let session = sessions[id], let browser = session.browser,
              question(in: browser) === session, clicked(event, on: session.tabsBox, session) else { return }
        session.wantsTabs.toggle()
    }

    func toggleTabs(event: NSEvent?) {
        if let session { toggleTabs(session.id, event: event) }
    }

    /// "Always allow", ticked or unticked: the same click, on that box, and
    /// only where it is offered.
    func toggleAlways(_ id: UUID, event: NSEvent?) {
        guard let session = sessions[id], let browser = session.browser,
              question(in: browser) === session, session.noAlways == nil,
              clicked(event, on: session.alwaysBox, session) else { return }
        session.wantsAlways.toggle()
    }

    func toggleAlways(event: NSEvent?) {
        if let session { toggleAlways(session.id, event: event) }
    }

    /// For the bench's `agents click`: a mouse-up made as a hand's would
    /// be, on one of the question's controls or beside it, now or before
    /// the question was up.
    func madeClick(on which: String, inside: Bool, stale: Bool) -> NSEvent? {
        let view: NSView? = switch which {
        case "allow": session?.allowButton
        case "tabs": session?.tabsBox
        case "always": session?.alwaysBox
        default: session?.refuseButton
        }
        guard let session, let view, let window = view.window else { return nil }
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let spot = inside ? middle : NSPoint(x: middle.x, y: middle.y + view.bounds.height + 40)
        let when = stale ? session.askedUptime + 0.2 : ProcessInfo.processInfo.systemUptime
        return NSEvent.mouseEvent(with: .leftMouseUp, location: spot, modifierFlags: [], timestamp: when,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    }

    /// An allowed agent drawn in a window with nothing connected, for the
    /// offscreen pictures (AgentCardTests); nil puts it away. Test runs only.
    func showForTest(_ client: String?, in browser: Browser? = nil, busy: Bool = true,
                     auto: Bool = false, justAdmitted: Bool = false) {
        guard Store.testing else { return }
        guard let client, let browser else { sessions = [:]; order = []; owners = [:]; shownIn = nil; return }
        sessions = [:]
        order = []
        owners = [:]
        let session = AgentSession(fd: -1, program: "test")
        session.client = client
        session.browser = browser
        session.consent.hello()
        session.consent.answer(allow: true, seesTabs: false)
        session.busy = busy
        session.auto = auto
        session.justAdmitted = justAdmitted
        sessions[session.id] = session
        order.append(session.id)
        shownIn = ObjectIdentifier(browser)
    }

    /// The bench's answer, in a test run (Bench `agents`).
    func answerForTest(allow: Bool, seesTabs: Bool, always: Bool = false, simulate: Bool = false) {
        guard Store.testing else { return }
        if let session, session.networkAsking {
            session.networkAsking = false
            session.networkAllowed = allow
            session.networkRefused = !allow
            let decision = session.networkDecision
            session.networkDecision = nil
            objectWillChange.send()
            decision?(allow)
            return
        }
        if always, let session, session.noAlways == nil { session.wantsAlways = true }
        // "Always" ticked for the launcher a harness can't sign (see decide).
        if simulate, let session { session.wantsAlways = true; session.simulated = true }
        if let session { decide(session, allow: allow, seesTabs: seesTabs, now: .distantFuture) }
    }

    private func decide(_ session: AgentSession, allow: Bool, seesTabs: Bool, now: Date) {
        guard contains(session), session.consent.state == .asking,
              now.timeIntervalSince(session.asked) > 0.5 else { return }
        session.consent.answer(allow: allow, seesTabs: seesTabs)
        objectWillChange.send()
        Self.log.notice("\(allow ? "allowed" : "not allowed", privacy: .public)\(allow && seesTabs ? ", with your tabs" : "", privacy: .public)")
        // Remembered only as ticked, and only a program that can be: the
        // box isn't there otherwise, and this says so again.
        // "Always allow" ticked again: whatever Stop suspended under its
        // name may let it in again. A one-off Allow leaves it suspended.
        if allow, session.wantsAlways { AgentTrust.shared.resume(client: session.client) }
        // The bench's stand-in, in a test run, for a launcher a harness
        // can't have signed: remembered by its own requirement.
        if allow, session.simulated, Store.testing, session.noAlways != nil, let launcher = session.launcher,
           !launcher.requirement.isEmpty {
            AgentTrust.shared.rememberSimulated(client: session.client, requirement: launcher.requirement)
        }
        if allow, session.wantsAlways, session.noAlways == nil, let launcher = session.launcher,
           AgentTrust.shared.remember(client: session.client, launcher: launcher) {
            Self.log.notice("always allowed from now on: \(session.client, privacy: .public), started by \(launcher.identifier, privacy: .public) of team \(launcher.team, privacy: .public)")
        }
        if allow {
            admit(session, ["allowed": true, "seesTabs": session.consent.seesTabs])
        } else {
            let hello = session.hello
            session.hello = nil
            hello?(AgentRefusal(code: "not_allowed", message: "You were not allowed to use Search").said)
            // Said, then gone.
            DispatchQueue.main.async { [weak self, weak session] in
                if let self, let session { self.end(session, "not allowed") }
            }
        }
    }

    /// After hello, once the program that started it is known: let in at
    /// once if you said to always allow it and it still is what you said
    /// that to (AgentTrust.match, checked afresh on every connection), or
    /// the question goes up.
    private func greet(_ session: AgentSession, passed: Set<String>) {
        let trust = AgentTrust.shared
        session.consent.hello()
        session.asked = Date()
        session.askedUptime = ProcessInfo.processInfo.systemUptime
        session.queuedUptime = session.askedUptime
        session.presentedQuestion = false
        objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self, weak session] in
            guard let self, let session, self.contains(session), session.consent.state == .asking else { return }
            self.end(session, "question timed out")
        }
        // Settings › "Let agents in without asking": no question at all,
        // your tabs and network capture included. Stop still ends it.
        if session.browser?.prefs.agentsUnasked == true {
            session.auto = true
            session.networkAllowed = true
            session.consent.answer(allow: true, seesTabs: true)
            session.consent.letUseTabs()
            objectWillChange.send()
            Self.log.notice("allowed without asking: \(session.client, privacy: .public) (\(session.program, privacy: .public))")
            admitted(session)
            admit(session, ["allowed": true, "seesTabs": true, "unasked": true])
            return
        }
        guard let entry = AgentTrust.match(client: session.client, launcher: session.launcher, passed: passed,
                                           among: trust.remembered) else {
            if !trust.requirements(for: session.client).isEmpty {
                Self.log.notice("\(session.client, privacy: .public) is remembered, but what started it didn't pass: asking")
            }
            return
        }
        session.auto = true
        session.admittedBy = entry.id
        // Your tabs never without a click of yours in the question.
        session.consent.answer(allow: true, seesTabs: false)
        objectWillChange.send()
        var seen = entry
        seen.path = session.launcher?.path ?? entry.path
        trust.used(seen)
        Self.log.notice("allowed automatically: \(session.client, privacy: .public), started by \(session.launcher?.identifier ?? "", privacy: .public) of team \(session.launcher?.team ?? "", privacy: .public)")
        admitted(session)
        admit(session, ["allowed": true, "seesTabs": session.consent.seesTabs, "remembered": true])
    }

    /// Allowed, asked or not: its tabs back if it lost them, its token and
    /// the answer to its hello, Stop in the window, and its requests.
    private func admit(_ session: AgentSession, _ said: [String: Any]) {
        var said = said
        let back = reclaim(session)
        said["resume"] = session.resumeToken
        if back > 0 { said["resumed"] = back }
        let hello = session.hello
        session.hello = nil
        hello?(said)
        began(session)
        pump(session)
    }

    /// Let in without asking, said where you'll see it: the column's line
    /// (or the strip's) says so for a few seconds; with neither there — the
    /// column folded away, a page full screen — a line at the window's foot,
    /// gone in a moment.
    private func admitted(_ session: AgentSession) {
        admissions += 1
        session.justAdmitted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak session] in session?.justAdmitted = false }
        guard let browser = session.browser else { return }
        // Folded away, icons only (no room for the line), or a page full screen.
        let bare = browser.folded || browser.prefs.iconColumn || browser.active.map { browser.fillsHere($0) } == true
        if bare {
            browser.announce("\(session.client) was let in automatically — File › Stop Agent (⌃⌥⌘.) stops it")
        }
    }

    /// How many agents were let in without asking: for the bench.
    private(set) var admissions = 0

    /// Allowed: Stop goes up in its window's chrome, kept honest about
    /// whether it is working.
    private func began(_ session: AgentSession) {
        session.stirred = Date()
        session.busy = true
        shownIn = session.browser.map(ObjectIdentifier.init)
        session.watch?.invalidate()
        session.watch = Timer.scheduledTimer(withTimeInterval: Store.testing ? 0.5 : 2, repeats: true) { [weak self, weak session] _ in
            MainActor.assumeIsolated {
                guard let self, let session, self.contains(session), session.consent.state == .allowed else { return }
                self.look(at: session, now: Date())
            }
        }
    }

    private func look(at session: AgentSession, now: Date) {
        let quiet = session.working ? 0 : now.timeIntervalSince(session.stirred)
        let busy = quiet < (idleForTest ?? Self.idle)
        if session.busy != busy { session.busy = busy }
        if !busy { work(on: nil, session) }
        // Pages it hasn't worked with for a while are throttled again, as
        // any page out of sight is.
        for (id, when) in session.used where now.timeIntervalSince(when) >= Self.drawFor {
            session.used[id] = nil
            if let tab = tab(id, in: session.browser) { PageRoom.shared.draw(tab, false) }
        }
        if quiet >= (letGoForTest ?? Self.letGo) {
            // Said first, so the client knows to ask again when it next
            // needs Search, rather than taking it for Stop.
            say(["error": ["code": "idle", "message": "Let go after a while with nothing asked",
                           "hint": "Connect again when you next need Search."]], to: session)
            end(session, "idle")
        }
    }

    /// The dot goes to the tab it is working in now, and off the one before;
    /// and the page is drawn while it works with it, off screen or not.
    private func work(on tab: Tab?, _ session: AgentSession) {
        if let before = session.workingOn, before !== tab { before.agentWorking = false }
        session.workingOn = tab
        if let tab, !tab.agentWorking { tab.agentWorking = true }
        if let tab { drawn(tab, session) }
    }

    /// A page off every screen counts as covered, and WebKit stops drawing
    /// it and slows its timers: a WebGL app's canvas (Figma's) never loads,
    /// or pictures black. Drawn while the agent works with it, and a while
    /// after (drawFor).
    private func drawn(_ tab: Tab, _ session: AgentSession) {
        session.used[tab.id] = Date()
        PageRoom.shared.draw(tab, true)
    }

    /// The bench's, in a test run: shorter waits for idle and letting go.
    var idleForTest: TimeInterval?
    var letGoForTest: TimeInterval?

    /// Whether the drawn Stop sits over the page you are looking at: never.
    private var stopOverPage: Bool {
        guard let stop = session?.stopButton, let window = stop.window,
              let page = session?.browser?.active?.built, page.window === window else { return false }
        let spot = stop.convert(stop.bounds, to: nil)
        return page.convert(page.bounds, to: nil).intersects(spot)
    }

    /// For the bench's `agents`.
    var state: [String: Any] {
        // Every tab wearing the dot, in every window.
        let marked = Browsers.all.flatMap(\.tabs).filter(\.agentWorking).map { Bench.short($0) }
        let held = holds.values.reduce(0) { $0 + $1.own.count }
        guard let session else { return ["running": running, "connected": false, "sessions": 0,
                                   "pillDrawn": false, "marked": marked, "held": held] }
        let state: String = switch session.consent.state {
        case .connected: "connected"
        case .asking: "asking"
        case .allowed: "allowed"
        case .refused: "refused"
        case .ended: "ended"
        }
        return ["running": running, "connected": true, "sessions": sessions.count, "state": state,
                "networkAsking": session.networkAsking, "client": session.client,
                "program": session.program, "seesTabs": session.consent.seesTabs, "wantsTabs": session.wantsTabs,
                "drawn": session.allowButton?.window != nil && session.tabsBox?.window != nil,
                "own": session.own.count, "held": held, "auto": session.auto, "justAdmitted": session.justAdmitted, "admissions": admissions, "wantsAlways": session.wantsAlways,
                "offersAlways": session.noAlways == nil, "noAlways": session.noAlways ?? "",
                "alwaysDrawn": session.alwaysBox?.window != nil, "busy": session.busy,
                "pillDrawn": session.stopButton?.window != nil, "overPage": stopOverPage,
                "workingOn": session.workingOn.map { Bench.short($0) } ?? "", "marked": marked,
                "launcher": session.launcher.map { ["path": $0.path, "identifier": $0.identifier, "team": $0.team,
                                                     "adhoc": $0.adhoc, "signed": $0.signed] } ?? [:]]
    }

    /// A tab an agent's tab opened (Browser's createWebViewWith): its own too.
    func adopted(_ tab: Tab, from opener: Tab) {
        guard let keeper = owners[opener.id] else { return }
        owners[tab.id] = keeper
        if let session = sessions[keeper] {
            session.own.insert(tab.id)
            session.born[tab.id] = Date()
        } else if let token = holds.first(where: { $0.value.keeper == keeper })?.key {
            holds[token]?.own.insert(tab.id)
        }
    }

    func closed(_ tab: Tab) {
        if let keeper = owners[tab.id], sessions[keeper] == nil {
            owners[tab.id] = nil
            for (token, hold) in holds where hold.keeper == keeper { holds[token]?.own.remove(tab.id) }
            return
        }
        guard let session = owner(of: tab.id) else { return }
        session.born[tab.id] = nil
        session.used[tab.id] = nil
        if let capture = session.networkCaptures.removeValue(forKey: tab.id) {
            DevToolsPackages.shared.plugin("full")?.perform("network_stop", arguments: ["capture": capture.key],
                                                            webView: capture.web) { _ in }
        }
        session.own.remove(tab.id)
        owners[tab.id] = nil
        for handle in session.pages.compactMap({ $0.value == tab.id ? $0.key : nil }) { session.forget(handle) }
        if session.workingOn === tab { work(on: nil, session) }
    }

    // MARK: - the verbs

    private func withNetworkPermission(_ session: AgentSession, _ answer: @escaping ([String: Any]) -> Void,
                                       then: @escaping () -> Void) {
        if session.networkAllowed { then(); return }
        if session.networkRefused {
            answer(AgentRefusal(code: "network_not_allowed", message: "Network inspection was not allowed").said)
            return
        }
        session.asked = Date()
        session.askedUptime = ProcessInfo.processInfo.systemUptime
        session.queuedUptime = session.askedUptime
        session.presentedQuestion = false
        session.networkAsking = true
        session.networkDecision = { [weak self, weak session] allowed in
            guard let self, let session, self.live(session) else { return }
            if allowed { then() }
            else { answer(AgentRefusal(code: "network_not_allowed", message: "Network inspection was not allowed").said) }
        }
        objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self, weak session] in
            guard let self, let session, self.contains(session), session.networkAsking else { return }
            session.networkAsking = false
            session.networkRefused = true
            let decision = session.networkDecision
            session.networkDecision = nil
            self.objectWillChange.send()
            decision?(false)
        }
    }

    private func networkCall(_ command: String, on tab: Tab, session: AgentSession,
                             args: [String: Any], _ answer: @escaping ([String: Any]) -> Void) {
        guard live(session), owner(of: tab.id) === session else {
            answer(AgentRefusal(code: "stopped", message: "This agent no longer owns the tab").said)
            return
        }
        guard let plugin = DevToolsPackages.shared.plugin("full") else {
            answer(AgentRefusal(code: "network_tools_unavailable", message: "Developer Tools Full is not installed or available",
                                hint: "Install Developer Tools Full in Search Settings › About › Developer.").said)
            return
        }
        let key = session.networkCaptures[tab.id]?.key ?? UUID().uuidString
        let web = session.networkCaptures[tab.id]?.web ?? tab.web
        var arguments = args
        arguments["capture"] = key
        arguments["owner"] = session.id.uuidString
        if command == "network_start" { session.networkCaptures[tab.id] = (key, web) }
        plugin.perform(command, arguments: arguments, webView: web) { [weak self, weak session] result in
            Task { @MainActor in
                // Always one answer: network calls are off the request clock
                // (they may wait on the question), so silence would hang it.
                guard let self, let session, self.live(session), self.owner(of: tab.id) === session,
                      self.has(session.browser, tab) else {
                    session?.networkCaptures[tab.id] = nil
                    answer(AgentRefusal(code: "stale_page", message: "The tab closed or the agent stopped").said)
                    return
                }
                if result["error"] as? String == "unknown command" {
                    // A Developer Tools Full from before agents' capture.
                    session.networkCaptures[tab.id] = nil
                    answer(AgentRefusal(code: "network_tools_unavailable",
                                        message: "This Developer Tools Full is too old for agent network capture",
                                        hint: "Update Developer Tools Full in Search Settings › About › Developer.").said)
                    return
                }
                if let code = result["error"] as? String {
                    if command == "network_start" || code == "capture_interrupted" { session.networkCaptures[tab.id] = nil }
                    let hint: String = switch code {
                    case "inspector_in_use": "Close Developer Tools on that tab, or capture in another tab."
                    case "capture_interrupted": "Developer Tools opened on that tab. Call network_start again once it is closed."
                    case "too_many_captures": "Stop capture on your other tab first (network_stop)."
                    default: ""
                    }
                    let said = result["message"] as? String ?? code.replacingOccurrences(of: "_", with: " ")
                    answer(AgentRefusal(code: code, message: said, hint: hint).said)
                    return
                }
                if command == "network_stop" { session.networkCaptures[tab.id] = nil }
                var safe = result
                if let rows = safe["requests"] as? [[String: Any]] {
                    safe["requests"] = rows.map { row -> [String: Any] in
                        var row = row
                        if let url = row["url"] as? String { row["url"] = AgentRules.url(url) }
                        return row
                    }
                }
                if let url = safe["url"] as? String { safe["url"] = AgentRules.url(url) }
                if args["raw_headers"] as? Bool != true {
                    for key in ["request_headers", "response_headers"] {
                        guard let pairs = safe[key] as? [[String]] else { continue }
                        safe[key] = pairs.map { pair in
                            guard pair.count == 2, AgentRules.secretHeader(pair[0]) else { return pair }
                            return [pair[0], "redacted"]
                        }
                    }
                    safe["headers_redacted"] = true
                }
                answer(safe)
            }
        }
    }

    private func run(_ verb: String, _ request: [String: Any], in session: AgentSession, _ answer: @escaping ([String: Any]) -> Void) {
        func refuse(_ refusal: AgentRefusal) { answer(refusal.said) }
        if verb == "hello" {
            session.greeted = true
            session.client = AgentRules.clientName(request["client"])
            // Handed back by a helper whose connection was lost: its tabs, once allowed (reclaim).
            session.resumeAsked = (request["resume"] as? String).map { String($0.prefix(128)) }
            session.browser = Browsers.all.first { $0.window?.isKeyWindow == true } ?? Browsers.primary
            guard session.browser != nil else {
                refuse(AgentRefusal(code: "no_window", message: "Search has no window open"))
                end(session, "no window")
                return
            }
            session.closing = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: session.browser?.window, queue: .main
            ) { [weak self, weak session] _ in
                MainActor.assumeIsolated { if let self, let session { self.end(session, "the window closed") } }
            }
            // Answered when you answer, or when it is found remembered.
            session.hello = answer
            // Who started it, by its signature, away from the main thread
            // (the signature is checked on disk); then let in if remembered,
            // or asked.
            let token = session.token
            let requirements = AgentTrust.shared.requirements(for: session.client)
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak session] in
                let seen = token.flatMap { AgentIdentity.examine($0, against: requirements) }
                DispatchQueue.main.async {
                    guard let self, let session, self.contains(session), session.consent.state == .connected else { return }
                    session.launcher = seen?.launcher
                    self.greet(session, passed: seen?.passed ?? [])
                }
            }
            return
        }
        guard let browser = session.browser, Browsers.all.contains(where: { $0 === browser }) else {
            refuse(AgentRefusal(code: "stopped", message: "Its window was closed"))
            end(session, "the window closed")
            return
        }
        do {
            switch verb {
            case "status":
                answer(["allowed": true, "seesTabs": session.consent.seesTabs, "client": session.client])
            case "tabs":
                tabs(session, browser, answer)
            case "open":
                guard let url = AgentRules.address(request["url"] as? String ?? "") else { throw Self.badAddress }
                let capture = request["capture_network"] as? Bool == true
                if capture {
                    guard DevToolsPackages.shared.plugin("full") != nil else {
                        throw AgentRefusal(code: "network_tools_unavailable", message: "Developer Tools Full is not installed or available",
                                           hint: "Install Developer Tools Full in Search Settings › About › Developer.")
                    }
                    if !session.networkAllowed {
                        withNetworkPermission(session, answer) { [weak self, weak session] in
                            if let self, let session { self.run(verb, request, in: session, answer) }
                        }
                        return
                    }
                }
                // What to wait for once loaded, checked before any tab opens.
                let until = try Self.until(request)
                let open = session.own.filter { id in rows(browser).contains { $0.id == id } }.count
                guard open < Self.tabsAtOnce else {
                    throw AgentRefusal(code: "too_many_tabs", message: "You already have \(open) tabs open in Search",
                                       hint: "close_tab the ones you are done with (list_tabs shows them), then open again.")
                }
                let began = Date()
                let tab = browser.benchOpen(url, agent: true, group: browser.agentGroup(for: session.client), load: false)
                session.own.insert(tab.id)
                session.born[tab.id] = Date()
                owners[tab.id] = session.id
                PageRoom.shared.house(tab)
                work(on: tab, session)
                let loaded: ([String: Any]) -> Void = { [weak self] out in
                    guard let self else { return }
                    var out = out
                    if let landed = tab.address, !Self.same(landed, url) { out["redirected"] = true }
                    self.then(until, out, tab, session, began: began, within: Self.wait(request, 20), answer)
                }
                if capture {
                    networkCall("network_start", on: tab, session: session, args: [:]) { [weak self] result in
                        if result["error"] != nil {
                            browser.closeAnywhere(tab)
                            session.own.remove(tab.id)
                            answer(result)
                        } else {
                            tab.go(to: url)
                            self?.settle(tab, session, timeout: Self.wait(request, 20), loaded)
                        }
                    }
                } else {
                    tab.go(to: url)
                    settle(tab, session, timeout: Self.wait(request, 20), loaded)
                }
            case "go":
                let tab = try self.tab(request, session, browser, .drive)
                guard let url = AgentRules.address(request["url"] as? String ?? "") else { throw Self.badAddress }
                let until = try Self.until(request)
                let began = Date()
                PageRoom.shared.house(tab)
                tab.go(to: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.settle(tab, session, timeout: Self.wait(request, 20)) { out in
                        var out = out
                        if let landed = tab.address, !Self.same(landed, url) { out["redirected"] = true }
                        self?.then(until, out, tab, session, began: began, within: Self.wait(request, 20), answer)
                    }
                }
            case "back", "forward":
                let tab = try self.tab(request, session, browser, .drive)
                PageRoom.shared.house(tab)
                if verb == "back" { tab.web.goBack() } else { tab.web.goForward() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.settle(tab, session, timeout: Self.wait(request, 20), answer)
                }
            case "close":
                let tab = try self.tab(request, session, browser, .drive)
                let handle = request["page"] as? String ?? ""
                if let capture = session.networkCaptures.removeValue(forKey: tab.id) {
                    DevToolsPackages.shared.plugin("full")?.perform("network_stop", arguments: ["capture": capture.key],
                                                                    webView: capture.web) { _ in }
                }
                browser.closeAnywhere(tab)
                session.forget(handle)
                answer(["closed": handle])
            case "read":
                try read(request, session, browser, answer)
            case "click":
                try click(request, session, browser, answer)
            case "type":
                try type(request, session, browser, answer)
            case "press":
                let tab = try self.tab(request, session, browser, .drive)
                guard let key = AgentRules.key(request["key"] as? String ?? "") else {
                    throw AgentRefusal(code: "bad_key", message: "Not a key this can press",
                                       hint: "Enter, Tab, Escape, Backspace, an arrow, or one character, after shift+, alt+ or ctrl+. Never cmd.")
                }
                guard live(session) else { throw AgentRefusal(code: "stopped", message: "Stopped in Search") }
                PageRoom.shared.house(tab)
                PageRoom.shared.focus(tab)
                PageHands.key(tab.web, code: key.code, characters: key.characters, flags: key.flags)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.settle(tab, session, timeout: Self.wait(request, 10), answer)
                }
            case "scroll":
                try scroll(request, session, browser, answer)
            case "wait_for":
                try waitFor(request, session, browser, answer)
            case "shot":
                try shot(request, session, browser, answer)
            case "network_start", "network_requests", "network_request", "network_stop":
                let tab = try self.tab(request, session, browser, .drive)
                if verb == "network_start" {
                    guard DevToolsPackages.shared.plugin("full") != nil else {
                        throw AgentRefusal(code: "network_tools_unavailable", message: "Developer Tools Full is not installed or available",
                                           hint: "Install Developer Tools Full in Search Settings › About › Developer.")
                    }
                    withNetworkPermission(session, answer) { [weak self] in
                        self?.networkCall(verb, on: tab, session: session, args: request, answer)
                    }
                } else if !session.networkAllowed {
                    throw AgentRefusal(code: "network_not_allowed", message: "Network inspection was not allowed")
                } else if session.networkCaptures[tab.id] == nil {
                    throw AgentRefusal(code: "stale_request", message: "No active capture for that page")
                } else {
                    networkCall(verb, on: tab, session: session, args: request, answer)
                }
            case "bye":
                // Its tabs stay for you to look at, unless it closes them as it goes.
                var closed = 0
                if request["close_tabs"] as? Bool == true {
                    for id in session.own {
                        guard let tab = tab(id, in: browser) else { continue }
                        browser.closeAnywhere(tab)
                        closed += 1
                    }
                }
                answer(["bye": true, "closed": closed])
                DispatchQueue.main.async { [weak self] in self?.end(session, "it said goodbye") }
            default:
                throw AgentRefusal(code: "no_verb", message: "Search doesn't do “\(verb)” for an agent")
            }
        } catch let refusal as AgentRefusal {
            refuse(refusal)
        } catch {
            refuse(AgentRefusal(code: "internal", message: error.localizedDescription))
        }
    }

    private static let badAddress = AgentRefusal(
        code: "refused_address", message: "Only http and https addresses",
        hint: "Search's own pages, Settings, extensions and files are not for agents."
    )

    /// The tab a request's page handle names, if it may be used that way.
    /// A private tab is never found, and a tab of yours is read at most.
    private func tab(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ use: AgentConsent.Use) throws -> Tab {
        let handle = request["page"] as? String ?? ""
        // Its own in any space's row; one of yours in any it was listed in.
        let found = session.pages[handle].flatMap { id in tab(id, in: browser) }
        if let found, let keeper = owners[found.id], keeper != session.id {
            session.forget(handle)
            throw AgentRefusal(code: "stale_page", message: "That page belongs to another agent")
        }
        let refusal = found.map { AgentRules.refusal(for: $0, own: owner(of: $0.id) === session, consent: session.consent, use: use) }
            ?? "stale_page"
        switch refusal {
        case nil:
            // One of yours it may use: woken if asleep (as a tab restored
            // at launch is), and laid out off screen if not on yours.
            if let found, owners[found.id] == nil, session.consent.usesTabs {
                found.wake()
                PageRoom.shared.house(found, yours: true)
            }
            work(on: found, session)
            return found!
        case "not_yours":
            throw AgentRefusal(code: "not_yours", message: "That tab is the person's own: it can be read, never used",
                               hint: "Open the address in a tab of your own with open_tab.")
        default:
            if session.pages[handle] != nil { session.forget(handle) }
            throw AgentRefusal(code: "stale_page", message: "No page \(handle.isEmpty ? "given" : "“\(handle)”")", hint: "Use list_tabs or open_tab.")
        }
    }

    private func element(_ request: [String: Any], _ session: AgentSession, _ browser: Browser) throws -> (Tab, String, Int, Int) {
        let text = request["element"] as? String ?? ""
        let parts = text.split(separator: ".")
        guard parts.count == 3, parts[1].hasPrefix("s"), parts[2].hasPrefix("e"),
              let snap = Int(parts[1].dropFirst()), let index = Int(parts[2].dropFirst()) else {
            throw AgentRefusal(code: "bad_handle", message: "An element handle looks like p1.s3.e12, from read_page")
        }
        let page = String(parts[0])
        let tab = try self.tab(["page": page], session, browser, .drive)
        guard session.snaps[page] == snap else {
            throw AgentRefusal(code: "stale_element", message: "That handle is from an earlier read_page", hint: "Call read_page again.")
        }
        return (tab, page, snap, index)
    }

    /// A script of Search's, in Search's world, on the tab's page: its own
    /// tab housed off screen first; one of yours read as it is, and never
    /// woken for it. `world`: Search's own, unless a script must see into
    /// closed shadow roots (PageRoom.closedWorld). A page too busy to run
    /// it — loading, drawing — is said to be, rather than waited on for ever.
    private func page(_ tab: Tab, _ session: AgentSession, _ script: String, until: Date? = nil,
                      in world: WKContentWorld? = nil, within: TimeInterval = pageAnswer,
                      _ given: @escaping (Result<[String: Any], AgentRefusal>) -> Void) {
        var finished = false
        let done: (Result<[String: Any], AgentRefusal>) -> Void = { result in
            guard !finished else { return }
            finished = true
            given(result)
        }
        guard live(session) else {
            done(.failure(AgentRefusal(code: "stopped", message: "Stopped in Search")))
            return
        }
        // One of yours just woken for it: read once it has loaded, not the
        // empty page before.
        let unloaded = tab.address?.scheme?.hasPrefix("http") == true
            && (tab.built?.url?.absoluteString ?? "about:blank") == "about:blank"
        if !tab.bench, session.consent.usesTabs, tab.loading || unloaded {
            let limit = until ?? Date().addingTimeInterval(15)
            if Date() < limit {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.page(tab, session, script, until: limit, in: world, within: within, given)
                }
                return
            }
        }
        let web: WKWebView
        if tab.bench {
            PageRoom.shared.house(tab)
            web = tab.web
        } else if let built = tab.built, !tab.asleep {
            web = built
        } else {
            done(.failure(AgentRefusal(code: "asleep", message: "That tab is asleep, and isn't woken for an agent")))
            return
        }
        let wasOwn = owner(of: tab.id) === session
        DispatchQueue.main.asyncAfter(deadline: .now() + within) {
            done(.failure(AgentRefusal(
                code: "page_busy", message: "The page didn't answer within \(Int(within.rounded(.up))) s: it is busy loading or drawing",
                hint: "Call again in a moment, or wait_for something it shows once it is ready.")))
        }
        web.evaluateJavaScript(script, in: nil, in: world ?? Web.world) { [weak self] result in
            guard let self, live(session) else {
                done(.failure(AgentRefusal(code: "stopped", message: "Stopped in Search")))
                return
            }
            guard has(session.browser, tab),
                  (wasOwn ? owner(of: tab.id) === session : owners[tab.id] == nil) else {
                done(.failure(AgentRefusal(code: "stale_page", message: "The tab closed while reading")))
                return
            }
            switch result {
            case .failure(let error):
                done(.failure(AgentRefusal(code: "page", message: error.localizedDescription)))
            case .success(let value):
                guard let text = value as? String, let data = text.data(using: .utf8),
                      let out = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    done(.failure(AgentRefusal(code: "page", message: "The page gave nothing back")))
                    return
                }
                if let code = out["error"] as? String {
                    let stale = ["stale_element", "detached"].contains(code)
                    done(.failure(AgentRefusal(code: code, message: out["message"] as? String ?? "",
                                               hint: stale ? "Call read_page again." : "")))
                } else {
                    done(.success(out))
                }
            }
        }
    }

    private func describe(_ tab: Tab, _ session: AgentSession) -> [String: Any] {
        var out: [String: Any] = ["page": session.handle(for: tab), "url": AgentRules.url(tab.address?.absoluteString ?? ""),
                                  "title": tab.title, "loading": tab.loading]
        if let failure = tab.failure { out["failure"] = AgentRules.scrubbed(failure) }
        return out
    }

    /// Once the page has stopped loading, or the time is up. Its document
    /// loaded is all `loading: false` says: a single-page app may go on
    /// fetching and drawing (`then`).
    private func settle(_ tab: Tab, _ session: AgentSession, timeout: Double, _ answer: @escaping ([String: Any]) -> Void) {
        let limit = Date().addingTimeInterval(min(max(timeout, 0), Self.longest))
        func look() {
            guard live(session), usable(tab, by: session), has(session.browser, tab) else {
                answer(AgentRefusal(code: "stale_page", message: "The tab closed while waiting").said)
                return
            }
            session.used[tab.id] = Date()
            if !tab.loading, tab.address != nil {
                // A beat for the document's own scripts to settle.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self else { return }
                    guard live(session), usable(tab, by: session), has(session.browser, tab) else {
                        answer(AgentRefusal(code: "stale_page", message: "The tab closed while waiting").said)
                        return
                    }
                    answer(describe(tab, session))
                }
                return
            }
            guard Date() < limit else {
                var out = describe(tab, session)
                out["timeout"] = true
                answer(out)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { look() }
        }
        look()
    }

    private func tabs(_ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let all = rows(browser)
        let live = Set(all.map(\.id))
        for (handle, id) in session.pages where !live.contains(id) { session.forget(handle) }
        for id in session.own.subtracting(live) { session.own.remove(id); owners[id] = nil }
        let here = Set(browser.tabs.map(\.id))
        // Its own wherever they are; yours in the space on screen.
        let shown = all.filter { tab in
            if let keeper = owners[tab.id] { return keeper == session.id }
            return here.contains(tab.id)
                && AgentRules.refusal(for: tab, own: false, consent: session.consent, use: .read) == nil
        }
        answer(["tabs": shown.map { tab -> [String: Any] in
            var out = describe(tab, session)
            out["mine"] = owner(of: tab.id) === session
            return out
        }])
    }

    private func read(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        let tab = try self.tab(request, session, browser, .read)
        let handle = session.handle(for: tab)
        let snap = (session.snaps[handle] ?? 0) + 1
        let most = min(max(request["max_nodes"] as? Int ?? 300, 1), 2000)
        let longest = min(max(request["max_text"] as? Int ?? 20000, 0), 200_000)
        page(tab, session, PageScripts.read(key: Self.key, snap: snap, most: most, longest: longest, text: request["text"] as? Bool ?? true)) { result in
            switch result {
            case .failure(let refusal): answer(refusal.said)
            case .success(var out):
                session.snaps[handle] = snap
                let own = self.usable(tab, by: session)
                out["nodes"] = (out["nodes"] as? [[String: Any]] ?? []).map { node in
                    var node = node
                    let index = node.removeValue(forKey: "e") as? Int ?? -1
                    // Your tabs are read, never touched — no handles to touch them by —
                    // unless it was let in without asking.
                    if own { node["element"] = "\(handle).s\(snap).e\(index)" }
                    if let href = node["href"] as? String { node["href"] = AgentRules.url(href) }
                    // A frame named by its address, when it has no title.
                    if node["role"] as? String == "iframe", let named = node["name"] as? String { node["name"] = AgentRules.scrubbed(named) }
                    return node
                }
                out["page"] = handle
                out["url"] = AgentRules.url(out["url"] as? String ?? "")
                answer(out)
            }
        }
    }

    /// An element of the last read, at its middle; or a point of the page
    /// (`page`, `x`, `y`), such as a spot on a canvas no read can name —
    /// what is there looked at first, as an element is, and never a frame.
    private func click(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        let tab: Tab, page: String, script: String
        if request["element"] == nil, let x = Self.number(request["x"]), let y = Self.number(request["y"]) {
            tab = try self.tab(request, session, browser, .drive)
            page = session.handle(for: tab)
            script = PageScripts.point(x: x, y: y)
        } else {
            let (found, handle, snap, index) = try element(request, session, browser)
            tab = found
            page = handle
            script = PageScripts.touch(key: Self.key, snap: snap, index: index, how: "click", text: nil, replace: true, strict: true)
        }
        let before = tab.address
        // A page's own address change, a pushState after the click's
        // handlers, waited for this long at most.
        let settling = min(max(Self.number(request["settle"]) ?? 1, 0), 5)
        let waits = max(0.5, Self.wait(request, 10) - settling)
        self.page(tab, session, script) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let refusal): answer(refusal.said)
            case .success(let seen):
                guard self.live(session) else { return answer(AgentRefusal(code: "stopped", message: "Stopped in Search").said) }
                PageRoom.shared.focus(tab)
                guard let at = seen["at"] as? [Double], PageHands.click(tab.web, at: at) else {
                    answer(AgentRefusal(code: "not_clicked", message: "The page had nowhere to click").said)
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.settle(tab, session, timeout: waits) { out in
                        guard out["error"] == nil, tab.address == before, settling > 0 else {
                            return answer(self.clicked(out, page: page, seen: seen, moved: tab.address != before))
                        }
                        let limit = Date().addingTimeInterval(settling)
                        @MainActor func look() {
                            guard self.live(session), self.has(session.browser, tab) else {
                                return answer(AgentRefusal(code: "stale_page", message: "The tab closed while waiting").said)
                            }
                            if tab.address != before || Date() >= limit {
                                return answer(self.clicked(self.describe(tab, session), page: page, seen: seen,
                                                           moved: tab.address != before))
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { look() }
                        }
                        look()
                    }
                }
            }
        }
    }

    private func clicked(_ out: [String: Any], page: String, seen: [String: Any], moved: Bool) -> [String: Any] {
        guard out["error"] == nil else { return out }
        var out = out
        out["page"] = page
        out["navigated"] = moved
        if let role = seen["role"] as? String {
            out["clicked"] = ["role": role, "name": seen["name"] as? String ?? ""]
        }
        return out
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? Double) ?? (value as? Int).map(Double.init) ?? (value as? NSNumber)?.doubleValue
    }

    private func type(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        let (tab, _, snap, index) = try element(request, session, browser)
        let text = String((request["text"] as? String ?? "").prefix(10000))
        guard AgentRules.typeable(text) else {
            throw AgentRefusal(code: "bad_text", message: "No control characters but tab and newline",
                               hint: "Use press for Enter, Tab or Escape.")
        }
        let replace = request["replace"] as? Bool ?? true
        func touch(_ how: String, _ text: String?, _ then: @escaping ([String: Any]) -> Void) {
            page(tab, session, PageScripts.touch(key: Self.key, snap: snap, index: index, how: how, text: text, replace: replace, strict: true)) { result in
                switch result {
                case .failure(let refusal): answer(refusal.said)
                case .success(let out): then(out)
                }
            }
        }
        func finish(_ out: [String: Any]) {
            guard request["submit"] as? Bool == true else { return answer(out) }
            touch("submit", "") { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self?.settle(tab, session, timeout: Self.wait(request, 10)) { state in
                        answer(out.merging(state) { mine, _ in mine })
                    }
                }
            }
        }
        if request["keys"] as? Bool == true {
            // Real key events, into the field once focused. A field in the
            // room off screen may take the focus; one in your window you
            // are looking at never takes it from you.
            touch("focus", text) { focused in
                let web = tab.web
                if web.window === PageRoom.shared.window { web.window?.makeFirstResponder(web) }
                guard self.live(session) else { return answer(AgentRefusal(code: "stopped", message: "Stopped in Search").said) }
                PageHands.type(text, into: web)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    touch("verify", focused["want"] as? String) { finish($0) }
                }
            }
        } else {
            touch("set", text) { finish($0) }
        }
    }

    private func scroll(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        if request["element"] != nil {
            let (tab, _, snap, index) = try element(request, session, browser)
            page(tab, session, PageScripts.touch(key: Self.key, snap: snap, index: index, how: "scroll", text: nil, replace: true, strict: true)) { result in
                switch result {
                case .failure(let refusal): answer(refusal.said)
                case .success(let out): answer(out)
                }
            }
            return
        }
        let tab = try self.tab(request, session, browser, .drive)
        let dy = request["dy"] as? Double ?? 0
        let dx = request["dx"] as? Double ?? 0
        page(tab, session, PageScripts.scroll(dx: dx, dy: dy, to: request["to"] as? String)) { result in
            switch result {
            case .failure(let refusal): answer(refusal.said)
            case .success(let out): answer(out)
            }
        }
    }

    private func waitFor(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        let tab = try self.tab(request, session, browser, .read)
        let timeout = Self.wait(request, 10)
        let condition: AgentRules.Condition
        switch AgentRules.condition(request, own: usable(tab, by: session)) {
        case .failure(let refusal): throw refusal
        case .success(let made): condition = made
        }
        if condition.none {
            settle(tab, session, timeout: timeout) { out in
                if out["timeout"] as? Bool == true {
                    answer(AgentRefusal(code: "timeout", message: "Still loading after \(Int(timeout)) s", hint: Self.longer(request)).said)
                } else {
                    answer(out)
                }
            }
            return
        }
        poll(condition, on: tab, session, began: Date(), within: timeout) { result in
            switch result {
            case .success(let out): answer(out)
            case .failure(let refusal) where refusal.code == "timeout":
                answer(AgentRefusal(code: "timeout", message: refusal.message,
                                    hint: "Nothing was repeated. \(Self.longer(request)) read_page shows where the page is.").said)
            case .failure(let refusal): answer(refusal.said)
            }
        }
    }

    /// What a timeout says of the time asked for and the time given.
    private static func longer(_ request: [String: Any]) -> String {
        let asked = number(request["timeout"]) ?? 0
        return asked > longest
            ? "\(Int(longest)) s is the most one call waits, though \(Int(asked)) were asked for: call again to wait longer."
            : "Call again to wait longer (\(Int(longest)) s at most each time)."
    }

    /// Until the condition holds on the page, within `within` seconds of
    /// `began`: met, timed out, or why it can't be waited on.
    private func poll(_ condition: AgentRules.Condition, on tab: Tab, _ session: AgentSession, began: Date,
                      within: Double, _ done: @escaping (Result<[String: Any], AgentRefusal>) -> Void) {
        func look() {
            guard live(session) else { return done(.failure(AgentRefusal(code: "stopped", message: "Stopped in Search"))) }
            session.used[tab.id] = Date()
            // On your tab nothing is asked of the page: its address and title
            // are Search's to know.
            let asked: (@escaping (Result<[String: Any], AgentRefusal>) -> Void) -> Void = condition.page.isEmpty
                ? { done in done(.success(["met": true, "url": tab.address?.absoluteString ?? "", "title": tab.title])) }
                : { done in
                    let left = within - Date().timeIntervalSince(began)
                    self.page(tab, session, PageScripts.check(condition.page), within: max(1, min(Self.pageAnswer, left)), done)
                }
            asked { result in
                if case .success(let out) = result,
                   condition.met(page: out["met"] as? Bool == true, url: out["url"] as? String ?? "", title: out["title"] as? String ?? "") {
                    done(.success(["met": true, "page": session.handle(for: tab), "url": AgentRules.url(out["url"] as? String ?? ""),
                                   "title": out["title"] ?? "", "waitedMs": Int(Date().timeIntervalSince(began) * 1000)]))
                    return
                }
                if case .failure(let refusal) = result, ["bad_condition", "stopped", "stale_page"].contains(refusal.code) {
                    done(.failure(refusal))
                    return
                }
                guard Date().timeIntervalSince(began) < within else {
                    done(.failure(AgentRefusal(code: "timeout", message: "Not met within \(Int(within)) s")))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { look() }
            }
        }
        look()
    }

    /// open_tab's and navigate's `wait_for`, checked before anything moves.
    private static func until(_ request: [String: Any]) throws -> AgentRules.Condition? {
        guard let asked = request["wait_for"] else { return nil }
        guard let fields = asked as? [String: Any] else {
            throw AgentRefusal(code: "bad_condition", message: "wait_for is an object: text, url, title, selector, role, name")
        }
        switch AgentRules.condition(fields, own: true) {
        case .failure(let refusal): throw refusal
        case .success(let condition): return condition.none ? nil : condition
        }
    }

    /// A page loaded, then what it was to show, in what is left of the
    /// time: the page handle comes back either way, with `met`.
    private func then(_ until: AgentRules.Condition?, _ out: [String: Any], _ tab: Tab, _ session: AgentSession,
                      began: Date, within: Double, _ answer: @escaping ([String: Any]) -> Void) {
        guard let until, out["error"] == nil else { return answer(out) }
        poll(until, on: tab, session, began: began, within: within) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let met):
                var out = self.describe(tab, session).merging(out) { _, before in before }
                out["met"] = true
                out["url"] = met["url"] ?? out["url"]
                out["title"] = met["title"] ?? out["title"]
                out["loading"] = tab.loading
                out["waitedMs"] = met["waitedMs"]
                answer(out)
            case .failure(let refusal) where refusal.code == "timeout":
                var out = self.describe(tab, session).merging(out) { now, _ in now }
                out["met"] = false
                out["timeout"] = true
                out["hint"] = "Loaded, but what wait_for asked for didn't show within \(Int(within)) s: wait_for again, or read_page."
                answer(out)
            case .failure(let refusal):
                answer(refusal.said)
            }
        }
    }

    /// The same page as asked for, near enough: a trailing slash, a
    /// fragment or another query isn't somewhere else.
    nonisolated static func same(_ landed: URL, _ asked: URL) -> Bool {
        func trimmed(_ path: String) -> String { path.hasSuffix("/") ? String(path.dropLast()) : path }
        return landed.host?.lowercased() == asked.host?.lowercased() && trimmed(landed.path) == trimmed(asked.path)
    }

    /// A picture of its own tab only, with every secret field and card
    /// form blacked out before it leaves, and what was blacked out and why.
    private func shot(_ request: [String: Any], _ session: AgentSession, _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) throws {
        let tab = try self.tab(request, session, browser, .drive)
        let width = (request["width"] as? Double).map { min(max($0, 200), 2560) }
        let key = Self.key + "Hidden"
        // Where closed shadow roots can be looked into, what is in them is
        // found there; elsewhere every element that might hold one is
        // blacked out, a guess that takes many an empty one with it.
        let closed = PageRoom.closedWorld
        // Put back whatever happens, alive or not: the page is yours too.
        func putBack() {
            tab.web.evaluateJavaScript(PageScripts.shown(key: key), in: nil, in: Web.world) { _ in }
            if let closed { tab.web.evaluateJavaScript(PageScripts.shown(key: key), in: nil, in: closed) { _ in } }
        }
        func failed(_ result: Result<[String: Any], AgentRefusal>) -> Bool {
            guard case .failure(let refusal) = result else { return false }
            putBack()
            answer(refusal.said)
            return true
        }
        // Hidden in the page for the time of the picture, so a scroll
        // between measuring and taking it can't uncover anything; the
        // boxes are painted over as well.
        page(tab, session, PageScripts.hidden(key: key, guess: closed == nil)) { first in
            guard !failed(first), case .success(let open) = first else { return }
            let inside: (@escaping (Result<[String: Any], AgentRefusal>) -> Void) -> Void = { done in
                guard let closed else { return done(.success([:])) }
                self.page(tab, session, PageScripts.closedHidden(key: key), in: closed, done)
            }
            inside { second in
                guard !failed(second), case .success(let shut) = second else { return }
                guard self.live(session) else {
                    putBack()
                    return answer(AgentRefusal(code: "stopped", message: "Stopped in Search").said)
                }
                // A page that never draws again doesn't keep its fields
                // hidden, or the agent waiting: put back, and said.
                var pictured = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                    guard !pictured else { return }
                    pictured = true
                    putBack()
                    answer(AgentRefusal(code: "page_busy", message: "The page didn't draw within 15 s",
                                        hint: "Call again in a moment, or wait_for something it shows once it is ready.").said)
                }
                PageHands.snapshot(tab.web, width: width) { taken in
                    guard !pictured else { return }
                    pictured = true
                    putBack()
                    switch taken {
                    case .failure(let error):
                        answer(AgentRefusal(code: "no_picture", message: error.localizedDescription).said)
                    case .success(let rep):
                        let across = open["width"] as? Double ?? Double(rep.pixelsWide)
                        let scale = across > 0 ? Double(rep.pixelsWide) / across : 1
                        var boxes: [[Double]] = [], why: [String] = []
                        for found in [open, shut] {
                            let these = found["boxes"] as? [[Double]] ?? []
                            let reasons = found["why"] as? [String] ?? []
                            for (index, box) in these.enumerated() where box.count == 4 {
                                boxes.append(box)
                                why.append(index < reasons.count ? reasons[index] : "secret")
                            }
                        }
                        guard let png = Self.blackedOut(rep, boxes: boxes, scale: scale) else {
                            answer(AgentRefusal(code: "no_picture", message: "No picture").said)
                            return
                        }
                        var counts: [String: Int] = [:]
                        for reason in why { counts[reason, default: 0] += 1 }
                        let listed = zip(boxes, why).prefix(40).map { box, reason -> [String: Any] in
                            ["why": reason, "box": box.map { Int($0.rounded()) }]
                        }
                        answer(["png": png.base64EncodedString(), "width": rep.pixelsWide, "height": rep.pixelsHigh,
                                "blackedOut": boxes.count, "why": counts, "masked": listed,
                                "page": session.handle(for: tab)])
                    }
                }
            }
        }
    }

    /// The picture as a PNG, with each box (top-left CSS pixels) painted
    /// over.
    static func blackedOut(_ rep: NSBitmapImageRep, boxes: [[Double]], scale: Double) -> Data? {
        guard !boxes.isEmpty else { return rep.representation(using: .png, properties: [:]) }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.black.setFill()
        let height = Double(rep.pixelsHigh)
        // The context draws in points of the image's size; the boxes are in
        // pixels of the page.
        let points = rep.size.width > 0 ? rep.size.width / CGFloat(rep.pixelsWide) : 1
        for box in boxes {
            let x = box[0] * scale, y = box[1] * scale, w = box[2] * scale, h = box[3] * scale
            NSRect(x: x * points, y: (height - y - h) * points, width: w * points, height: h * points).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
