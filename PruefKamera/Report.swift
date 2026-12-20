import UIKit

/// PDF-Prüfbericht (A4) für den gewählten Zeitraum: Kopf mit Programm und Einstellungen, Statistik,
/// danach alle niO-Prüfungen mit Uhrzeit, Bild und Begründung.
@MainActor
enum Report {
    static func makePDF(model: AppModel, options: Exporter.Options) throws -> URL {
        let history = model.history
        // Statistik immer über alle Prüfungen im Zeitraum. „Nur niO“ betrifft nur die Liste;
        // die Liste im Bericht enthält ohnehin nur niO-Prüfungen.
        var periodOnly = options
        periodOnly.onlyNIO = false
        let records = history.records.filter { periodOnly.includes($0) }
        let nio = records.filter { $0.verdict == .nio }
        let io = records.count - nio.count
        let durations = records.map(\.durationMs)

        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "de_DE")
        dateFormat.dateFormat = "dd.MM.yyyy HH:mm:ss"

        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4 in Punkt
        let margin: CGFloat = 40
        let width = pageRect.width - 2 * margin

        let title = UIFont.systemFont(ofSize: 20, weight: .bold)
        let heading = UIFont.systemFont(ofSize: 13, weight: .semibold)
        let body = UIFont.systemFont(ofSize: 10)
        let small = UIFont.systemFont(ofSize: 8.5)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let range: String = {
            let first = records.first?.date, last = records.last?.date
            let from = options.from ?? first, to = options.to ?? last
            guard let from, let to else { return "keine Prüfungen" }
            return "\(dateFormat.string(from: from)) bis \(dateFormat.string(from: to))"
        }()

        let stamp = { () -> String in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd_HH-mm"
            return f.string(from: Date())
        }()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pruefbericht-\(Exporter.safeName(options.programName))-\(stamp).pdf")

        // Alles, was MainActor braucht, vorab sammeln (die Zeichen-Closure ist nicht isoliert).
        let entries: [(date: Date, detail: String, image: UIImage?)] = nio.reversed().map { record in
            var detail = ResultBanner.detail(record)
            if let hint = record.llmHint { detail = hint + "\n" + detail }
            if let error = record.llmError { detail += "\n" + error }
            let image = record.hasImage
                ? (UIImage(contentsOfFile: history.thumbnailURL(record).path) ?? UIImage(contentsOfFile: history.imageURL(record).path))
                : nil
            return (record.date, detail, image)
        }
        let programName = options.programName
        let onlyNIO = options.onlyNIO
        let header: [String] = {
            var lines = ["Zeitraum: \(range)", "Erstellt: \(dateFormat.string(from: Date()))",
                         "Werkzeug: \(AppSettings.tool.title)   ·   Kamera: \(AppSettings.camera.title)"]
            if onlyNIO { lines.append("Filter: nur niO-Prüfungen (Statistik über alle Prüfungen im Zeitraum)") }
            if AppSettings.tool == .llm {
                lines.append("KI-Modell: \(AppSettings.llmModel)")
                if AppSettings.llmMode == .question {
                    lines.append("Prüffrage: \(AppSettings.llmQuestion) (Ja = \(AppSettings.llmYesMeans == .io ? "iO" : "niO"))")
                }
            }
            return lines
        }()
        let fifoMax = AppSettings.fifoMax
        let nioCount = nio.count
        let total = records.count

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        try renderer.writePDF(to: url) { context in
            var y: CGFloat = 0
            var page = 0

            func newPage() {
                context.beginPage()
                page += 1
                y = margin
                let footer = "PrüfKamera \(version) · \(programName) · Seite \(page)"
                draw(footer, font: small, color: .gray, at: CGPoint(x: margin, y: pageRect.height - margin + 12), width: width)
            }
            /// Neue Seite, falls `height` nicht mehr passt.
            func ensure(_ height: CGFloat) {
                if y + height > pageRect.height - margin { newPage() }
            }
            @discardableResult
            func text(_ string: String, _ font: UIFont, color: UIColor = .black, indent: CGFloat = 0, spacing: CGFloat = 4) -> CGFloat {
                let h = height(of: string, font: font, width: width - indent)
                ensure(h)
                draw(string, font: font, color: color, at: CGPoint(x: margin + indent, y: y), width: width - indent)
                y += h + spacing
                return h
            }

            newPage()
            text("Prüfbericht", title, spacing: 2)
            text(programName.isEmpty ? "PrüfKamera" : programName, heading, color: .darkGray, spacing: 10)
            for line in header { text(line, body) }
            y += 8

            text("Statistik", heading, spacing: 6)
            let rate = total == 0 ? 0 : Double(nioCount) / Double(total) * 100
            var lines = [
                "Prüfungen: \(total)    iO: \(io)    niO: \(nioCount)    niO-Quote: \(String(format: "%.1f", rate)) %",
            ]
            if !durations.isEmpty {
                let mean = durations.reduce(0, +) / durations.count
                lines.append("Prüfzeit: Ø \(mean) ms, kürzeste \(durations.min()!) ms, längste \(durations.max()!) ms")
            }
            lines.append("Quelle: Historie der App (FIFO-Speicher, höchstens \(fifoMax) Prüfungen).")
            for line in lines { text(line, body) }
            y += 10

            text(nioCount == 0 ? "Keine niO-Prüfungen im Zeitraum." : "niO-Prüfungen (\(nioCount))", heading, spacing: 8)

            let thumbW: CGFloat = 90, thumbH: CGFloat = 120
            for entry in entries {
                let detail = entry.detail
                let textW = width - thumbW - 12
                let h = max(thumbH, height(of: detail, font: body, width: textW) + 18)
                ensure(h + 10)
                let top = y
                var drewImage = false
                if let image = entry.image {
                    let box = CGRect(x: margin, y: top, width: thumbW, height: thumbH)
                    image.draw(in: aspectFit(image.size, in: box))
                    drewImage = true
                }
                if !drewImage {
                    UIColor(white: 0.93, alpha: 1).setFill()
                    UIRectFill(CGRect(x: margin, y: top, width: thumbW, height: thumbH))
                    draw("kein Bild", font: small, color: .gray, at: CGPoint(x: margin + 22, y: top + 54), width: thumbW)
                }
                let x = margin + thumbW + 12
                draw(dateFormat.string(from: entry.date) + "  ·  niO", font: heading, color: .systemRed,
                     at: CGPoint(x: x, y: top), width: textW)
                draw(detail, font: body, color: .black, at: CGPoint(x: x, y: top + 18), width: textW)
                y = top + h + 6
                UIColor(white: 0.85, alpha: 1).setFill()
                UIRectFill(CGRect(x: margin, y: y, width: width, height: 0.5))
                y += 6
            }
        }
        return url
    }

    nonisolated private static func height(of string: String, font: UIFont, width: CGFloat) -> CGFloat {
        let rect = (string as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil)
        return ceil(rect.height)
    }

    nonisolated private static func draw(_ string: String, font: UIFont, color: UIColor, at point: CGPoint, width: CGFloat) {
        let h = height(of: string, font: font, width: width)
        (string as NSString).draw(
            with: CGRect(x: point.x, y: point.y, width: width, height: h),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .foregroundColor: color], context: nil)
    }

    nonisolated private static func aspectFit(_ size: CGSize, in box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }
}
