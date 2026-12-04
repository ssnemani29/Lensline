import SwiftUI

/// Shows the draft with fillers and hedges marked next to the cleaner version.
struct PolishReviewView: View {
    let original: String
    let apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var polished = ""
    @State private var engine: MagicPolish.Engine?
    @State private var working = true

    private var marks: [FillerAnalyzer.Mark] { FillerAnalyzer.marks(in: original) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Magic Polish", systemImage: "wand.and.stars").font(.title2.bold())
                Spacer()
                if let engine { Text(engine.rawValue).font(.caption).foregroundStyle(.secondary) }
            }
            if !MagicPolish.appleIntelligenceAvailable, let why = MagicPolish.unavailableReason {
                Text("\(why) Using on-device rules: fillers, hedges and repeats are removed, nothing is reworded.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Your draft").font(.headline)
                        Spacer()
                        legend
                    }
                    ScrollView {
                        Text(markedOriginal).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Polished").font(.headline)
                    ZStack {
                        TextEditor(text: $polished).font(.body).padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                        if working { ProgressView("Polishing…") }
                    }
                }
            }
            .frame(minHeight: 340)
            HStack {
                Text("\(marks.count) marked · \(TextTokenizer.wordCount(original)) → \(TextTokenizer.wordCount(polished)) words")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(polished, forType: .string)
                }
                .disabled(working)
                Button("Use Polished Version") { apply(polished); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(working || polished.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 500)
        .task {
            let (out, e) = await MagicPolish.polish(original)
            polished = out
            engine = e
            working = false
        }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            chip("Filler", .orange); chip("Hedge", .blue); chip("Repeat", .purple)
        }
        .font(.caption)
    }

    private func chip(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c.opacity(0.35)).frame(width: 12, height: 10); Text(t) }
    }

    private var markedOriginal: AttributedString {
        var a = AttributedString(original)
        for m in marks {
            guard let r = Range(m.range, in: original), let ar = Range(r, in: a) else { continue }
            switch m.kind {
            case .filler: a[ar].backgroundColor = .orange.opacity(0.35)
            case .hedge: a[ar].backgroundColor = .blue.opacity(0.3)
            case .repeated: a[ar].backgroundColor = .purple.opacity(0.35)
            }
            a[ar].strikethroughStyle = .single
        }
        return a
    }
}
