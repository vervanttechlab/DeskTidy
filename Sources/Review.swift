import Foundation
import CoreGraphics
import CoreText

struct Sample: Identifiable {
    let id: String
    let data: Data
    var source: URL? = nil
    var group: String {
        switch (id as NSString).pathExtension.lowercased() {
        case "pdf": return "PDF documents"
        case "png": return "Images"
        case "mp4": return "Videos"
        case "zip": return "Archives"
        case "csv": return "Spreadsheets"
        default: return "Other files"
        }
    }
    var name: String { (id as NSString).lastPathComponent }
}

enum Decision: String, Codable { case kept, deleted, emptied }

struct Review {
    let files: [Sample]
    var decisions: [String: Decision] = [:]
    var history: [String] = []

    init(resources: URL? = Bundle.main.resourceURL?.appendingPathComponent("Samples")) {
        let plan = Self.pdf("Session plan", "Bread and Pastry Production NC II", [
            "Learning outcome", "Prepare bakery products", "Session activity",
            "Review the recipe, weigh ingredients and prepare the workstation.",
            "Evidence", "Observe the preparation sequence and record the results."
        ])
        let bundled = resources.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) } ?? []
        files = [
            Sample(id: "Downloads/BPP Session Plan.pdf", data: plan),
            Sample(id: "Documents/BPP/Session Plans/BPP Session Plan.pdf", data: plan),
            Sample(id: "Downloads/Materials List.pdf", data: Self.pdf("Materials list", "Workshop preparation", ["Digital scale", "Mixing bowls", "Measuring spoons"])),
            Sample(id: "Desktop/Observation Notes.pdf", data: Self.pdf("Observation notes", "Trainer worksheet", ["Date and activity", "Observations", "Follow-up actions"]))
        ] + bundled.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard let bytes = try? Data(contentsOf: url) else { return nil }
            return Sample(id: "Downloads/" + url.lastPathComponent, data: bytes, source: url)
        }
    }

    private static func pdf(_ title: String, _ subtitle: String, _ lines: [String]) -> Data {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &page, nil)!
        ctx.beginPDFPage(nil)
        func draw(_ value: String, _ y: CGFloat, _ size: CGFloat, _ font: String) {
            let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil)]
            ctx.textPosition = CGPoint(x: 48, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs)), ctx)
        }
        ctx.setFillColor(red: 0.09, green: 0.32, blue: 0.29, alpha: 1)
        ctx.fill(CGRect(x: 48, y: 737, width: 516, height: 5))
        draw("TRAINER WORKSPACE   /   SAMPLE DOCUMENT", 706, 10, "Helvetica-Bold")
        draw(title, 646, 38, "Georgia")
        draw(subtitle, 614, 18, "Helvetica")
        for (i, line) in lines.enumerated() { draw(line, CGFloat(546 - 40*i), 14, "Helvetica") }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    func contents(_ folder: String) -> [Sample] {
        files.filter { decisions[$0.id] != .deleted && decisions[$0.id] != .emptied && (folder == "Home" || $0.id.hasPrefix(folder + "/")) }
            .sorted { $0.data.count > $1.data.count }
    }
    func pending(_ folder: String) -> [Sample] {
        contents(folder).filter { decisions[$0.id] == nil }
    }

    func preview(_ folder: String, selection: String?) -> Sample? {
        contents(folder).first { $0.id == selection } ?? pending(folder).first
    }

    func copy(of file: Sample) -> Sample? {
        files.first { $0.id != file.id && $0.data == file.data && decisions[$0.id] != .deleted && decisions[$0.id] != .emptied }
    }
    func bytes(_ state: Decision) -> Int {
        files.filter { decisions[$0.id] == state }.reduce(0) { $0 + $1.data.count }
    }
    var ready: Int { bytes(.deleted) }
    var reclaimed: Int { bytes(.emptied) }
    mutating func decide(_ file: Sample, _ decision: Decision) {
        guard decisions[file.id] == nil else { return }
        decisions[file.id] = decision
        history.append(file.id)
    }
    mutating func undo() {
        if let id = history.popLast() { decisions.removeValue(forKey: id) }
    }
    mutating func emptyTrash() {
        for id in decisions.keys where decisions[id] == .deleted { decisions[id] = .emptied }
        history.removeAll { decisions[$0] == .emptied }
    }
}
