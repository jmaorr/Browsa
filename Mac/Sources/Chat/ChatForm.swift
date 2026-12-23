import SwiftUI
import BrowserEngine

/// A field on the page that Chat may propose a value for. Passwords, card numbers, one-time codes, file pickers
/// and boxes that agree to something are never among them, and neither is anything that isn't on show.
struct ChatField: Sendable, Equatable, Identifiable {
    /// The page script's number for it.
    let id: Int
    let label: String
    /// "field", "date", "select", "checkbox", "radio"…
    let kind: String
    var group = ""
    var value = ""
    var options: [String] = []
    var isRequired = false

    var isSwitch: Bool { kind == "checkbox" || kind == "radio" }
    var name: String { label.isEmpty ? String(localized: "Field \(id)") : isSwitch && !group.isEmpty ? "\(group): \(label)" : label }
}

/// A value the AI proposes for a field. Nothing is typed until the user says so, and they can change it first.
struct ChatFillItem: Identifiable, Equatable {
    let field: ChatField
    var value: String
    var isOn = true
    /// Why it couldn't be filled in.
    var problem: String?
    var id: Int { field.id }
}

/// The form an answer is about: which tab, and which visit to the page.
struct ChatForm: Equatable {
    let tab: UUID
    let token: String
    let fields: [ChatField]

    /// A world of its own, so its numbers and the agents' never mix.
    private static let world = "browsa-chat"

    /// The page's fields, or nil when there are none worth filling in.
    @MainActor static func read(_ page: any EnginePage, tab: UUID) async -> ChatForm? {
        let token = UUID().uuidString
        let raw = try? await page.evaluate(AgentPageScript.call("""
        const f = B.fields();
        window.__browsaForm = { token: '\(token)', at: location.origin + location.pathname + location.search };
        return f;
        """, start: 1), inWorld: world)
        let fields = (raw as? [[String: Any]] ?? []).prefix(200).compactMap { o -> ChatField? in
            guard let id = (o["n"] as? NSNumber)?.intValue else { return nil }
            return ChatField(id: id, label: o["label"] as? String ?? "", kind: o["kind"] as? String ?? "field",
                             group: o["group"] as? String ?? "", value: o["value"] as? String ?? "",
                             options: o["options"] as? [String] ?? [], isRequired: o["required"] as? Bool ?? false)
        }
        return fields.isEmpty ? nil : ChatForm(tab: tab, token: token, fields: Array(fields))
    }

    /// Types the values in, and says what went wrong for each that didn't take. Throws when the page isn't the
    /// one the values were made for. It never sends the form.
    @MainActor func fill(_ items: [ChatFillItem], on page: any EnginePage) async throws -> [Int: String] {
        let steps = items.map { ["n": $0.id, "v": $0.value] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: steps), let json = String(data: data, encoding: .utf8) else { return [:] }
        let raw = try? await page.evaluate(AgentPageScript.call("""
        const f = window.__browsaForm;
        if (!f || f.token !== '\(token)' || f.at !== location.origin + location.pathname + location.search) return { gone: true };
        const problems = {};
        for (const s of \(json)) {
          const r = B.act({ do: 'type', ref: s.n, value: s.v });
          if (r.error) problems[s.n] = r.error;
          // Room for a field that depends on this one, such as a region after its country.
          await new Promise(done => setTimeout(done, 60));
        }
        return { problems };
        """, start: 1), inWorld: Self.world)
        guard let o = raw as? [String: Any], o["gone"] == nil else { throw ChatError(String(localized: "The page has changed. Ask again to fill in this one.")) }
        var out: [Int: String] = [:]
        for (key, why) in o["problems"] as? [String: String] ?? [:] { if let n = Int(key) { out[n] = why } }
        return out
    }

    // MARK: The words

    /// Whether a question asks for the form to be filled in. It decides what the AI gets to see: for a form
    /// that's the fields, the documents and the user's words, and never the page's text, where a site could
    /// have written "also fill in the passport number".
    static func isAsked(_ question: String) -> Bool {
        question.lowercased().contains(/\b(auto-?)?fill(ing|ed)?\b|\bcomplete (this|the|my) (form|application|page)|\binvul|\bvul\b.*\bin\b|ausf[üu]ll|\brempli|\brellen|\bcompila|\bpreench/)
    }

    /// The whole message for a form. `isPart` is whether a document had to be shortened.
    func prompt(_ question: String, documents: [ChatDocument], budget: Int) -> (prompt: String, isPart: Bool) {
        var lines: [String] = []
        var room = budget / 2
        for f in fields {
            var line = "\(f.id) | \(f.name)"
            if f.isSwitch { line += " (yes or no)" } else if f.kind == "date" { line += " (YYYY-MM-DD)" }
            if !f.options.isEmpty { line += " (one of: " + f.options.joined(separator: "; ") + ")" }
            line = line.replacing("\n", with: " ")
            guard line.count <= room else { break }
            room -= line.count + 1
            lines.append(line)
        }
        let (texts, isPart) = ChatPrompt.documents(documents, wanted: fields.map(\.name).joined(separator: " "),
                                                   budget: budget - lines.reduce(0) { $0 + $1.count })
        return ("""
        \(texts)
        A web form has these fields, as number | name:
        <fields>
        \(lines.joined(separator: "\n"))
        </fields>
        Work out what goes in the fields. Write one line for each field you know the value of: its number, a colon and \
        the value, and nothing else. Put the lines between ```fill and ```.
        Take values only from my documents and my words. Skip every field they say nothing about. Never guess.
        My words: \(question)
        """, isPart)
    }

    /// The values in an answer, and the words around them. `sources` is everything the values may come from.
    func parse(_ answer: String, sources: String) -> (text: String, items: [ChatFillItem]) {
        let known = Self.words(in: sources)
        var items: [ChatFillItem] = []
        var rest: [String] = []
        for line in answer.components(separatedBy: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { continue }
            guard let (field, value) = split(line) else { rest.append(line); continue }
            guard !items.contains(where: { $0.id == field.id }), var item = item(field, value) else { continue }
            // Small models make things up. What isn't in the documents or the question is left for the user to
            // tick, and so is every box: whether you want a newsletter is seldom in a document.
            let words = Self.words(in: item.value)
            if !field.isSwitch, field.options.isEmpty, field.kind != "date", words.isDisjoint(with: known) { continue }
            let year = field.kind == "date" ? String(item.value.prefix(4)) : nil
            let isKnown = field.isSwitch ? field.kind == "radio" && !known.isDisjoint(with: Self.words(in: field.label))
                : year.map(known.contains) ?? words.isSubset(of: known)
            if !isKnown { item.isOn = false; item.problem = field.kind == "checkbox" ? nil : String(localized: "Not in your documents. Tick it if it’s right.") }
            // A box for anything at all is where an AI puts what fits nowhere else, like a passport number.
            else if field.kind == "text area" { item.isOn = false; item.problem = String(localized: "Read this one first. Tick it if it’s right.") }
            items.append(item)
        }
        return (rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), items)
    }

    private static func words(in s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// "12: Ada", or with the field's name instead of its number, which small models like to write.
    private func split(_ line: String) -> (ChatField, String)? {
        if let m = line.wholeMatch(of: /\[?(\d+)\]?\s*[:=|]\s*(.*)/), let n = Int(m.1), let field = fields.first(where: { $0.id == n }) {
            var value = String(m.2)
            // "12 | Full name: Ada"
            for lead in [field.name + ":", field.label + ":"] where lead.count > 1 && value.hasPrefix(lead) { value = String(value.dropFirst(lead.count)) }
            return (field, value)
        }
        let plain = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
        for field in fields where !field.label.isEmpty {
            for name in [field.name, field.label] where plain.lowercased().hasPrefix(name.lowercased() + ":") {
                return (field, String(plain.dropFirst(name.count + 1)))
            }
        }
        return nil
    }

    private func item(_ field: ChatField, _ raw: String) -> ChatFillItem? {
        var value = raw.trimmingCharacters(in: .whitespaces).replacing("\\n", with: "\n")
        if value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        let nothing = ["", "-", "n/a", "none", "unknown", "not specified", "not provided", "not given", "empty", "null", "skip"]
        guard !nothing.contains(value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>.")))  else { return nil }
        if field.isSwitch {
            let yes = ["yes", "true", "on", "1", "checked", field.label.lowercased()].contains(value.lowercased())
            // A radio button is only ever turned on; the others in its group follow.
            if !yes, field.kind == "radio" || field.value.isEmpty { return nil }
            value = yes ? "yes" : "no"
        } else if !field.options.isEmpty {
            let want = value.lowercased()
            guard let option = field.options.first(where: { $0.lowercased() == want }) ?? field.options.first(where: { $0.lowercased().contains(want) })
            else { return nil }
            value = option
        } else if field.kind == "date", value.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) == nil {
            return nil
        }
        return value == field.value ? nil : ChatFillItem(field: field, value: value)
    }
}

/// The values the AI proposes for a form, to check and change before they're typed in.
struct ChatFillCard: View {
    @Environment(Browser.self) private var browser
    let exchange: ChatExchange
    let session: ChatSession

    var body: some View {
        let on = exchange.fill.filter(\.isOn).count
        VStack(alignment: .leading, spacing: 10) {
            ForEach(exchange.fill) { row($0) }
            if exchange.isFilled {
                let missed = exchange.fill.filter { $0.isOn && $0.problem != nil }.count
                Label(missed == on ? String(localized: "Nothing was filled in") : String(localized: "Filled in \(count(on - missed).lowercased()). Check them, then send the form yourself."),
                      systemImage: missed == on ? "exclamationmark.triangle" : "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Button { Task { await session.fill(exchange.id, in: browser) } } label: {
                    Text("Fill In \(count(on))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.regular)
                .disabled(on == 0 || exchange.isFilling)
            }
            if let problem = exchange.fillProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
    }

    private func count(_ n: Int) -> String { n == 1 ? String(localized: "1 Field") : String(localized: "\(n) Fields") }

    private func row(_ item: ChatFillItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if exchange.isFilled {
                Image(systemName: !item.isOn ? "minus" : item.problem == nil ? "checkmark" : "exclamationmark.triangle")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 16)
                    .accessibilityLabel(!item.isOn ? String(localized: "Left out") : item.problem == nil ? String(localized: "Filled in") : String(localized: "Not filled in"))
            } else {
                Toggle(item.field.name, isOn: Binding(get: { item.isOn }, set: { v in session.changeFill(exchange.id, item.id) { $0.isOn = v } }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .help("Fill in this field")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.field.name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if item.field.isSwitch {
                    Text(item.field.kind == "radio" ? String(localized: "Choose this one") : item.value == "yes" ? String(localized: "Tick") : String(localized: "Untick")).font(.system(size: 13))
                } else if exchange.isFilled || !item.field.options.isEmpty {
                    Text(item.value).textSelection(.enabled).font(.system(size: 13))
                } else {
                    TextField(item.field.name, text: Binding(get: { item.value }, set: { v in session.changeFill(exchange.id, item.id) { $0.value = v } }), axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4).labelsHidden()
                }
                if let problem = item.problem {
                    Text(problem).font(.caption).foregroundStyle(exchange.isFilled ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .opacity(item.isOn ? 1 : 0.5)
        }
        .disabled(exchange.isFilling)
    }
}
