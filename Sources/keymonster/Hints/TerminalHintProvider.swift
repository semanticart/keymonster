import Foundation
import JavaScriptCore
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.providers")

/// A JavaScriptCore-backed matcher for Kitty hint mode (`hint-providers/*.js`).
///
/// A script defines a global `matcher(screen)` function plus optional top-level
/// defaults (`actionKey`, `actionLabel`, `actor`, `kind`, `actions`). `screen`
/// is `{ text, cwd }`, where `text` is the screen with soft-wrapped rows joined.
/// `matcher` returns candidate matches (`{ value?, match?, start?, end?, kind?,
/// summary?, actionKey?, actionLabel?, actor?, defaultAction?, actions? }`).
final class TerminalHintProvider {
    struct LoadError: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    private struct ResolvedRange {
        let start: Int
        let end: Int
        let value: String
    }

    private struct TopDefaults {
        let kind: String
        let actionKey: Character?
        let actionLabel: String?
        let actor: String?
        let actions: [[String: Any]]?
    }

    let name: String
    private(set) var lastError: String?
    private var lastLoggedError: String?
    private let context: JSContext
    private let matcher: JSValue
    private let defaults: TopDefaults

    init(name: String, source: String) throws {
        guard let context = JSContext() else {
            throw LoadError(description: "could not create a JavaScript context")
        }
        var loadError: String?
        context.exceptionHandler = { _, exception in loadError = Self.describe(exception) }
        context.evaluateScript(source)
        if let loadError { throw LoadError(description: loadError) }
        guard let matcher = Self.globalBinding("matcher", in: context), matcher.isObject else {
            throw LoadError(description: "does not define a matcher(screen) function")
        }

        let defaultKind = Self.jsString(Self.globalBinding("kind", in: context))
            ?? Self.defaultKind(forFileName: name)
        let topActionsValue = Self.globalBinding("actions", in: context)
        let topActions = (topActionsValue?.isArray == true)
            ? topActionsValue?.toArray() as? [[String: Any]]
            : nil
        self.defaults = TopDefaults(
            kind: defaultKind.uppercased(),
            actionKey: Self.parseKey(Self.jsString(Self.globalBinding("actionKey", in: context))),
            actionLabel: Self.jsString(Self.globalBinding("actionLabel", in: context)),
            actor: Self.jsString(Self.globalBinding("actor", in: context)),
            actions: topActions
        )
        self.name = name
        self.context = context
        self.matcher = matcher
        context.exceptionHandler = { [weak self] _, exception in
            self?.lastError = Self.describe(exception)
        }
    }

    func matches(
        in layout: TerminalLinks.Layout,
        cwd: String?
    ) -> [(provider: ProviderTarget, spans: [CellSpan])] {
        lastError = nil
        let screen: [String: Any] = ["text": layout.haystack, "cwd": cwd ?? ""]
        let result = matcher.call(withArguments: [screen])
        if lastError == nil, let result, !result.isUndefined, !result.isNull, !result.isArray {
            lastError = "matcher must return an array"
        }
        logRuntimeErrorIfNew()
        guard let items = result?.toArray() else { return [] }

        var output: [(provider: ProviderTarget, spans: [CellSpan])] = []
        for case let item as [String: Any] in items {
            output.append(contentsOf: targets(from: item, layout: layout, cwd: cwd))
        }
        return output
    }

    private func targets(
        from item: [String: Any],
        layout: TerminalLinks.Layout,
        cwd: String?
    ) -> [(provider: ProviderTarget, spans: [CellSpan])] {
        let resolved = resolveRanges(in: layout.haystack, from: item)
        guard !resolved.isEmpty else { return [] }

        let value = resolved[0].value
        let actions = parseActions(from: item, value: value)
        let defaultAction = parseActionTarget(
            item["defaultAction"],
            value: value,
            fallbackActor: Self.nonEmpty(item["actor"]) ?? defaults.actor
        )
        guard defaultAction != nil || !actions.isEmpty else { return [] }

        let kind = (Self.nonEmpty(item["kind"]) ?? defaults.kind).uppercased()
        let summary = Self.nonEmpty(item["summary"]) ?? value
        let target = ProviderTarget(
            kind: kind,
            value: value,
            summary: summary,
            cwd: cwd,
            defaultAction: defaultAction,
            actions: actions
        )
        return resolved.compactMap { entry in
            let spans = layout.spans(forUTF16Start: entry.start, end: entry.end)
            guard !spans.isEmpty else { return nil }
            return (target, spans)
        }
    }

    private func resolveRanges(
        in haystack: String,
        from item: [String: Any]
    ) -> [ResolvedRange] {
        let nsText = haystack as NSString
        let explicitValue = Self.nonEmpty(item["value"]) ?? Self.nonEmpty(item["match"])
        if let start = Self.parseInt(item["start"]), let end = Self.parseInt(item["end"]),
           start >= 0, end > start, end <= nsText.length {
            let slice = nsText.substring(with: NSRange(location: start, length: end - start))
            let value = explicitValue ?? slice
            return value.isEmpty ? [] : [ResolvedRange(start: start, end: end, value: value)]
        }
        guard let query = explicitValue else { return [] }
        return Self.allRanges(of: query, in: nsText).map {
            ResolvedRange(start: $0.location, end: $0.location + $0.length, value: query)
        }
    }

    private func parseActions(from item: [String: Any], value: String) -> [ProviderAction] {
        let itemActor = Self.nonEmpty(item["actor"]) ?? defaults.actor
        if let rawList = item["actions"] as? [[String: Any]] {
            return rawList.compactMap { parseAction($0, value: value, fallbackActor: itemActor) }
        }
        if item["actionKey"] != nil || item["actionLabel"] != nil || item["actor"] != nil
            || item["url"] != nil || item["copy"] != nil {
            var merged = item
            if merged["actionKey"] == nil, let key = defaults.actionKey {
                merged["actionKey"] = String(key)
            }
            if merged["actionLabel"] == nil, let label = defaults.actionLabel {
                merged["actionLabel"] = label
            }
            if let single = parseAction(merged, value: value, fallbackActor: itemActor) {
                return [single]
            }
        }
        if let defaultList = defaults.actions {
            return defaultList.compactMap { parseAction($0, value: value, fallbackActor: itemActor) }
        }
        if let key = defaults.actionKey, let label = defaults.actionLabel, let actor = itemActor {
            return [ProviderAction(actionKey: key, actionLabel: label, subtitle: nil, target: .script(actor))]
        }
        return []
    }

    private func parseAction(
        _ dict: [String: Any],
        value: String,
        fallbackActor: String?
    ) -> ProviderAction? {
        guard let key = Self.parseKey(dict["actionKey"]),
              let label = Self.nonEmpty(dict["actionLabel"]),
              let target = parseActionTarget(dict, value: value, fallbackActor: fallbackActor) else {
            return nil
        }
        return ProviderAction(
            actionKey: key,
            actionLabel: label,
            subtitle: Self.nonEmpty(dict["subtitle"]),
            target: target
        )
    }

    private func parseActionTarget(
        _ raw: Any?,
        value: String,
        fallbackActor: String?
    ) -> ProviderAction.Target? {
        guard let dict = raw as? [String: Any] else { return nil }
        if let copyBool = dict["copy"] as? Bool, copyBool {
            return .copy(value)
        }
        if let copyText = Self.nonEmpty(dict["copy"]) {
            return .copy(copyText)
        }
        if let url = Self.nonEmpty(dict["url"]) {
            return .url(url)
        }
        if let actor = Self.nonEmpty(dict["actor"]) ?? fallbackActor {
            return .script(actor)
        }
        return nil
    }

    private func logRuntimeErrorIfNew() {
        guard let lastError else {
            lastLoggedError = nil
            return
        }
        guard lastError != lastLoggedError else { return }
        lastLoggedError = lastError
        log.error("hint provider \(self.name, privacy: .public) failed: \(lastError, privacy: .public)")
    }
}

private extension TerminalHintProvider {
    static func describe(_ exception: JSValue?) -> String {
        guard let exception else { return "unknown error" }
        let message = exception.toString() ?? "unknown error"
        if let line = exception.objectForKeyedSubscript("line"), line.isNumber {
            return "\(message) (line \(line.toInt32()))"
        }
        return message
    }

    static func nonEmpty(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func jsString(_ value: JSValue?) -> String? {
        guard let value, value.isString else { return nil }
        return nonEmpty(value.toString())
    }

    static func globalBinding(_ name: String, in context: JSContext) -> JSValue? {
        context.evaluateScript("typeof \(name) !== 'undefined' ? \(name) : undefined")
    }

    static func parseKey(_ raw: Any?) -> Character? {
        guard let text = nonEmpty(raw)?.lowercased(), text.count == 1,
              let char = text.first, char.isASCII, char.isLetter else {
            return nil
        }
        return char
    }

    static func parseInt(_ raw: Any?) -> Int? {
        if let intValue = raw as? Int { return intValue }
        if let number = raw as? NSNumber { return number.intValue }
        return nil
    }

    static func defaultKind(forFileName name: String) -> String {
        let stem = ((name as NSString).deletingPathExtension).trimmingCharacters(in: .whitespaces)
        return stem.isEmpty ? "MATCH" : stem
    }

    static func allRanges(of needle: String, in haystack: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        while location < haystack.length {
            let search = NSRange(location: location, length: haystack.length - location)
            let found = haystack.range(of: needle, options: [], range: search)
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            location = found.location + found.length
        }
        return ranges
    }
}

/// Loads and caches `hint-providers/*.js` scripts off `Application Support/keymonster/`
/// and executes them thread-safely during background Kitty scans.
final class TerminalHintProviderStore: @unchecked Sendable {
    static let shared = TerminalHintProviderStore()
    static let directoryName = "hint-providers"

    private let lock = NSLock()
    private var cache: [URL: (signature: [String], providers: [TerminalHintProvider])] = [:]

    static func defaultDirectory() -> URL {
        BookmarksStore.defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent(directoryName)
    }

    func clearCache() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }

    func matches(
        in layout: TerminalLinks.Layout,
        cwd: String?,
        directory: URL = defaultDirectory()
    ) -> [(provider: ProviderTarget, spans: [CellSpan])] {
        lock.lock()
        defer { lock.unlock() }

        let key = directory.standardizedFileURL
        let signature = Self.directorySignature(at: key)
        let providers: [TerminalHintProvider]
        if let cached = cache[key], cached.signature == signature {
            providers = cached.providers
        } else {
            providers = Self.load(from: key)
            cache[key] = (signature, providers)
        }
        return providers.flatMap { $0.matches(in: layout, cwd: cwd) }
    }

    static func load(
        from directory: URL = defaultDirectory(),
        onFailure: (String, String) -> Void = { name, reason in
            log.error("hint provider \(name, privacy: .public) not loaded: \(reason, privacy: .public)")
        }
    ) -> [TerminalHintProvider] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var providers: [TerminalHintProvider] = []
        let scripts = files
            .filter { $0.pathExtension == "js" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in scripts {
            let name = file.lastPathComponent
            guard let source = try? String(contentsOf: file, encoding: .utf8) else {
                onFailure(name, "could not be read as UTF-8 text")
                continue
            }
            do {
                providers.append(try TerminalHintProvider(name: name, source: source))
            } catch {
                onFailure(name, "\(error)")
            }
        }
        return providers
    }

    private static func directorySignature(at directory: URL) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys
        )) ?? []
        return files
            .filter { $0.pathExtension == "js" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { file in
                let resolved = file.resolvingSymlinksInPath()
                let values = try? resolved.resourceValues(forKeys: Set(keys))
                let mtime = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? -1
                let size = values?.fileSize ?? -1
                return "\(file.lastPathComponent):\(mtime):\(size)"
            }
    }
}
