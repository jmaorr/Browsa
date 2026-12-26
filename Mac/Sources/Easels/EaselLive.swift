import AppKit
import BrowserCore
import SwiftUI

/// One easel with several people at it: everyone's changes, pictures and pointers, straight between their Macs.
/// It lasts as long as the one who shares it
/// has Browsa open; when they stop, everyone keeps what they have.
@MainActor @Observable
final class EaselLive {
    struct Person: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var color: Int
        /// Where they point, on the canvas.
        var x: Double?, y: Double?
        var selection: UUID?
    }

    private enum Kind: UInt8 { case changes = 1, person, picture, gone, end }

    let invite: LiveInvite
    let isHost: Bool
    private(set) var state = LiveRoom.State.looking
    /// Everyone else.
    private(set) var people: [Person] = []
    @ObservationIgnored private weak var easel: Easel?
    @ObservationIgnored private let room: LiveRoom
    @ObservationIgnored private(set) var board: LiveBoard<EaselItem>
    /// Who is on which connection, for the one who shares it.
    @ObservationIgnored private var links: [Int: UUID] = [:]
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var pointing: Task<Void, Never>?
    @ObservationIgnored private var self_: Person

    /// This Mac, the same each time, so its work is still its own the next time.
    static let me: UUID = {
        if let s = UserDefaults.standard.string(forKey: "easelPeer"), let id = UUID(uuidString: s) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: "easelPeer")
        return id
    }()

    static let nameKey = "easelName"
    static var name: String {
        let own = UserDefaults.standard.string(forKey: nameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? NSFullUserName().split(separator: " ").first.map(String.init) ?? String(localized: "Someone") : String(own.prefix(40))
    }

    init(_ invite: LiveInvite, isHost: Bool, easel: Easel) {
        self.invite = invite; self.isHost = isHost; self.easel = easel
        room = LiveRoom(invite, isHost: isHost)
        let had = (try? Data(contentsOf: easel.livePath)).flatMap { try? JSONDecoder().decode(LiveBoard<EaselItem>.self, from: $0) }
        board = had.flatMap { $0.me == Self.me ? $0 : nil } ?? LiveBoard(me: Self.me)
        self_ = Person(id: Self.me, name: Self.name, color: Int(Self.me.uuid.0) % EaselColor.all.count)
        // What was done since the last time, or everything the first time.
        _ = board.changes(title: easel.file.title, items: easel.sentItems)
        room.hostOnly = [Kind.gone.rawValue, Kind.end.rawValue]
        room.onState = { [weak self] in self?.state = $0 }
        room.onJoin = { [weak self] in self?.greet($0) }
        room.onLeave = { [weak self] in self?.left($0) }
        room.onMessage = { [weak self] kind, data, from in self?.take(kind, data, from) }
        room.start()
    }

    func close() {
        if isHost { room.send(Kind.end.rawValue, Data()) }
        flush()
        sending?.cancel(); pointing?.cancel()
        keep()
        let room = room
        // A moment for the goodbye to leave.
        Task { try? await Task.sleep(for: .milliseconds(300)); room.close() }
        people = []
    }

    private func send(_ kind: Kind, _ value: some Encodable, to one: Int? = nil) {
        if let data = try? JSONEncoder().encode(value) { room.send(kind.rawValue, data, to: one) }
    }

    /// Everything here, to someone who just came in. Both sides do it, so work done apart is merged.
    private func greet(_ n: Int) {
        send(.changes, board.everything, to: n)
        send(.person, self_, to: n)
        if isHost { for p in people { send(.person, p, to: n) } }
        guard let easel else { return }
        for item in easel.file.items where item.kind.hasPicture { sendPicture(item.id, to: n) }
    }

    private func left(_ n: Int) {
        guard isHost else { people = []; return }
        guard let id = links.removeValue(forKey: n) else { return }
        withAnimation(Motion.snappy) { people.removeAll { $0.id == id } }
        send(.gone, id)
    }

    // MARK: Out

    /// Something changed here. Gathered for a moment, so a drag is thirty messages a second and not hundreds.
    func changed() {
        guard sending == nil else { return }
        sending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        sending = nil
        guard let easel else { return }
        let changes = board.changes(title: easel.file.title, items: easel.sentItems)
        if !changes.isEmpty { send(.changes, changes); keepSoon() }
    }

    func point(at p: CGPoint?, selection: UUID?) {
        self_.x = p.map { Double($0.x) }; self_.y = p.map { Double($0.y) }; self_.selection = selection
        guard pointing == nil, !people.isEmpty else { return }
        pointing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            pointing = nil
            send(.person, self_)
        }
    }

    func select(_ id: UUID?) { point(at: self_.x.flatMap { x in self_.y.map { CGPoint(x: x, y: $0) } }, selection: id) }

    func rename() {
        self_.name = Self.name
        send(.person, self_)
    }

    /// The picture itself, never the page: nobody else's Mac visits it with their sign-ins.
    func sendPicture(_ id: UUID, to one: Int? = nil) {
        // The card first: a picture of something they don't have yet is dropped.
        if one == nil { flush() }
        guard let easel, let image = easel.picture(id), let data = Self.packed(image) else { return }
        var out = withUnsafeBytes(of: id.uuid) { Data($0) }
        out.append(data)
        room.send(Kind.picture.rawValue, out, to: one)
    }

    private static func packed(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let f = min(1, 1600 / CGFloat(max(cg.width, 1))), w = Int(CGFloat(cg.width) * f), h = Int(CGFloat(cg.height) * f)
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = c.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: small), clear = ![.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
        let png = clear ? rep.representation(using: .png, properties: [:]) : nil
        return png.flatMap { $0.count < 4 << 20 ? $0 : nil } ?? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    // MARK: In

    private func take(_ kind: UInt8, _ data: Data, _ from: Int) {
        guard let kind = Kind(rawValue: kind), let easel else { return }
        switch kind {
        case .changes:
            guard let changes = try? JSONDecoder().decode([LiveBoard<EaselItem>.Change].self, from: data) else { return }
            // Yours first, so nothing you just did is taken for something they removed.
            flush()
            for c in changes { if let c = Self.checked(c) { board.apply(c) } }
            let new = EaselFile(title: board.title, items: board.items)
            if new != easel.file { easel.receive(new) }
            keepSoon()
        case .person:
            guard var p = try? JSONDecoder().decode(Person.self, from: data), p.id != Self.me else { return }
            p.name = String(p.name.prefix(40))
            if isHost, links[from] == nil { links[from] = p.id }
            if let i = people.firstIndex(where: { $0.id == p.id }) { withAnimation(.linear(duration: 0.06)) { people[i] = p } }
            else if people.count < 24 { withAnimation(Motion.snappy) { people.append(p) } }
        case .gone:
            guard !isHost, let id = try? JSONDecoder().decode(UUID.self, from: data) else { return }
            withAnimation(Motion.snappy) { people.removeAll { $0.id == id } }
        case .picture:
            guard data.count > 16 else { return }
            let id = UUID(uuid: data.prefix(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
            easel.receivePicture(Data(data.dropFirst(16)), for: id)
        case .end:
            guard !isHost else { return }
            easel.leave(hostStopped: true)
        }
    }

    /// Only what an easel can hold: sizes that make sense, web addresses, and no file of this Mac.
    private static func checked(_ c: LiveBoard<EaselItem>.Change) -> LiveBoard<EaselItem>.Change? {
        guard case .put(var item, let stamp) = c else { return c }
        guard [item.x, item.y, item.w, item.h].allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }), item.w >= 0, item.h >= 0, item.text.count < 100_000, item.points.count < 50_000 else { return nil }
        if let l = item.line, !(l.isFinite && (0.5...200).contains(l)) { item.line = nil }
        item.original = nil
        if let c = item.cells, c.isEmpty || c.count > Easel.mostRows || c.contains(where: { $0.count != c[0].count || $0.isEmpty || $0.count > Easel.mostColumns || $0.contains { $0.count > 20_000 } }) { return nil }
        if let r = item.remarks, r.count > 500 || r.contains(where: { $0.text.count > 10_000 || $0.name.count > 80 }) { return nil }
        if let e = item.ends, e.count != 4 || !e.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) { return nil }
        if item.kind == .stamp, !EaselStamp.isKnown(item.text) { return nil }
        if let a = item.angle, !(a.isFinite && abs(a) <= 360) { item.angle = nil }
        if let u = item.url, !["http", "https"].contains(u.scheme?.lowercased() ?? "") { item.url = nil }
        return .put(item, stamp)
    }

    @ObservationIgnored private var keeping: Task<Void, Never>?
    private func keepSoon() {
        guard keeping == nil else { return }
        keeping = Task { [weak self] in try? await Task.sleep(for: .seconds(2)); self?.keeping = nil; self?.keep() }
    }
    private func keep() {
        guard let easel, let data = try? JSONEncoder().encode(board) else { return }
        easel.keepLive(data)
    }
}

/// Who's here, and the way in: at the top right of an easel.
struct EaselPeople: View {
    @Environment(Browser.self) private var browser
    let easel: Easel
    @State private var isOpen = false
    @State private var hovering = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                if let live = easel.live {
                    HStack(spacing: -6) {
                        ForEach(live.people.prefix(4)) { p in EaselFace(person: p) }
                    }
                    if live.people.isEmpty { Circle().fill(live.state == .open ? Color.green : .orange).frame(width: 7, height: 7) }
                    if live.people.count > 4 { Text(verbatim: "+\(live.people.count - 4)").font(.system(size: 11, weight: .medium)).monospacedDigit() }
                } else {
                    Image(systemName: "person.badge.plus").font(.system(size: 13))
                }
                Text(easel.live == nil ? "Invite" : "Sharing").font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(.primary.opacity(hovering ? 0.14 : 0), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .glassEffect(.regular, in: .capsule)
        .help("Work on this easel together")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { EaselInviteCard(easel: easel) { isOpen = false } }
    }
}

private struct EaselFace: View {
    let person: EaselLive.Person
    var size: CGFloat = 22
    var body: some View {
        Text(verbatim: String(person.name.prefix(1)).uppercased()).font(.system(size: size * 0.48, weight: .bold)).foregroundStyle(.black.opacity(0.75))
            .frame(width: size, height: size).background(EaselColor.of(person.color).gradient, in: .circle)
            .overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
            .help(Text(verbatim: person.name))
    }
}

private struct EaselInviteCard: View {
    @Environment(Browser.self) private var browser
    let easel: Easel
    let done: () -> Void
    @AppStorage(EaselLive.nameKey) private var name = ""
    @State private var pasted = ""
    @State private var anchor = PopupAnchor()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let live = easel.live { sharing(live) } else { start }
        }
        .padding(16).frame(width: 300)
    }

    @ViewBuilder private var start: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Work on it together").font(.system(size: 15, weight: .semibold))
            Text("Live, with people on the same network or right beside you. It goes straight between your Macs, encrypted.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        nameField
        Button { easel.share() } label: { Text("Share This Easel").frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large)
        Divider()
        HStack(spacing: 8) {
            TextField("Invitation", text: $pasted, prompt: Text("Paste an invitation")).textFieldStyle(.plain).font(.system(size: 13)).onSubmit(join)
                .padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
            Button("Join", action: join).buttonStyle(.glass).buttonBorderShape(.capsule).disabled(LiveInvite(pasted) == nil)
        }
    }

    @ViewBuilder private func sharing(_ live: EaselLive) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(live.isHost ? "Sharing this easel" : "On a shared easel").font(.system(size: 15, weight: .semibold))
            Group {
                switch live.state {
                case .failed: Text("Browsa can’t use the local network. Allow it in System Settings, Privacy & Security, Local Network.")
                case .looking: Text("Looking for the Mac that shares it…")
                case .open: Text(live.isHost ? "Anyone with the invitation sees and changes everything on it, pictures of pages included." : "You keep a copy when the sharing stops.")
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !live.people.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(live.people) { p in HStack(spacing: 8) { EaselFace(person: p); Text(verbatim: p.name).font(.system(size: 13)).lineLimit(1) } }
            }
        }
        nameField
        if live.isHost {
            HStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(live.invite.text, forType: .string)
                    browser.showToast(String(localized: "Invitation copied"))
                } label: { Text("Copy Invitation").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                Button {
                    guard let view = anchor.view else { return }
                    NSSharingServicePicker(items: [live.invite.text]).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
                } label: { Image(systemName: "square.and.arrow.up").frame(width: 18) }
                    .buttonStyle(.glass).background(AnchorView(anchor: anchor)).help("Share").accessibilityLabel(Text("Share"))
            }
            .buttonBorderShape(.capsule).controlSize(.large)
        }
        Button(live.isHost ? "Stop Sharing" : "Leave") { easel.leave(); done() }
            .buttonStyle(.glass).buttonBorderShape(.capsule)
    }

    private var nameField: some View {
        HStack {
            Text("Your name").font(.system(size: 13))
            Spacer()
            TextField("Your name", text: $name, prompt: Text(verbatim: EaselLive.name)).textFieldStyle(.plain).font(.system(size: 13)).multilineTextAlignment(.trailing).frame(width: 150)
                .onSubmit { easel.live?.rename() }
        }
    }

    private func join() {
        guard let invite = LiveInvite(pasted) else { return }
        done()
        browser.joinEasel(invite)
    }
}

/// A pointer without a tail: its tip at the top left, notched behind.
private struct PointerShape: Shape {
    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        let corners = [at(0, 0), at(1, 0.38), at(0.53, 0.55), at(0.33, 1)]
        var p = Path()
        p.move(to: CGPoint(x: (corners[3].x + corners[0].x) / 2, y: (corners[3].y + corners[0].y) / 2))
        for i in 0..<4 { p.addArc(tangent1End: corners[i], tangent2End: corners[(i + 1) % 4], radius: r.width * 0.09) }
        p.closeSubpath()
        return p
    }
}

/// The others' pointers and what they have selected, over the canvas.
struct EaselPointers: View {
    let easel: Easel
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(easel.live?.people ?? []) { p in
                let color = EaselColor.of(p.color)
                if let s = p.selection, let f = easel.file.items.first(where: { $0.id == s })?.frame {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 2)
                        .frame(width: f.width * easel.scale + 6, height: f.height * easel.scale + 6)
                        .offset(x: f.minX * easel.scale + easel.offset.width - 3, y: f.minY * easel.scale + easel.offset.height - 3)
                }
                if let x = p.x, let y = p.y {
                    ZStack(alignment: .topLeading) {
                        PointerShape().fill(color)
                            .overlay { PointerShape().stroke(.white, style: StrokeStyle(lineWidth: 1.75, lineJoin: .round)) }
                            .frame(width: 17, height: 18).shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        Text(verbatim: p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.black.opacity(0.88)).lineLimit(1)
                            .padding(.horizontal, 8).frame(height: 24).background(color.mix(with: .white, by: 0.2), in: .rect(cornerRadius: 6, style: .continuous))
                            .offset(x: 15, y: 19)
                    }
                    .fixedSize()
                    .offset(x: x * easel.scale + easel.offset.width, y: y * easel.scale + easel.offset.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

extension Browser {
    func joinEasel(_ invite: LiveInvite) {
        let easel = Easel.with(invite.board)
        easel.join(invite)
        openEasel(invite.board)
    }
}
