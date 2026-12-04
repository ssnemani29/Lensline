import SwiftUI

struct ScriptEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let scriptID: UUID
    @State private var selectedSlide: UUID?
    @State private var polishTarget: PolishTarget?

    struct PolishTarget: Identifiable {
        let id = UUID()
        let text: String
        let slideID: UUID?
    }

    private var store: ScriptStore { model.store }
    private var script: Script? { store.script(id: scriptID) }

    var body: some View {
        if let s = script {
            VStack(spacing: 0) {
                header(s)
                Divider()
                if s.kind == .plain {
                    ScriptTextEditor(text: Binding(get: { script?.body ?? "" }, set: { v in store.update(scriptID) { $0.body = v } }),
                                     undoKey: scriptID.uuidString,
                                     rightToLeft: model.prefs.rightToLeft)
                } else {
                    slidesEditor(s)
                }
                Divider()
                footer(s)
            }
            .toolbar { toolbar(s) }
            .navigationTitle(s.title)
            .sheet(item: $polishTarget) { t in
                PolishReviewView(original: t.text) { newText in
                    if let slide = t.slideID {
                        store.update(scriptID) { s in
                            if let i = s.slides.firstIndex(where: { $0.id == slide }) { s.slides[i].notes = newText }
                        }
                    } else {
                        store.update(scriptID) { $0.body = newText }
                    }
                }
            }
        }
    }

    // MARK: Header

    private func header(_ s: Script) -> some View {
        HStack(spacing: 12) {
            TextField("Title", text: Binding(get: { script?.title ?? "" }, set: { v in store.update(scriptID) { $0.title = v } }))
                .textFieldStyle(.plain)
                .font(.title2.bold())
            Picker("", selection: Binding(get: { s.kind }, set: { k in convert(to: k) })) {
                ForEach(ScriptKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("A script reads as one text. Slide notes keep separate notes for each slide.")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// Changes a script into slide notes (one slide per paragraph) or back (all notes in one text).
    private func convert(to kind: ScriptKind) {
        store.update(scriptID) { s in
            guard s.kind != kind else { return }
            if kind == .presentation {
                let paras = s.body.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                s.slides = paras.isEmpty ? [Slide(title: "Slide 1", notes: "")] : paras.enumerated().map { Slide(title: "Slide \($0.offset + 1)", notes: $0.element) }
            } else {
                s.body = s.slides.map(\.notes).joined(separator: "\n\n")
            }
            s.kind = kind
        }
        selectedSlide = script?.slides.first?.id
    }

    // MARK: Slides

    private func slidesEditor(_ s: Script) -> some View {
        let current = selectedSlide.flatMap { id in s.slides.first { $0.id == id } } ?? s.slides.first
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                slideList(s).frame(width: 230)
                Divider()
                slideDetail(current).frame(minWidth: 380)
            }
            VStack(spacing: 0) {
                HStack {
                    Picker("Slide", selection: Binding(get: { current?.id }, set: { selectedSlide = $0 })) {
                        ForEach(Array(s.slides.enumerated()), id: \.element.id) { i, sl in Text("\(i + 1). \(sl.title)").tag(Optional(sl.id)) }
                    }
                    Button { addSlide() } label: { Image(systemName: "plus") }
                }
                .padding(8)
                Divider()
                slideDetail(current)
            }
        }
        .onAppear { if selectedSlide == nil { selectedSlide = s.slides.first?.id } }
    }

    private func slideList(_ s: Script) -> some View {
        VStack(spacing: 0) {
            List(selection: $selectedSlide) {
                ForEach(Array(s.slides.enumerated()), id: \.element.id) { i, sl in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sl.title).lineLimit(1)
                            Text(sl.notes.isEmpty ? "No notes" : sl.notes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .tag(sl.id)
                    .contextMenu {
                        Button("Delete Slide", role: .destructive) { deleteSlide(sl.id) }.disabled(s.slides.count <= 1)
                    }
                }
                .onMove { from, to in store.update(scriptID) { $0.slides.move(fromOffsets: from, toOffset: to) } }
            }
            HStack {
                Button { addSlide() } label: { Image(systemName: "plus") }
                Button { if let id = selectedSlide { deleteSlide(id) } } label: { Image(systemName: "minus") }
                    .disabled(s.slides.count <= 1)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }

    @ViewBuilder
    private func slideDetail(_ slide: Slide?) -> some View {
        if let slide {
            VStack(spacing: 0) {
                TextField("Slide title", text: Binding(get: { slide.title }, set: { v in updateSlide(slide.id) { $0.title = v } }))
                    .textFieldStyle(.plain).font(.headline).padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
                ScriptTextEditor(text: Binding(get: { script?.slides.first { $0.id == slide.id }?.notes ?? "" },
                                               set: { v in updateSlide(slide.id) { $0.notes = v } }),
                                 undoKey: slide.id.uuidString, rightToLeft: model.prefs.rightToLeft)
                    .id(slide.id)
            }
        } else {
            ContentUnavailableView("No slide", systemImage: "rectangle")
        }
    }

    private func updateSlide(_ id: UUID, _ change: @escaping (inout Slide) -> Void) {
        store.update(scriptID) { s in
            if let i = s.slides.firstIndex(where: { $0.id == id }) { change(&s.slides[i]) }
        }
    }

    private func addSlide() {
        var newID: UUID?
        store.update(scriptID) { s in
            let sl = Slide(title: "Slide \(s.slides.count + 1)", notes: "")
            if let cur = selectedSlide, let i = s.slides.firstIndex(where: { $0.id == cur }) {
                s.slides.insert(sl, at: i + 1)
            } else {
                s.slides.append(sl)
            }
            newID = sl.id
        }
        selectedSlide = newID
    }

    private func deleteSlide(_ id: UUID) {
        guard let s = script, s.slides.count > 1, let i = s.slides.firstIndex(where: { $0.id == id }) else { return }
        store.update(scriptID) { $0.slides.removeAll { $0.id == id } }
        let remaining = script?.slides ?? []
        selectedSlide = remaining[safe: min(i, remaining.count - 1)]?.id
    }

    // MARK: Footer and toolbar

    private func footer(_ s: Script) -> some View {
        let words = s.wordCount
        let minutes = Double(words) / max(model.prefs.calibratedWPM, 60)
        return HStack(spacing: 14) {
            Text("\(words) words")
            Text("About \(formatTime(minutes * 60)) at \(Int(model.prefs.calibratedWPM)) wpm")
            Spacer()
            Text("Target length")
            TextField("min", value: Binding(get: { (script?.targetDuration ?? 0) / 60 },
                                            set: { v in store.update(scriptID) { $0.targetDuration = v > 0 ? v * 60 : nil } }),
                      format: .number.precision(.fractionLength(0...1)))
                .frame(width: 46)
                .textFieldStyle(.roundedBorder)
            Text("min")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 7)
    }

    @ToolbarContentBuilder
    private func toolbar(_ s: Script) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                let text: String
                var slideID: UUID?
                if s.kind == .presentation {
                    let sl = selectedSlide.flatMap { id in s.slides.first { $0.id == id } } ?? s.slides.first
                    text = sl?.notes ?? ""
                    slideID = sl?.id
                } else {
                    text = s.body
                }
                polishTarget = PolishTarget(text: text, slideID: slideID)
            } label: { Label("Magic Polish", systemImage: "wand.and.stars") }
            .help("Mark fillers and hedges, then rewrite as clean spoken script")
            .disabled(s.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button { openWindow(id: "rehearse", value: s.id) } label: { Label("Rehearse", systemImage: "figure.stand") }
                .help("Practice with Rehearsal Coach")
            Button { openWindow(id: "memorize", value: s.id) } label: { Label("Memorize", systemImage: "brain.head.profile") }
                .help("Learn the talk one passage at a time")
            Button { ScriptExporter.export(s) } label: { Label("Export", systemImage: "square.and.arrow.up") }
            Button {
                model.startPrompter(scriptID: s.id)
            } label: { Label("Start", systemImage: "play.fill") }
            .help("Open in the notch (\(HotKeyCenter.shared.bindings[.togglePrompter]?.display ?? "⌘⇧Space"))")
        }
    }
}

/// Plain-text editor. Each script keeps its own undo history, also when you switch scripts.
struct ScriptTextEditor: NSViewRepresentable {
    @Binding var text: String
    let undoKey: String
    var rightToLeft = false

    @MainActor static var undoManagers: [String: UndoManager] = [:]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 16)
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.string = text
        tv.baseWritingDirection = rightToLeft ? .rightToLeft : .natural
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.25
        tv.defaultParagraphStyle = p
        tv.typingAttributes[.paragraphStyle] = p
        tv.textStorage?.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: (tv.string as NSString).length))
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.baseWritingDirection = rightToLeft ? .rightToLeft : .natural
        if tv.string != text && !context.coordinator.isEditing {
            // Outside change (for example Magic Polish): replace it as one undoable edit.
            let full = NSRange(location: 0, length: (tv.string as NSString).length)
            if tv.shouldChangeText(in: full, replacementString: text) {
                tv.replaceCharacters(in: full, with: text)
                tv.didChangeText()
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ScriptTextEditor
        var isEditing = false
        init(_ p: ScriptTextEditor) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            isEditing = true
            parent.text = tv.string
            isEditing = false
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            MainActor.assumeIsolated {
                if let m = ScriptTextEditor.undoManagers[parent.undoKey] { return m }
                let m = UndoManager()
                ScriptTextEditor.undoManagers[parent.undoKey] = m
                return m
            }
        }
    }
}
