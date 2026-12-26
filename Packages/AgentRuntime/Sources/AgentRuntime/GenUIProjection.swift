import Foundation

// IT-1224-R (AppleSkills/FileSkills.swift). One projection for wire checks,
// restored chat history, streamed cards and local state changes.
public enum GenUIProjection {
    // IT1225-UIReality (apps/UITests/AssistantUITests.swift). A revised layout
    // can move controls into tab pages or rich table cells. Inspect the same
    // static nodes for inheritance and input validation, never data or templates.
    private static func visitControls(_ root: UIValue, depthLimit: Int, _ body: (UIValue) -> Void) {
        func visit(_ node: UIValue, depth: Int) {
            guard depth < depthLimit else { return }
            body(node)
            switch node["type"]?.string {
            case "tabs":
                let tabs = node["items"]?.array ?? node["tabs"]?.array ?? []
                for tab in tabs.prefix(8) {
                    for child in (tab["children"]?.array ?? []).prefix(40) {
                        visit(child, depth: depth + 1)
                    }
                }
            case "table":
                for row in (node["rows"]?.array ?? []).prefix(80) {
                    for cell in row.array ?? [] where cell["type"] != nil {
                        visit(cell, depth: depth + 1)
                    }
                }
            default:
                for child in node["children"]?.array ?? [] { visit(child, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
    }

    // IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). Only explicit, compatible
    // numeric/boolean controls may seed a later version within one local chat.
    // Neither a document's default values nor its completed actions are inputs.
    public struct Continuation: Sendable {
        private let conversation: Substring
        private let turn: Substring
        private let document: Substring
        private let targets: [String: UIValue]
        private let initial: [String: UIValue]

        private static func identity(_ id: String) -> [Substring]? {
            let parts = id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0] == "chat",
                  UUID(uuidString: String(parts[1])) != nil,
                  UUID(uuidString: String(parts[2])) != nil, !parts[3].isEmpty else { return nil }
            return parts
        }

        public init?(_ doc: GenUIDocument, request: UIValue) {
            guard let parts = Self.identity(doc.id), request["id"]?.string == String(parts[3]),
                  let keys = request["inheritState"]?.array, !keys.isEmpty, keys.count <= 32 else { return nil }
            let allowed = Set(keys.compactMap { key -> String? in
                guard case .string(let name) = key, !name.isEmpty, name.utf8.count <= 96,
                      !name.hasPrefix("_"), doc.initialState[name] != nil else { return nil }
                return name
            })
            var bindings: [String: UIValue] = [:]
            var seen: Set<String> = []
            GenUIProjection.visitControls(doc.root, depthLimit: 15) { node in
                if let key = node["bind"]?.string, allowed.contains(key) {
                    if seen.insert(key).inserted,
                       ["slider", "stepper", "toggle"].contains(node["type"]?.string ?? "") {
                        bindings[key] = node
                    } else { bindings[key] = nil }
                }
            }
            guard !bindings.isEmpty else { return nil }
            conversation = parts[1]
            turn = parts[2]
            document = parts[3]
            targets = bindings
            initial = doc.initialState
        }

        public func accepts(_ id: String) -> Bool {
            guard let parts = Self.identity(id) else { return false }
            return parts[1] == conversation && parts[2] != turn && parts[3] == document
        }

        public func editedValues(from id: String, state: [String: UIValue],
                                 controls: [String: String]) -> [String: UIValue] {
            guard accepts(id) else { return [:] }
            var values: [String: UIValue] = [:]
            for (key, target) in targets {
                guard let kind = controls[key], kind == target["type"]?.string,
                      let value = state[key], let seed = initial[key] else { continue }
                switch (kind, value, seed) {
                case ("toggle", .bool, .bool): values[key] = value
                case ("slider", .number(let n), .number), ("stepper", .number(let n), .number):
                    let lo = target["min"] ?? .number(0), hi = target["max"] ?? .number(100)
                    let stride = target["step"] ?? .number(kind == "slider" ? 0 : 1)
                    guard case .number(let lower) = lo, case .number(let upper) = hi,
                          case .number(let step) = stride, step >= 0, n.isFinite,
                          lower < upper, n >= lower, n <= upper else { continue }
                    if step > 0 {
                        let index = (n - lower) / step
                        guard abs(index.rounded() - index) < 1e-7 else { continue }
                    }
                    values[key] = value
                default: continue
                }
            }
            return values
        }
    }

    // IT1225-ModelUI. Offline native measurement only. Unknown types, rich
    // Markdown, external media and unbounded repeat expansion are not probed.
    public static func supportsIsolatedLayout(_ document: GenUIDocument) -> Bool {
        let pure: Set<String> = [
            "stack", "vstack", "column", "row", "hstack", "flow", "wrap", "layers", "grid",
            "section", "card", "divider", "spacer", "text", "icon", "badge", "metric", "progress",
            "scale", "comparison", "keyvalue", "steps", "list", "chart", "canvas", "callout",
            "accordion", "tabs", "pressable", "button", "chips", "toggle", "slider", "stepper",
            "numberfield", "textfield", "picker", "segmented"
        ]
        var count = 0
        func check(_ entry: UIValue, depth: Int) -> Bool {
            count += 1
            guard depth <= 32, count <= 4096 else { return false }
            switch entry {
            case .object(let fields):
                if let kind = fields["type"], !pure.contains(kind.string.lowercased()) { return false }
                return fields.allSatisfy { key, value in
                    if key == "action" || key == "onTap" { return true }
                    if fields["type"] == .string("canvas"), key == "shapes" {
                        // These are vector drawing commands, never native child views.
                        return (value.array?.count ?? 0) <= 512
                    }
                    return check(value, depth: depth + 1)
                }
            case .array(let values):
                return values.allSatisfy { check($0, depth: depth + 1) }
            default: return true
            }
        }
        return check(document.root, depth: 0) && check(.object(document.initialState), depth: 0)
    }

    // Keep the edit buffer separate from expression values. Empty and
    // out-of-range input must not silently participate as zero.
    public struct NumberForm: Equatable, Sendable {
        public var state: [String: UIValue]
        public var raw: [String: String] = [:]
        public var invalid: Set<String> = []
    }

    public static func decimalInput(_ raw: String) -> String {
        raw.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "。", with: ".")
    }

    public static func decimal(_ input: UIValue) -> Double? {
        if case .number(let n) = input { return n.isFinite ? n : nil }
        guard case .string(let raw) = input, raw.utf8.count <= 96 else { return nil }
        let value = decimalInput(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard value.wholeMatch(of: /[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)/) != nil,
              let n = Double(value), n.isFinite else { return nil }
        return n
    }

    public static func numberForm(_ root: UIValue, state: [String: UIValue]) -> NumberForm {
        var result = NumberForm(state: state)
        visitControls(root, depthLimit: 18) { node in
            if let type = node["type"]?.string, ["segmented","picker","chips"].contains(type),
               let key = node["bind"]?.string, let selected = state[key],
               let choices = node["options"]?.array {
                // Old renderers stored translated labels for id-only choices.
                // Recover only an unambiguous exact label. Leave real values alone.
                func restored(_ old: UIValue) -> UIValue {
                    guard case .string(let label) = old, !label.isEmpty,
                          !choices.contains(where: { optionValue($0).string == label }) else { return old }
                    let matches = choices.filter { $0["label"]?.string == label }
                    guard matches.count == 1, let one = matches.first, one["value"] == nil,
                          case .string(let id) = one["id"], !id.isEmpty, !id.contains("{{") else { return old }
                    return .string(id)
                }
                result.state[key] = selected.array.map { .array($0.map(restored)) } ?? restored(selected)
            }
            if node["type"]?.string == "numberfield", let key = node["bind"]?.string, !key.isEmpty {
                let value = state[key] ?? node["value"] ?? .null
                result.raw[key] = value.string
                func bound(_ field: String) -> Double? {
                    node[field].flatMap { UIExpression.resolve($0, state: state).number }
                }
                if let n = decimal(value), n >= (bound("min") ?? -.infinity), n <= (bound("max") ?? .infinity),
                   !result.invalid.contains(key) {
                    result.state[key] = .number(n)
                } else {
                    result.state[key] = .null
                    result.invalid.insert(key)
                }
            }
        }
        return result
    }

    public static func optionValue(_ option: UIValue) -> UIValue {
        guard case .object = option else { return option }
        if let value = option["value"] { return value }
        if let id = option["id"], !id.string.isEmpty { return id }
        return option["label"] ?? .null
    }

    // IT-1224-OPEN (Runner.swift). Interpret appearance as data, never code.
    // The same local expressions drive measurements, colors and interaction.
    public struct Appearance: Equatable, Sendable {
        public let plain: Bool
        public let backgrounds: [String]
        public let direction: String
        public let foreground: String?
        public let border: String?
        public let borderWidth: Double
        public let paddingX, paddingY, radius: Double
        public let fullWidth: Bool
        public let fontSize: Double?
        public let fontDesign: String?
        public let darkBackground: Bool?

        public static func fields(_ node: UIValue) -> UIValue? {
            if case .object = node["appearance"] { return node["appearance"] }
            if case .object = node["style"] { return node["style"] }
            return nil
        }

        public static func rgb(_ color: String) -> UInt32? {
            let value = color.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.hasPrefix("#"), value.utf8.count == 4 || value.utf8.count == 7 else { return nil }
            let digits = value.dropFirst()
            let hex = digits.count == 3 ? digits.map { String(repeating: String($0), count: 2) }.joined() : String(digits)
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
            return UInt32(hex, radix: 16)
        }

        private static func luminance(_ color: String) -> Double? {
            if color.lowercased() == "black" { return 0 }
            if color.lowercased() == "white" { return 1 }
            guard let rgb = rgb(color) else { return nil }
            func channel(_ shift: Int) -> Double {
                let c = Double((rgb >> shift) & 255) / 255
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }

        public static func isDark(_ color: String) -> Bool? {
            luminance(color).map { $0 < 0.179 }
        }

        public static func needsTextShadow(ink: String, paper: String) -> Bool {
            guard let a = luminance(ink), let b = luminance(paper) else { return false }
            return (max(a, b) + 0.05) / (min(a, b) + 0.05) < 4.5
        }

        // IT1225-COMPOSE (GenUIWireProtocol.swift). The same state and light/dark
        // resolution applies to backgrounds, marks, controls and their labels.
        public static func variant(_ raw: UIValue?, state: [String: UIValue], dark: Bool) -> UIValue {
            guard let raw else { return .null }
            let value = UIExpression.resolve(raw, state: state)
            guard let selected = value[dark ? "dark" : "light"] ?? value["light"] ?? value["dark"] else { return value }
            return UIExpression.resolve(selected, state: state)
        }

        public static func colorName(_ raw: UIValue?, state: [String: UIValue], dark: Bool) -> String? {
            guard case .string(let name) = variant(raw, state: state, dark: dark) else { return nil }
            let c = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !c.isEmpty, c.utf8.count <= 32, !c.hasPrefix("#") || rgb(c) != nil else { return nil }
            return c
        }

        /// A local palette override affects only this branch, never the stored state or siblings.
        public static func palette(for node: UIValue, inheriting theme: UIValue?) -> UIValue? {
            let style = fields(node)
            let accent = style?["accent"] ?? node["accent"]
            let series = style?["series"]
            guard accent != nil || series != nil else { return theme }
            var fields: [String: UIValue] = [:]
            if case .object(let old) = theme { fields = old }
            if case .string = theme { fields["accent"] = theme }
            if let accent { fields["accent"] = accent }
            if let series { fields["series"] = series }
            return .object(fields)
        }

        // IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). Only an authored
        // series assigns colors to siblings. Adjacency is not a color choice.
        public static func progressSeries(_ nodes: [UIValue], theme: UIValue?,
                                          state: [String: UIValue], dark: Bool) -> [UIValue] {
            guard nodes.count > 1, nodes.contains(where: { $0["type"] == .string("progress") }) else { return nodes }
            guard let colors = variant(theme?["series"], state: state, dark: dark).array,
                  !colors.isEmpty else { return nodes }
            var rows = nodes
            var ordinal = 0
            for (i, node) in nodes.enumerated() {
                guard node["type"] == .string("progress") else { ordinal = 0; continue }
                defer { ordinal += 1 }
                guard ordinal > 0 || (i + 1 < nodes.count && nodes[i + 1]["type"] == .string("progress")),
                      case .object(var row) = node, row["color"] == nil, row["tone"] == nil,
                      row["accent"] == nil, fields(node)?["accent"] == nil else { continue }
                row["color"] = colors[ordinal % colors.count]
                rows[i] = .object(row)
            }
            return rows
        }

        public init(_ fields: UIValue?, state: [String: UIValue], dark: Bool, document: Bool = false) {
            func resolved(_ raw: UIValue?) -> UIValue {
                Self.variant(raw, state: state, dark: dark)
            }
            func color(_ raw: UIValue?) -> String? {
                Self.colorName(raw, state: state, dark: dark)
            }
            func number(_ raw: UIValue?, _ limits: ClosedRange<Double>) -> Double? {
                guard let value = resolved(raw).number, value.isFinite else { return nil }
                return max(limits.lowerBound, min(limits.upperBound, value))
            }
            let frame = resolved(fields?["frame"]).string.lowercased()
            let bg = resolved(fields?["background"] ?? fields?["gradient"] ?? (document ? fields?["surface"] : nil))
            let stops = bg["colors"]?.array ?? bg.array ?? [bg]
            backgrounds = stops.prefix(8).compactMap { color($0) }
            direction = resolved(fields?["direction"] ?? bg["direction"]).string.lowercased()
            foreground = color(fields?["foreground"] ?? fields?["textColor"])
            let stroke = fields?["border"]
            border = color(stroke?["color"] ?? stroke ?? fields?["borderColor"])
            borderWidth = number(fields?["borderWidth"] ?? stroke?["width"], 0...6) ?? (border == nil ? 0 : 1)
            // IT1225-ModelUI. Keep explicit legacy frames, without turning
            // an authored color, border or gradient into a padded card.
            plain = !["card", "panel", "true"].contains(frame)
            let inset = number(fields?["padding"], 0...48) ?? (document && !plain ? 16 : 0)
            paddingX = number(fields?["paddingX"], 0...48) ?? inset
            paddingY = number(fields?["paddingY"], 0...48) ?? inset
            radius = number(fields?["radius"] ?? fields?["cornerRadius"], 0...64) ?? (document && !plain ? 21 : 0)
            fullWidth = resolved(fields?["fullWidth"]).truthy
            fontSize = number(fields?["fontSize"], 10...72)
            fontDesign = fields?["fontDesign"].map { resolved($0).string }
            darkBackground = backgrounds.first.flatMap(Self.isDark)
        }
    }

    // IT1225-COMPOSE. Unavailable readings and invalid scales have no position.
    // A zero reading is real. Do not clamp an outlier onto an endpoint.
    public static func position(_ value: UIValue, min: Double, max: Double) -> Double? {
        guard min.isFinite, max.isFinite, max > min, (max - min).isFinite,
              let n = decimal(value), n >= min, n <= max else { return nil }
        return (n - min) / (max - min)
    }

    public struct Scale: Sendable, Equatable {
        public struct Marker: Sendable, Equatable, Identifiable {
            public let id: Int
            public let label: String
            public let value: Double?
            public let position: Double?
            public let color: String?
            public let symbol: String?
        }

        public let lower: Double
        public let upper: Double
        public let unit: String
        public let markers: [Marker]

        /// Offset only vertically, never move a reading along the measured axis.
        public var lanes: [[Marker]] {
            var rows: [[Marker]] = []
            for mark in markers {
                guard let x = mark.position else { continue }
                if let i = rows.firstIndex(where: { row in row.allSatisfy { abs(($0.position ?? x) - x) >= 0.09 } }) {
                    rows[i].append(mark)
                } else {
                    rows.append([mark])
                }
            }
            return rows
        }

        public init?(_ node: UIValue, state: [String: UIValue], dark: Bool) {
            func resolve(_ value: UIValue?) -> UIValue {
                value.map { UIExpression.resolve($0, state: state) } ?? .null
            }
            guard let lo = decimal(resolve(node["min"])), let hi = decimal(resolve(node["max"])),
                  hi > lo, (hi - lo).isFinite,
                  let items = resolve(node["markers"]).array, (1...12).contains(items.count) else { return nil }
            lower = lo
            upper = hi
            unit = resolve(node["unit"]).string
            markers = items.enumerated().map { i, item in
                let read = resolve(item["value"])
                return Marker(id: i, label: resolve(item["label"]).string,
                              value: decimal(read), position: position(read, min: lo, max: hi),
                              color: Appearance.colorName(item["color"] ?? item["tone"], state: state, dark: dark),
                              symbol: item["symbol"].map { resolve($0).string })
            }
        }
    }

    // IT1225-ModelUI. A range supplies data, not permission to add a graphic.
    // A declared binding still opts into the legacy comparison interaction.
    // A selected reference is an item ID, never a row number or inferred target.
    public struct Comparison: Sendable, Equatable {
        public struct Item: Sendable, Identifiable, Equatable {
            public let id: Int
            public let key: String
            public let label: String
            public let value: String?
            public let unit: String
            public let color: String?
            public let symbol: String?
            fileprivate let number: Double?
            public var comparable: Bool { number != nil && !unit.isEmpty }
        }

        public let items: [Item]
        public let scale: Scale?
        public let binding: String?
        public let reference: Item?
        public let showDifference: Bool

        public func difference(for item: Item) -> Double? {
            guard showDifference, let reference, item.id != reference.id, !item.unit.isEmpty, item.unit == reference.unit,
                  let value = item.number, let baseline = reference.number else { return nil }
            let difference = value - baseline
            return difference.isFinite ? difference : nil
        }

        public init?(_ node: UIValue, state: [String: UIValue], dark: Bool) {
            func resolve(_ raw: UIValue?) -> UIValue {
                raw.map { UIExpression.resolve($0, state: state) } ?? .null
            }
            guard let records = resolve(node["items"]).array, (1...12).contains(records.count) else { return nil }
            var rows: [Item] = []
            for (index, record) in records.enumerated() {
                let label = resolve(record["label"]).string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, record["value"] != nil else { return nil }
                let raw = resolve(record["value"])
                let value = raw.string.trimmingCharacters(in: .whitespacesAndNewlines)
                let unit = resolve(record["unit"] ?? node["unit"]).string.trimmingCharacters(in: .whitespacesAndNewlines)
                rows.append(Item(id: index, key: resolve(record["id"]).string, label: label,
                                  value: value.isEmpty ? nil : value, unit: unit,
                                  color: Appearance.colorName(record["color"] ?? record["tone"], state: state, dark: dark),
                                  symbol: record["symbol"].map { resolve($0).string },
                                  number: decimal(raw)))
            }
            items = rows
            showDifference = node["showDifference"] == nil || resolve(node["showDifference"]).truthy
            let bind = node["bind"]?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !bind.isEmpty, rows.allSatisfy({ !$0.key.isEmpty }), Set(rows.map(\.key)).count == rows.count {
                binding = bind
                reference = rows.first { state[bind]?.string == $0.key && $0.comparable }
            } else {
                binding = nil
                reference = nil
            }
            if resolve(node["showScale"]).truthy,
               let unit = rows.first?.unit, !unit.isEmpty, rows.allSatisfy({ $0.unit == unit }),
               let lower = node["min"], let upper = node["max"],
               let axis = Scale(.object(["markers": .array(records), "min": lower, "max": upper, "unit": .string(unit)]),
                                state: state, dark: dark),
               axis.markers.filter({ $0.position != nil }).count >= 2 {
                scale = axis
            } else {
                scale = nil
            }
        }
    }

    // IT-1224-OPEN. Preserve legacy center anchors where they fit. For an
    // unspecified anchor at a canvas edge, keep the author's inset instead
    // of clipping half the glyphs. Explicit anchors use SVG conventions.
    public static func canvasLabelOrigin(at point: CGPoint, measured label: CGSize, canvas: CGSize,
                                         anchor: String) -> CGPoint {
        let limit = max(0, canvas.width - label.width)
        let mid = point.x - label.width / 2
        let left: CGFloat
        switch anchor.lowercased() {
        case "left", "start", "leading": left = point.x
        case "right", "end", "trailing": left = point.x - label.width
        case "center", "middle": left = mid
        default:
            left = mid < 0 ? point.x : mid > limit ? point.x - label.width : mid
        }
        let pad = min(4, limit / 2)
        return CGPoint(x: min(limit - pad, max(pad, left)),
                       y: max(0, min(canvas.height - label.height, point.y - label.height / 2)))
    }

    public struct Point: Sendable, Identifiable, Equatable {
        public let id: Int
        public let x: String
        public let y: Double
        public let series: String
        public let color: String?
    }

    /// IT1225-COMPOSE. Categorical bars can distinguish individual readings.
    /// Keep a continuous line together and repeated series consistent with the legend.
    public struct ChartPalette: Sendable, Equatable {
        public let byCategory: Bool
        public let domain: [String]
        public let colors: [String]

        public func key(_ point: Point) -> String {
            byCategory ? point.x : (point.series.isEmpty ? " " : point.series)
        }

        public init(_ points: [Point], kind: String, colors: [String], categorical: Bool) {
            let perCategory = ["pie", "donut"].contains(kind) ||
                (["bar", "point", "scatter", ""].contains(kind) && Set(points.map(\.series)).count <= 1 &&
                    (categorical || points.contains { $0.color != nil }))
            let fallback = colors.isEmpty ? ["accent"] : colors
            var keys: [String] = []
            var values: [String: String] = [:]
            for point in points {
                let name = perCategory ? point.x : (point.series.isEmpty ? " " : point.series)
                if values[name] == nil {
                    values[name] = point.color ?? fallback[keys.count % fallback.count]
                    keys.append(name)
                }
            }
            byCategory = perCategory
            domain = keys
            self.colors = keys.map { values[$0] ?? "accent" }
        }
    }

    public static func normalize(_ type: String, fields: inout [String: UIValue]) {
        switch type {
        case "chips", "picker", "segmented":
            if fields["options"] == nil { fields["options"] = fields["items"] ?? fields["choices"] }
        case "textfield":
            if let kind = (fields["keyboard"] ?? fields["inputType"])?.string.lowercased(),
               ["number", "decimal", "numeric", "decimalpad", "numberpad"].contains(kind) {
                fields["type"] = .string("numberfield")
            }
        case "keyvalue":
            if fields["items"] == nil, let label = fields["label"] ?? fields["key"], let value = fields["value"] {
                fields["items"] = .array([.object(["label": label, "value": value])])
            }
            if let items = fields["items"]?.array {
                fields["items"] = .array(items.map { item in
                    guard case .object(var row) = item else { return item }
                    if row["label"] == nil { row["label"] = row["key"] }
                    return .object(row)
                })
            }
        case "chart":
            if fields["kind"] == nil { fields["kind"] = fields["mark"] ?? fields["chartType"] }
        case "canvas":
            var shapes = fields["shapes"]?.array ?? []
            if let strokes = fields.removeValue(forKey: "strokes")?.array {
                shapes += strokes.map { stroke in
                    if case .object(var s) = stroke {
                        s["kind"] = .string("brush")
                        return .object(s)
                    }
                    return .object(["kind": .string("brush"), "points": stroke])
                }
            }
            if !shapes.isEmpty {
                fields["shapes"] = .array(shapes.map { value in
                    guard case .object(var shape) = value else { return value }
                    let kind = (shape["kind"] ?? shape["type"])?.string.lowercased() ?? ""
                    shape["kind"] = .string(kind)
                    if kind == "rect" || kind == "rectangle" {
                        shape["kind"] = .string("rect")
                        if shape["w"] == nil { shape["w"] = shape["width"] }
                        if shape["h"] == nil { shape["h"] = shape["height"] }
                        shape["width"] = nil
                    }
                    if kind == "text" {
                        if shape["size"] == nil { shape["size"] = shape["fontSize"] }
                        if shape["anchor"] == nil { shape["anchor"] = shape["textAnchor"] ?? shape["align"] }
                    }
                    if kind == "circle" || kind == "ellipse" {
                        if shape["x"] == nil { shape["x"] = shape["cx"] }
                        if shape["y"] == nil { shape["y"] = shape["cy"] }
                        if shape["r"] == nil { shape["r"] = shape["radius"] }
                    }
                    return .object(shape)
                })
            }
        default: break
        }
    }

    public static func points(_ node: UIValue, state: [String: UIValue], dark: Bool = false) -> [Point] {
        let each = node["forEach"] ?? node["each"]
        guard let source = each ?? node["data"],
              let rows = UIExpression.resolve(source, state: state).array else { return [] }
        let specs = node["series"]?.array ?? []
        let item = node["as"]?.string ?? "item", index = node["indexAs"]?.string ?? "index"
        var result: [Point] = []
        for (i, row) in rows.prefix(each == nil ? 200 : 120).enumerated() {
            var scope = state
            scope[item.isEmpty ? "item" : item] = row
            scope[index.isEmpty ? "index" : index] = .number(Double(i))
            func resolve(_ value: UIValue?) -> UIValue {
                value.map { UIExpression.resolve($0, state: scope) } ?? .null
            }
            func column(_ key: UIValue?, fallback: UIValue?) -> UIValue {
                if let key, case .string(let name) = key {
                    if let v = row[name] { return resolve(v) }
                    if name.contains("{{") { return resolve(key) }
                }
                return resolve(fallback)
            }
            let x = each == nil ? column(node["x"] ?? node["xKey"], fallback: row["x"] ?? row["label"] ?? row["name"]) :
                resolve(node["x"] ?? row)
            func append(_ y: UIValue, _ name: UIValue, color: UIValue?) {
                guard let n = y.number, n.isFinite, result.count < 800 else { return }
                result.append(Point(id: result.count, x: x.string.isEmpty ? String(i + 1) : x.string,
                                    y: n, series: name.string,
                                    color: Appearance.colorName(color, state: scope, dark: dark)))
            }
            if specs.isEmpty {
                let y = each == nil ? column(node["y"] ?? node["yKey"], fallback: row["y"] ?? row["value"] ?? row) :
                    resolve(node["y"] ?? node["value"])
                append(y, resolve(row["series"] ?? node["seriesName"]), color: row["color"])
            } else {
                for spec in specs.prefix(16) {
                    let key = spec["key"] ?? spec["dataKey"] ?? spec["y"] ?? spec["value"]
                    let fallback = specs.count == 1 ? row["y"] ?? row["value"] : nil
                    let value = each != nil && spec["key"] == nil && spec["dataKey"] == nil
                        ? resolve(key) : column(key, fallback: fallback)
                    append(value, resolve(spec["name"] ?? spec["label"] ?? spec["key"]), color: spec["color"])
                }
            }
        }
        return result
    }

    public static func issue(_ node: UIValue, path: String = "root", depth: Int = 0) -> String? {
        guard depth < 18 else { return path + ": depth" }
        switch node["type"]?.string {
        case "button", "pressable":
            // IT1225-ModelUI. Require a declared interaction on new submissions.
            // A historical label-only control will render disabled.
            if node["disabled"] != .bool(true) {
                guard let action = node["action"] ?? node["onTap"], action != .null,
                      action.array?.isEmpty != true else { return path + ".action missing" }
            }
        case "comparison":
            guard let values = node["items"] else { return path + ".items missing" }
            if let rows = values.array {
                guard (1...12).contains(rows.count), rows.allSatisfy({
                    $0["label"] != nil && $0["value"] != nil && $0["action"] == nil && $0["onTap"] == nil
                        && $0["children"] == nil && $0["template"] == nil && $0["type"] == nil
                }) else { return path + ".items expects 1...12 comparison readings" }
                if node["bind"] != nil {
                    let ids = rows.compactMap { $0["id"]?.string }
                    guard !ids.contains(""), Set(ids).count == rows.count else {
                        return path + ".items needs unique IDs for selection"
                    }
                }
            } else if !values.string.contains("{{") { return path + ".items expects an array or binding" }
        case "scale":
            guard node["min"] != nil, node["max"] != nil, let markers = node["markers"] else {
                return path + ".scale expects min, max and markers"
            }
            if let lo = node["min"]?.number, let hi = node["max"]?.number, lo >= hi || !(hi - lo).isFinite {
                return path + ".scale requires finite min < max"
            }
            if let items = markers.array {
                guard (1...12).contains(items.count), items.allSatisfy({ $0["label"] != nil && $0["value"] != nil }) else {
                    return path + ".markers expects 1...12 {label,value,color?}"
                }
            } else if !markers.string.contains("{{") { return path + ".markers expects an array" }
        case "numberfield":
            guard let key = node["bind"]?.string, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return path + ".bind missing"
            }
            if let low = node["min"]?.number, let high = node["max"]?.number, low > high {
                return path + ".min exceeds max"
            }
        case "keyvalue":
            guard let items = node["items"]?.array, !items.isEmpty,
                  items.allSatisfy({ $0["label"] != nil && $0["value"] != nil }) else {
                return path + ".items expects [{label,value}]"
            }
        case "chart":
            if node["forEach"] == nil && node["each"] == nil {
                guard let data = node["data"] else { return path + ".data missing" }
                if let rows = data.array, !rows.isEmpty,
                   !rows.contains(where: { $0["y"]?.string.contains("{{") == true || $0["value"]?.string.contains("{{") == true }),
                   !dataContainsBinding(node), points(node, state: [:]).isEmpty {
                    return path + ".data needs numeric y/value or a matching y / series.key column"
                }
            }
        case "canvas":
            guard let shapes = node["shapes"]?.array, !shapes.isEmpty, shapes.count <= 240 else {
                return path + ".shapes expects 1...240 shapes"
            }
            for (i, shape) in shapes.enumerated() {
                let location = path + ".shapes[\(i)]"
                if ["brush", "stroke", "freehand", "pen", "ink"].contains(shape["kind"]?.string ?? "") {
                    guard let points = shape["points"]?.array, (1...512).contains(points.count),
                          points.allSatisfy({ ($0.array?.count ?? 0) >= 2 || ($0["x"] != nil && $0["y"] != nil) }) else {
                        return location + ".points expects [[x,y,pressure?]]"
                    }
                }
            }
        default: break
        }
        for key in ["children","tabs","items"] {
            if key != "children" && node["type"]?.string != "tabs" { continue }
            for (i, child) in (node[key]?.array ?? []).enumerated() {
                if let problem = issue(child, path: path + ".\(key)[\(i)]", depth: depth + 1) { return problem }
            }
        }
        if let template = node["template"] { return issue(template, path: path + ".template", depth: depth + 1) }
        return nil
    }

    private static func dataContainsBinding(_ value: UIValue) -> Bool {
        switch value {
        case .string(let text): return text.contains("{{")
        case .object(let obj): return obj.values.contains(where: dataContainsBinding)
        case .array(let items): return items.contains(where: dataContainsBinding)
        default: return false
        }
    }
}
