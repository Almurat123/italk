import Foundation
import AgentRuntime
import PDFKit
import CoreText
import AVFoundation
import Speech
import UniformTypeIdentifiers

enum FileSkills {
    /// A path inside the iTalk files folder. Never escapes it (no "..", no absolute paths, no symlinks out).
    static func resolve(_ path: String, root: URL) throws -> URL {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        guard !clean.isEmpty, !clean.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { throw fail("路径无效") }
        let url = root.appendingPathComponent(clean).standardizedFileURL.resolvingSymlinksInPath()
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard url.path == base || url.path.hasPrefix(base + "/") else { throw fail("只能访问 iTalk 文件夹中的文件") }
        return url
    }
    static func rel(_ url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        return String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    static let textTypes: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm", "log", "yaml", "yml", "swift", "py", "js", "ts", "srt", "vtt"]

    static func list(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_list", description: "列出 iTalk 文件夹（“文件”App › 我的 iPhone › iTalk）中的文件", parameters: [
            "folder": ParamSpec(.string, "子文件夹，默认根目录", required: false, maxLength: 200),
            "query": ParamSpec(.string, "按文件名筛选", required: false, maxLength: 60)
        ], permission: .readOnly, capability: .files, dataClass: .personal)) { a, _ in
            let dir = a.str("folder").map { try? resolve($0, root: ctx.filesRoot) } ?? ctx.filesRoot
            guard let dir else { throw fail("文件夹无效") }
            try FileManager.default.createDirectory(at: ctx.filesRoot, withIntermediateDirectories: true)
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
            var items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            if let q = a.str("query")?.lowercased() { items = items.filter { $0.lastPathComponent.lowercased().contains(q) } }
            let list: [JSONValue] = items.prefix(200).map { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return .object(["path": .string(rel(u, root: ctx.filesRoot)), "folder": .bool(v?.isDirectory ?? false),
                                "bytes": .number(Double(v?.fileSize ?? 0)), "modified": .string(v?.contentModificationDate.map { ArgDate.iso($0) } ?? "")])
            }
            var facts: [ToolOutput.Fact] = [
                .init("__card", "files"),
                .init("count", "\(list.count)"),
            ]
            for (idx, u) in items.prefix(4).enumerated() {
                let v = try? u.resourceValues(forKeys: Set(keys))
                let name = u.lastPathComponent.replacingOccurrences(of: "|", with: " ")
                let isDir = (v?.isDirectory ?? false) ? "1" : "0"
                let bytes = "\(v?.fileSize ?? 0)"
                facts.append(.init("f\(idx)", "\(name)|\(isDir)|\(bytes)"))
            }
            return ToolOutput(value: .object(["files": .array(list), "note": .string("其他 App 的文件需用户通过 files_import 选择后才可访问。")]),
                              summary: "\(list.count) 个项目", facts: facts)
        }
    }

    static func readText(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_read", description: "读取 iTalk 文件夹中的文本文件或 PDF 的文字", parameters: [
            "path": ParamSpec(.string, "相对路径", maxLength: 300),
            "offset": ParamSpec(.integer, "起始字符", required: false, minimum: 0)
        ], permission: .readOnly, capability: .files, dataClass: .personal)) { a, _ in
            let url = try resolve(a.str("path") ?? "", root: ctx.filesRoot)
            let ext = url.pathExtension.lowercased()
            let text: String
            if ext == "pdf" { text = try PDFSkills.text(url, pages: nil) }
            else if textTypes.contains(ext) || ext.isEmpty {
                let data = try Data(contentsOf: url)
                guard data.count <= 20_000_000 else { throw fail("文件太大") }
                text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            } else if ["rtf", "rtfd", "doc", "docx", "odt", "webarchive"].contains(ext),
                      let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string { text = s }
            else { throw fail("不支持读取 .\(ext) 文件的文字") }
            let chars = Array(text), start = min(a.int("offset") ?? 0, chars.count), end = min(chars.count, start + 6000)
            var o: [String: JSONValue] = ["path": .string(rel(url, root: ctx.filesRoot)), "text": .string(String(chars[start..<end])), "totalCharacters": .number(Double(chars.count))]
            if end < chars.count { o["more"] = .string("继续：offset \(end)") }
            return ToolOutput(value: .object(o), summary: "已读取 \(url.lastPathComponent)", facts: [
                .init("__card", "file_item"), .init("action", "read"), .init("name", url.lastPathComponent),
                .init("chars", "\(chars.count)"), .init("snippet", String(text.prefix(120)).replacingOccurrences(of: "\n", with: " ")),
            ])
        }
    }

    static func write(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_write", description: "在 iTalk 文件夹中新建或覆盖一个文本文件（覆盖已有文件需用户确认）", parameters: [
            "path": ParamSpec(.string, "相对路径，如 笔记/购物清单.md", maxLength: 300),
            "content": ParamSpec(.string, "内容", maxLength: 200_000),
            "append": ParamSpec(.boolean, "追加到末尾", required: false)
        ], permission: .confirmBeforeAction, capability: .files, dataClass: .personal),
        describe: { a in "\(a.flag("append") == true ? "追加到" : "写入")文件「\(a.str("path") ?? "")」（\(a.str("content")?.count ?? 0) 字）" }) { a, _ in
            let url = try resolve(a.str("path") ?? "", root: ctx.filesRoot)
            guard textTypes.contains(url.pathExtension.lowercased()) || url.pathExtension.isEmpty else { throw fail("只能写入文本文件") }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let content = a.str("content") ?? ""
            do {
                if a.flag("append") == true, FileManager.default.fileExists(atPath: url.path) {
                    let h = try FileHandle(forWritingTo: url)
                    defer { try? h.close() }
                    let start = try h.seekToEnd(), payload = Data(("\n" + content).utf8)
                    try h.write(contentsOf: payload); try h.synchronize()
                    let reader = try FileHandle(forReadingFrom: url)
                    defer { try? reader.close() }
                    guard try reader.seekToEnd() == start + UInt64(payload.count) else { throw fail("追加长度未核实") }
                    try reader.seek(toOffset: start)
                    guard try reader.read(upToCount: payload.count) == payload else { throw fail("追加内容未核实") }
                } else {
                    let payload = Data(content.utf8)
                    try payload.write(to: url, options: .atomic)
                    guard try Data(contentsOf: url) == payload else { throw fail("写入内容未核实") }
                }
            } catch { throw ToolFailure("写入或读回核验失败，请检查文件，勿自动重复写入", retryable: false, outcomeUnknown: true) }
            return ToolOutput(value: .object(["path": .string(rel(url, root: ctx.filesRoot)), "verified": .bool(true)]),
                              summary: "已保存 \(url.lastPathComponent)",
                              facts: [.init("__card", "file_item"), .init("action", "write"), .init("name", url.lastPathComponent), .init("chars", "\(content.count)"), .init("snippet", String(content.prefix(120)).replacingOccurrences(of: "\n", with: " "))])
        }
    }

    static func importFile(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_import", description: "让用户从“文件”App（iCloud 云盘、其他 App 的文件）选择一个文件导入 iTalk", permission: .lowRiskAction,
                        capability: .files, dataClass: .personal, timeoutSeconds: 600)) { _, _ in
            guard let picked = await ctx.presenter.pickDocument() else { return out(["imported": .bool(false)], "用户取消了选择") }
            let dir = ctx.filesRoot.appendingPathComponent("导入", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var dest = dir.appendingPathComponent(picked.lastPathComponent)
            var n = 1
            while FileManager.default.fileExists(atPath: dest.path) { n += 1; dest = dir.appendingPathComponent("\(picked.deletingPathExtension().lastPathComponent) \(n).\(picked.pathExtension)") }
            try FileManager.default.copyItem(at: picked, to: dest)
            let relPath = rel(dest, root: ctx.filesRoot)
            return ToolOutput(value: .object(["imported": .bool(true), "path": .string(relPath)]),
                              summary: "已导入 \(dest.lastPathComponent)",
                              facts: [.init("__card", "file_item"), .init("action", "import"), .init("name", dest.lastPathComponent), .init("path", relPath)])
        }
    }

    static func share(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_share", description: "用系统分享面板分享 iTalk 文件夹中的文件（发给微信、AirDrop、存储到其他位置等）", parameters: [
            "path": ParamSpec(.string, "相对路径", maxLength: 300)
        ], permission: .lowRiskAction, capability: .files, dataClass: .personal, timeoutSeconds: 600)) { a, _ in
            let url = try resolve(a.str("path") ?? "", root: ctx.filesRoot)
            guard FileManager.default.fileExists(atPath: url.path) else { throw fail("文件不存在") }
            let ok = await ctx.presenter.share(url)
            return ToolOutput(value: .object(["shared": .bool(ok)]), summary: ok ? "已分享" : "未分享",
                              facts: [.init("__card", "file_item"), .init("action", ok ? "shared" : "cancelled"), .init("name", url.lastPathComponent)])
        }
    }

    static func delete(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "files_delete", description: "把 iTalk 文件夹中的文件移到“最近删除”（需要用户确认，可恢复）", parameters: [
            "path": ParamSpec(.string, "相对路径", maxLength: 300)
        ], permission: .confirmBeforeAction, capability: .files, dataClass: .personal),
        describe: { a in "删除文件「\(a.str("path") ?? "")」（移到 iTalk › 最近删除，可恢复）" }) { a, _ in
            let url = try resolve(a.str("path") ?? "", root: ctx.filesRoot)
            guard FileManager.default.fileExists(atPath: url.path) else { return out(["deleted": .bool(true), "note": .string("文件已不存在")], "文件已不存在") }
            let bin = ctx.filesRoot.appendingPathComponent("最近删除", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            guard !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: dest.path) else {
                throw ToolFailure("文件移动结果未核实", retryable: false, outcomeUnknown: true)
            }
            return ToolOutput(value: .object(["deleted": .bool(true), "recoverableAt": .string(rel(dest, root: ctx.filesRoot))]),
                              summary: "已移到最近删除",
                              facts: [.init("__card", "file_item"), .init("action", "deleted"), .init("name", url.lastPathComponent)], undo: .init("file_deleted", .object(["from": .string(rel(dest, root: ctx.filesRoot)), "to": .string(rel(url, root: ctx.filesRoot))])))
        }
    }
}

enum PDFSkills {
    static func text(_ url: URL, pages: ClosedRange<Int>?) throws -> String {
        guard let doc = PDFDocument(url: url) else { throw fail("无法打开 PDF（可能已加密）") }
        return try extractPages(doc, from: pages?.lowerBound ?? 1, to: pages?.upperBound ?? doc.pageCount).text
    }

    static func extractPages(_ doc: PDFDocument, from: Int, to: Int?) throws -> (text: String, last: Int) {
        guard !doc.isLocked, doc.pageCount > 0 else { throw fail("PDF 已加密或没有可读页面") }
        guard from > 0, from <= doc.pageCount else { throw fail("起始页超出范围，文档共 \(doc.pageCount) 页") }
        let last = min(to ?? (from + min(9, doc.pageCount - from)), doc.pageCount)
        guard last >= from else { throw fail("结束页不能早于起始页") }
        let text = (from...last).compactMap { page -> String? in
            guard let body = doc.page(at: page - 1)?.string, !body.isEmpty else { return nil }
            return "【第\(page)页】\n" + body
        }.joined(separator: "\n")
        return (text, last)
    }

    static func source(_ a: JSONValue, ctx: AppleSkillContext) async throws -> URL {
        if let id = a.str("attachment").flatMap(UUID.init(uuidString:)), let u = await ctx.attachmentURL(id) { return u }
        return try FileSkills.resolve(a.str("path") ?? "", root: ctx.filesRoot)
    }

    static func extract(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "pdf_read", description: "读取 PDF 的页数、标题和指定页的文字", parameters: [
            "path": ParamSpec(.string, "iTalk 文件中的 PDF 路径", required: false, maxLength: 300),
            "attachment": ParamSpec(.string, "或：对话附件 id", required: false, maxLength: 40),
            "fromPage": ParamSpec(.integer, "起始页，默认 1", required: false, minimum: 1),
            "toPage": ParamSpec(.integer, "结束页，默认起始页后 9 页", required: false, minimum: 1)
        ], permission: .readOnly, capability: .documents, dataClass: .personal, timeoutSeconds: 30)) { a, _ in
            let url = try await source(a, ctx: ctx)
            guard let doc = PDFDocument(url: url) else { throw fail("无法打开 PDF") }
            func page(_ name: String) throws -> Int? {
                guard let raw = a[name] else { return nil }
                guard let number = raw.number, let value = Int(exactly: number), value > 0 else { throw fail("页码必须为有效正整数") }
                return value
            }
            let from = try page("fromPage") ?? 1
            let (t, last) = try extractPages(doc, from: from, to: page("toPage"))
            let pdfTitle = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? url.lastPathComponent
            let rangeText = "\(from)-\(last)"
            return ToolOutput(
                value: .object(["pages": .number(Double(doc.pageCount)), "title": .string(pdfTitle),
                                "text": .string(String(t.prefix(12_000))), "range": .string(rangeText),
                                "truncated": .bool(t.count > 12_000), "hasText": .bool(!t.isEmpty)]),
                summary: "已读取 PDF（共 \(doc.pageCount) 页）",
                facts: [
                    .init("__card", "pdf"),
                    .init("action", "read"),
                    .init("title", pdfTitle),
                    .init("pages", "\(doc.pageCount)"),
                    .init("range", rangeText),
                    .init("path", FileSkills.rel(url, root: ctx.filesRoot)),
                ]
            )
        }
    }

    static func search(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "pdf_search", description: "在 PDF 中查找文字，返回所在页和上下文", parameters: [
            "path": ParamSpec(.string, "PDF 路径", required: false, maxLength: 300),
            "attachment": ParamSpec(.string, "或：附件 id", required: false, maxLength: 40),
            "query": ParamSpec(.string, "要查找的文字", maxLength: 100)
        ], permission: .readOnly, capability: .documents, dataClass: .personal, timeoutSeconds: 30)) { a, _ in
            let url = try await source(a, ctx: ctx)
            guard let doc = PDFDocument(url: url), let q = a.str("query") else { throw fail("无法打开 PDF 或缺少查找内容") }
            let rawHits = doc.findString(q, withOptions: [.caseInsensitive]).prefix(20)
            let hits: [JSONValue] = rawHits.compactMap { sel -> JSONValue? in
                guard let page = sel.pages.first else { return nil }
                let ext = sel.copy() as! PDFSelection; ext.extend(atStart: 60); ext.extend(atEnd: 60)
                return .object(["page": .number(Double(doc.index(for: page) + 1)), "context": .string(ext.string ?? "")])
            }
            let pdfTitle = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? url.lastPathComponent
            var facts: [ToolOutput.Fact] = [
                .init("__card", "pdf"), .init("action", "search"), .init("title", pdfTitle),
                .init("pages", "\(doc.pageCount)"), .init("matches", "\(hits.count)"),
                .init("path", FileSkills.rel(url, root: ctx.filesRoot)),
            ]
            for (idx, sel) in rawHits.prefix(3).enumerated() {
                if let page = sel.pages.first {
                    let ext = sel.copy() as! PDFSelection; ext.extend(atStart: 30); ext.extend(atEnd: 40)
                    let ctxText = (ext.string ?? "").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: " ")
                    facts.append(.init("m\(idx)", "\(doc.index(for: page) + 1)|\(String(ctxText.prefix(80)))"))
                }
            }
            return ToolOutput(value: .object(["matches": .array(hits)]), summary: "找到 \(hits.count) 处", facts: facts)
        }
    }

    /// Text → paginated A4 PDF with CoreText (works on iPhone and Mac; no UIKit).
    static func render(title: String, body: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let pdf = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else { return Data() }
        let full = NSMutableAttributedString()
        let titleFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 20, nil), bodyFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, 12, nil)
        full.append(NSAttributedString(string: title + "\n\n", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): titleFont]))
        full.append(NSAttributedString(string: body, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): bodyFont]))
        let setter = CTFramesetterCreateWithAttributedString(full)
        var pos = 0
        while pos < full.length {
            pdf.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: pos, length: 0), CGPath(rect: box.insetBy(dx: 56, dy: 64), transform: nil), nil)
            CTFrameDraw(frame, pdf)
            pdf.endPDFPage()
            let visible = CTFrameGetVisibleStringRange(frame).length
            if visible == 0 { break }
            pos += visible
        }
        pdf.closePDF()
        return data as Data
    }

    static func create(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "pdf_create", description: "把文字生成 PDF 保存到 iTalk 文件夹（之后可用 files_share 分享）", parameters: [
            "name": ParamSpec(.string, "文件名（不含扩展名）", maxLength: 80),
            "title": ParamSpec(.string, "标题", maxLength: 120),
            "text": ParamSpec(.string, "正文", maxLength: 200_000)
        ], permission: .lowRiskAction, capability: .documents, dataClass: .personal)) { a, _ in
            guard let name = a.str("name"), !name.contains("/") else { throw fail("文件名无效") }
            let url = try FileSkills.resolve("文档/\(name).pdf", root: ctx.filesRoot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = render(title: a.str("title") ?? name, body: a.str("text") ?? "")
            try data.write(to: url, options: .atomic)
            let pages = PDFDocument(data: data)?.pageCount ?? 0
            let relPath = FileSkills.rel(url, root: ctx.filesRoot)
            return ToolOutput(
                value: .object(["path": .string(relPath), "pages": .number(Double(pages))]),
                summary: "已生成 \(name).pdf（\(pages) 页）",
                facts: [
                    .init("__card", "pdf"),
                    .init("action", "create"),
                    .init("title", a.str("title") ?? "\(name).pdf"),
                    .init("pages", "\(pages)"),
                    .init("path", relPath),
                ]
            )
        }
    }
}

enum AudioSkills {
    static func transcribe(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "audio_transcribe", description: "在设备上把录音/音频文件转成文字（普通话或英语）", parameters: [
            "path": ParamSpec(.string, "iTalk 文件中的音频路径（m4a/mp3/wav/caf）", maxLength: 300),
            "language": ParamSpec(.string, "默认 zh-CN", required: false, enumValues: ["zh-CN", "en-US", "zh-TW", "yue-CN"])
        ], permission: .readOnly, capability: .audio, dataClass: .personal, timeoutSeconds: 600)) { a, _ in
            let url = try FileSkills.resolve(a.str("path") ?? "", root: ctx.filesRoot)
            let lang = a.str("language") ?? "zh-CN"
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: lang)) else { throw fail("不支持该语言的设备端转写") }
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await install.downloadAndInstall() }
            let file = try AVAudioFile(forReading: url)
            let collect = Task { () -> String in
                var text = ""
                for try await r in transcriber.results where r.isFinal { text += String(r.text.characters) }
                return text
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            let text = try await collect.value
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            return ToolOutput(
                value: .object(["text": .string(String(text.prefix(20_000))), "seconds": .number(seconds.rounded())]),
                summary: "已转写 \(Int(seconds)) 秒音频",
                facts: [
                    .init("__card", "audio"),
                    .init("name", url.lastPathComponent),
                    .init("seconds", "\(Int(seconds.rounded()))"),
                    .init("language", lang),
                    .init("text", String(text.replacingOccurrences(of: "\n", with: " ").prefix(160))),
                ]
            )
        }
    }
}
