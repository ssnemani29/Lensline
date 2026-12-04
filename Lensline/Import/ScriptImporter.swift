import AppKit
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Reads scripts from files: TXT, Markdown, RTF, Word (DOC, DOCX), PDF (with text recognition for scans)
/// and PowerPoint (PPTX speaker notes, one slide each).
enum ScriptImporter {
    struct Imported {
        var title: String
        var body: String
        var kind: ScriptKind
        var slides: [Slide]
    }

    enum ImportError: LocalizedError {
        case unsupported(String), empty(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let n): return "\(n): this file type is not supported."
            case .empty(let n): return "\(n): no text was found."
            case .failed(let m): return m
            }
        }
    }

    static let allowedTypes: [UTType] = [
        .plainText, .text, .rtf, .pdf,
        UTType(filenameExtension: "md") ?? .plainText,
        UTType(filenameExtension: "markdown") ?? .plainText,
        UTType(filenameExtension: "docx") ?? .data,
        UTType(filenameExtension: "doc") ?? .data,
        UTType(filenameExtension: "pptx") ?? .data,
    ]

    static func importFile(_ url: URL) throws -> Imported {
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let result: Imported
        switch ext {
        case "txt", "text", "":
            result = Imported(title: name, body: try readText(url), kind: .plain, slides: [])
        case "md", "markdown":
            result = markdown(try readText(url), title: name)
        case "rtf", "rtfd":
            result = Imported(title: name, body: try attributed(url, type: .rtf), kind: .plain, slides: [])
        case "docx":
            result = Imported(title: name, body: try attributed(url, type: .officeOpenXML), kind: .plain, slides: [])
        case "doc":
            result = Imported(title: name, body: try attributed(url, type: .docFormat), kind: .plain, slides: [])
        case "pdf":
            result = Imported(title: name, body: try pdfText(url), kind: .plain, slides: [])
        case "pptx":
            result = Imported(title: name, body: "", kind: .presentation, slides: try pptxSlides(url))
        default:
            if let t = try? readText(url) {
                result = Imported(title: name, body: t, kind: .plain, slides: [])
            } else {
                throw ImportError.unsupported(url.lastPathComponent)
            }
        }
        let hasText = result.kind == .plain
            ? !result.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : result.slides.contains { !$0.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard hasText else { throw ImportError.empty(url.lastPathComponent) }
        return result
    }

    // MARK: Text formats

    static func readText(_ url: URL) throws -> String {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        var enc = String.Encoding.utf8
        return try String(contentsOf: url, usedEncoding: &enc)
    }

    private static func attributed(_ url: URL, type: NSAttributedString.DocumentType) throws -> String {
        let a = try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
        return clean(a.string)
    }

    /// Markdown to spoken text. A line with only `---` splits the file into slides.
    static func markdown(_ md: String, title: String) -> Imported {
        let lines = md.components(separatedBy: .newlines)
        let separators = lines.filter { $0.trimmingCharacters(in: .whitespaces) == "---" }.count
        // Ignore a front-matter block (--- at the very top).
        if separators >= 2, lines.first?.trimmingCharacters(in: .whitespaces) != "---" {
            var slides: [Slide] = []
            var buffer: [String] = []
            func flush() {
                let raw = buffer.joined(separator: "\n")
                let heading = buffer.first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                let t = heading.map { stripMarkdown($0) } ?? "Slide \(slides.count + 1)"
                let body = stripMarkdown(raw, dropHeadings: heading != nil)
                if !body.isEmpty || heading != nil { slides.append(Slide(title: t, notes: body)) }
                buffer = []
            }
            for l in lines {
                if l.trimmingCharacters(in: .whitespaces) == "---" { flush() } else { buffer.append(l) }
            }
            flush()
            return Imported(title: title, body: "", kind: .presentation, slides: slides)
        }
        return Imported(title: title, body: stripMarkdown(md), kind: .plain, slides: [])
    }

    static func stripMarkdown(_ s: String, dropHeadings: Bool = false) -> String {
        var out: [String] = []
        var inCode = false
        for var line in s.components(separatedBy: .newlines) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                if dropHeadings { continue }
                line = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            }
            line = line.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^\s*([-*+]|\d+\.)\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"(\*\*|__|\*|_|`|~~)"#, with: "", options: .regularExpression)
            out.append(line)
        }
        return clean(out.joined(separator: "\n"))
    }

    /// Collapses runs of blank lines and trims.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: PDF

    static func pdfText(_ url: URL) throws -> String {
        guard let doc = PDFDocument(url: url) else { throw ImportError.failed("Could not open the PDF.") }
        let text = clean(doc.string ?? "")
        if text.count > 20 { return text }
        // Scanned PDF: no text layer. Recognize text on each page.
        var pages: [String] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2
            let size = NSSize(width: bounds.width * scale, height: bounds.height * scale)
            let image = page.thumbnail(of: size, for: .mediaBox)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: cg).perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            pages.append(lines.joined(separator: "\n"))
        }
        return clean(pages.joined(separator: "\n\n"))
    }

    // MARK: PowerPoint

    /// One slide per PPTX slide. Uses the speaker notes; if a slide has none, uses the slide's own text.
    static func pptxSlides(_ url: URL) throws -> [Slide] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lensline-pptx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-qq", "-o", url.path, "ppt/slides/*", "ppt/notesSlides/*", "ppt/_rels/*", "ppt/presentation.xml", "-d", dir.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()

        let slidesDir = dir.appendingPathComponent("ppt/slides")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: slidesDir.path)) ?? []
        let slideFiles = files.filter { $0.hasPrefix("slide") && $0.hasSuffix(".xml") }
        guard !slideFiles.isEmpty else { throw ImportError.failed("This PowerPoint file has no slides, or it could not be read.") }

        let ordered = slideOrder(dir: dir) ?? slideFiles.sorted { number(in: $0) < number(in: $1) }
        var slides: [Slide] = []
        for (i, file) in ordered.enumerated() {
            let slideURL = slidesDir.appendingPathComponent(file)
            let slideXML = (try? Data(contentsOf: slideURL)) ?? Data()
            let slideParse = PPTXTextParser.parse(slideXML)
            var notes = ""
            let rels = slidesDir.appendingPathComponent("_rels/\(file).rels")
            if let relData = try? Data(contentsOf: rels),
               let target = RelsParser.target(in: relData, typeSuffix: "/notesSlide") {
                let notesURL = slidesDir.appendingPathComponent(target).standardizedFileURL
                if let data = try? Data(contentsOf: notesURL) {
                    notes = PPTXTextParser.parse(data, onlyPlaceholder: "body").text
                }
            }
            if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notes = slideParse.bodyText
            }
            let title = slideParse.title.isEmpty ? "Slide \(i + 1)" : slideParse.title
            slides.append(Slide(title: title, notes: clean(notes)))
        }
        return slides
    }

    private static func number(in name: String) -> Int {
        Int(name.filter(\.isNumber)) ?? 0
    }

    /// Slide order from presentation.xml (the deck's real order), mapped to file names.
    private static func slideOrder(dir: URL) -> [String]? {
        guard let pres = try? Data(contentsOf: dir.appendingPathComponent("ppt/presentation.xml")),
              let rels = try? Data(contentsOf: dir.appendingPathComponent("ppt/_rels/presentation.xml.rels")) else { return nil }
        let ids = SlideIDParser.ids(in: pres)
        let map = RelsParser.all(in: rels)
        let files = ids.compactMap { map[$0] }.map { ($0 as NSString).lastPathComponent }
        return files.isEmpty ? nil : files
    }
}

/// Pulls paragraphs of text out of a slide or notes XML file.
final class PPTXTextParser: NSObject, XMLParserDelegate {
    struct Result { var title = ""; var bodyText = ""; var text = "" }
    private var onlyPlaceholder: String?
    private var shapeType: String?
    private var inShape = false
    private var inText = false
    private var paragraph = ""
    private var titleParas: [String] = []
    private var bodyParas: [String] = []
    private var allParas: [String] = []

    static func parse(_ data: Data, onlyPlaceholder: String? = nil) -> Result {
        let p = PPTXTextParser()
        p.onlyPlaceholder = onlyPlaceholder
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return Result(title: p.titleParas.joined(separator: " "),
                      bodyText: p.bodyParas.joined(separator: "\n"),
                      text: p.allParas.joined(separator: "\n"))
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
        switch name {
        case "p:sp", "sp": inShape = true; shapeType = nil
        case "p:ph", "ph": if inShape { shapeType = a["type"] ?? "body" }
        case "a:p", "p": if inShape { paragraph = "" }
        case "a:t", "t": inText = true
        case "a:br", "br": paragraph += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { paragraph += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName q: String?) {
        switch name {
        case "a:t", "t": inText = false
        case "a:p", "p":
            guard inShape else { return }
            let t = paragraph.trimmingCharacters(in: .whitespaces)
            paragraph = ""
            guard !t.isEmpty else { return }
            let type = shapeType ?? "body"
            if type == "sldNum" || type == "dt" || type == "ftr" || type == "hdr" || type == "sldImg" { return }
            if let only = onlyPlaceholder, type != only { return }
            allParas.append(t)
            if type == "title" || type == "ctrTitle" { titleParas.append(t) } else { bodyParas.append(t) }
        case "p:sp", "sp": inShape = false; shapeType = nil
        default: break
        }
    }
}

/// Reads relationship files (.rels).
final class RelsParser: NSObject, XMLParserDelegate {
    private var rels: [(id: String, type: String, target: String)] = []

    private static func parse(_ data: Data) -> [(id: String, type: String, target: String)] {
        let p = RelsParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.rels
    }

    static func target(in data: Data, typeSuffix: String) -> String? {
        parse(data).first { $0.type.hasSuffix(typeSuffix) }?.target
    }

    static func all(in data: Data) -> [String: String] {
        Dictionary(parse(data).map { ($0.id, $0.target) }, uniquingKeysWith: { a, _ in a })
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
        if name == "Relationship", let id = a["Id"], let t = a["Target"] {
            rels.append((id, a["Type"] ?? "", t))
        }
    }
}

/// Reads the slide list (r:id values, in order) from presentation.xml.
final class SlideIDParser: NSObject, XMLParserDelegate {
    private var ids: [String] = []

    static func ids(in data: Data) -> [String] {
        let p = SlideIDParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.ids
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
        if name == "p:sldId" || name == "sldId", let rid = a["r:id"] { ids.append(rid) }
    }
}

/// Saves scripts as text or Markdown.
enum ScriptExporter {
    static func text(for s: Script) -> String {
        switch s.kind {
        case .plain: return s.body
        case .presentation:
            return s.slides.map { "# \($0.title)\n\n\($0.notes)" }.joined(separator: "\n\n---\n\n")
        }
    }

    @MainActor
    static func export(_ s: Script) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = s.title + (s.kind == .presentation ? ".md" : ".txt")
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text(for: s).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
