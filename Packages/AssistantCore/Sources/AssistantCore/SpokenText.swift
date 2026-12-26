import Foundation

/// Turns an assistant answer (display text) into speakable Mandarin/English chunks following MOSS-TTS-Nano's
/// official robust normalization pipeline (CJK-Latin boundary spacing, hyphen rewriting, structural punctuation,
/// terminal punctuation, and automatic math-to-speech normalization).
public enum SpokenText {
    /// Sentence-sized chunks, each ≤ `maxChunk` characters, in order.
    public static func chunks(_ display: String, maxChunk: Int = 60) -> [String] {
        let clean = normalize(strip(display))
        var out: [String] = [], current = ""
        for ch in clean {
            current.append(ch)
            if "。！？；!?;\n".contains(ch) || (current.count >= maxChunk && "，、,".contains(ch)) {
                let t = finalizeChunk(current)
                if hasSpeakableContent(t) { out.append(t) }
                current = ""
            }
        }
        let t = finalizeChunk(current)
        if hasSpeakableContent(t) { out.append(t) }
        return out
    }

    /// Removes interactive cards, code fences, Markdown syntax and decorative symbols that cause TTS hesitations,
    /// while preserving mathematical expressions so `normalize(_:)` can convert them into natural speech.
    public static func strip(_ s: String) -> String {
        // Whitespace-only input has no speech. In particular, never feed a
        // masked structured document to the regex pipeline.
        guard s.contains(where: { !$0.isWhitespace }) else { return "" }
        var t = s
        // 1. Strip zero-width characters, fullwidth spaces, normalize line endings and Unicode minus signs.
        t = t.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{FF0D}", with: "-")
        t = t.replacingOccurrences(of: #"[\u200b-\u200d\ufeff\ufe0f]"#, with: "", options: .regularExpression)
        // 2. Strip interactive cards, image/video fences, and code blocks (closed or unclosed while streaming).
        t = t.replacingOccurrences(of: #"```(?:italk-ui|italk-image|italk-video|italk-chart)[\s\S]*?(?:```|$)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"```[\s\S]*?(?:```|$)"#, with: "", options: .regularExpression)
        // 3. Strip inline JSON, Markdown images, links, and raw URLs.
        t = t.replacingOccurrences(of: #"\{[^{}]*"[^{}]*\}"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)]+)\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
        // 4. Strip Markdown table dividers, horizontal rules, headings, blockquotes, list prefixes, and emphasis markers.
        t = t.replacingOccurrences(of: #"(?m)^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?\s*$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*(?:[-*_]\s*){3,}$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s{0,3}#{1,6}\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*>+\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*([-*•●○▪▫▸▶]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        for token in ["**", "__", "~~", "`", "$$", "\\left", "\\right", "\\(", "\\)", "\\[", "\\]"] {
            t = t.replacingOccurrences(of: token, with: "")
        }
        t = t.replacingOccurrences(of: "$", with: "")
        // 5. Preserve mathematical absolute value `|...|` before converting Markdown table pipes `|` to commas.
        t = t.replacingOccurrences(of: #"(?<!^)\|([A-Za-z0-9+\-×÷*/^.\s]{1,20})\|"#, with: "$1的绝对值", options: .regularExpression)
        // Structural punctuation normalization:
        // Flow arrows -> Chinese comma pause; long dashes / ellipsis -> period; table pipes -> comma.
        t = t.replacingOccurrences(of: #"\s*(?:<[-=]+>|[-=]+>|<[-=]+|[→←↔⇒⇐⇔⟶⟵⟷⟹⟸⟺↦↤↪↩])\s*"#, with: "，", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*(?:—|–|―|-){2,}\s*"#, with: "。", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?:\.{3,}|…{2,}|…)"#, with: "。", options: .regularExpression)
        t = t.replacingOccurrences(of: "|", with: "，")
        // Preserve natural pauses at Chinese colons and line breaks only when following actual words/digits.
        t = t.replacingOccurrences(of: #"(?<!\d)[：:]\s*|[：:](?!\d)\s*"#, with: "，", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=[\u3400-\u9fffA-Za-z0-9])\n+"#, with: "，", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\n+"#, with: "", options: .regularExpression)
        // Repeated punctuation collapse.
        t = t.replacingOccurrences(of: #"[。．]{2,}"#, with: "。", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[，,]{2,}"#, with: "，", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[!！]{2,}"#, with: "！", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[?？]{2,}"#, with: "？", options: .regularExpression)
        // 6. Preserve mathematical multiplication, parenthesized exponents, unary negatives, and subtraction BEFORE stripping `*` and `()`.
        // e.g. (x+9)(x+1) -> (x+9)，×，(x+1); (-5)(-3) -> (负5)，×，(负3); 2(x+1) -> 2 × (x+1); (x+1)^2 -> (x+1)的平方
        t = t.replacingOccurrences(of: #"\)\s*\("#, with: ")，×，(", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\d)\s*\((?=[A-Za-z0-9+-])"#, with: " × (", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![A-Za-z])([A-Za-z])\s*\((?=[A-Za-z0-9+-])"#, with: "$1 × (", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\))\s*\^\s*\{?2\}?|(?<=\))²"#, with: "的平方", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\))\s*\^\s*\{?3\}?|(?<=\))³"#, with: "的三次方", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\))\s*\^\s*\{?(-?\d+)\}?"#, with: "的$1次方", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\d|[A-Za-z\)])\s*\*\s*(?=\d|[A-Za-z\(])"#, with: " × ", options: .regularExpression)
        // Math factorial: 5!, n! -> 5的阶乘, n的阶乘
        t = t.replacingOccurrences(of: #"(?<=\d|(?<![A-Za-z])[A-Za-z])!(?=\s|$|[，。！？,.;=+×÷*/\-)])"#, with: "的阶乘", options: .regularExpression)
        // Preserve algebraic subtraction FIRST: x-9, a-b, (x+1)-(x-1), 2x^2 - 3x - 1, 5 - 3
        t = t.replacingOccurrences(of: #"(?<![A-Za-z])([A-Za-z]|\))\s*-\s*(?=\d|[A-Za-z](?![A-Za-z])|\()"#, with: "$1 减 ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\d)\s+-\s+(?=\d|[A-Za-z](?![A-Za-z])|\()"#, with: " 减 ", options: .regularExpression)
        // Preserve unary minus inside parentheses or after operators/punctuation/Chinese: (-5), -x, -2x, -(x+1), = -3, × -2, 是 -5
        t = t.replacingOccurrences(of: #"(^|[\s(（,，;；=+<>/×÷±≤≥≠≈\u3400-\u9fff])\s*-\s*(?=\d|[A-Za-z](?![A-Za-z])|\()"#, with: "$1负", options: .regularExpression)
        // 7. Flatten code-style underscores and Latin-only slashes so English tokens read cleanly.
        t = t.replacingOccurrences(of: #"(?<=[A-Za-z0-9])_(?=[A-Za-z0-9])"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=[A-Za-z])/(?=[A-Za-z])"#, with: " ", options: .regularExpression)
        // 8. Strip decorative symbols, brackets, quotes, and emojis while keeping math braces/backslashes/operators.
        let decorative = CharacterSet(charactersIn: "*#~·•●○▪▫▸▶★☆✓✔✕✖↑↓「」『』【】[]《》“”‘’\"()（）")
        var filtered = String.UnicodeScalarView()
        for scalar in t.unicodeScalars {
            if (0x1F000...0x1FAFF).contains(scalar.value) || (0x2600...0x27BF).contains(scalar.value) { continue }
            if decorative.contains(scalar) {
                filtered.append(" ")
                continue
            }
            filtered.append(scalar)
        }
        t = String(filtered)
        t = t.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return t
    }

    static func hasSpeakableContent(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    static func isEnglishOnly(_ s: String) -> Bool {
        var hasLatin = false
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                return false
            case 0x0041...0x005A, 0x0061...0x007A:
                hasLatin = true
            default:
                break
            }
        }
        return hasLatin
    }

    /// Rewrites non-numeric hyphens before Chinese normalization (per MOSS-TTS-Nano's `_rewrite_hyphens_before_zh_wetext`)
    /// so `中文-中文` becomes a comma pause and `GPU-A100` / `deepseek-flash` becomes spaces instead of reading "减".
    private static func rewriteHyphensForChinese(_ s: String) -> String {
        guard s.contains("-") else { return s }
        var t = s
        let keep = "___KEEP_HYPHEN___"
        // Preserve leading negative numbers, negatives after delimiters/Chinese, and numeric ranges/dates.
        t = t.replacingOccurrences(of: #"(^\s*)-\s*(?=\d)"#, with: "$1\(keep)", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([=:+*/,(，:：；;（【\[{])\s*-\s*(?=\d)"#, with: "$1\(keep)", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([\u3400-\u9fff])\s*-\s*(?=\d)"#, with: "$1\(keep)", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d)\s*-\s*(?=\d)"#, with: "$1\(keep)", options: .regularExpression)
        // Chinese-Chinese compound hyphen -> natural pause.
        t = t.replacingOccurrences(of: #"([\u3400-\u9fff])\s*-\s*(?=[\u3400-\u9fff])"#, with: "$1，", options: .regularExpression)
        // Token-internal Latin/mixed hyphens (e.g. deepseek-flash, GPU-A100) -> space.
        t = t.replacingOccurrences(of: #"([^\s-])\s*-\s*(?=[^\s-])"#, with: "$1 ", options: .regularExpression)
        return t.replacingOccurrences(of: keep, with: "-")
    }

    /// Official MOSS-TTS-Nano spacing rules:
    /// - No spaces between CJK characters or CJK and digits;
    /// - Exactly 1 space at CJK <-> Latin boundaries so mixed Chinese/English transitions never stutter;
    /// - No spaces around Chinese punctuation.
    private static func normalizeSpacing(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: #"[ \t\r\f]+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([\u3400-\u9fff])\s+(?=[\u3400-\u9fff])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([\u3400-\u9fff])\s+(?=\d)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(\d)\s+(?=[\u3400-\u9fff])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([\u3400-\u9fff])(?=[A-Za-z])"#, with: "$1 ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([A-Za-z])(?=[\u3400-\u9fff])"#, with: "$1 ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+([，。！？；：、])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([，。！？；：、])\s+"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+([,.;!?])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts fullwidth ASCII letters/digits/punctuation (Ａ-Ｚ, ０-９, ＋, －, ＝, etc.) to standard halfwidth ASCII.
    private static func normalizeFullwidthASCII(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            if (0xFF01...0xFF5E).contains(scalar.value), let half = UnicodeScalar(scalar.value - 0xFEE0) {
                // Keep Chinese-style fullwidth comma/question/exclamation/colon/semicolon untouched
                if "，！？：；（）".unicodeScalars.contains(scalar) {
                    out.append(scalar)
                } else {
                    out.append(half)
                }
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Strict final character whitelist for neural TTS:
    /// After semantic verbalization turns all meaningful numbers/math/units into spoken words,
    /// ONLY CJK, Latin letters, digits, contraction apostrophes, spaces, and core pause punctuation may reach the TTS model.
    /// Every remaining stray symbol is removed so the 100M model can never hallucinate gibberish on unknown symbols.
    static func whitelistForSpeech(_ s: String) -> String {
        let allowedPunct = CharacterSet(charactersIn: "，。！？；、,.!? ")
        let scalars = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        for i in scalars.indices {
            let sc = scalars[i]
            let v = sc.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                || (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x0030...0x0039).contains(v)
                || allowedPunct.contains(sc) {
                out.append(sc)
            } else if sc == "'" && i > 0 && i + 1 < scalars.count
                        && ((0x0041...0x005A).contains(scalars[i - 1].value) || (0x0061...0x007A).contains(scalars[i - 1].value))
                        && ((0x0041...0x005A).contains(scalars[i + 1].value) || (0x0061...0x007A).contains(scalars[i + 1].value)) {
                out.append(sc)
            } else {
                out.append(" ")
            }
        }
        return normalizeSpacing(String(out))
    }

    /// Ensures every chunk passes the strict speech whitelist and ends with terminal punctuation
    /// so MOSS-TTS-Nano knows when to stop cleanly.
    static func finalizeChunk(_ s: String) -> String {
        var t = whitelistForSpeech(s)
        while let first = t.first, "，,、；; ".contains(first) { t.removeFirst() }
        guard !t.isEmpty, let last = t.last else { return t }
        if "。！？；，、,.!?".contains(last) { return t }
        return t + (isEnglishOnly(t) ? "." : "。")
    }

    /// Converts mathematical notation (fractions, powers, roots, Greek letters, operators) into natural spoken Mandarin.
    private static func normalizeMathChinese(_ s: String) -> String {
        var t = s
        func sub(_ pattern: String, _ f: ([String]) -> String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            var result = "", last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                result += f(groups); last = m.range.location + m.range.length
            }
            result += ns.substring(from: last); t = result
        }
        // LaTeX fractions: \frac{1}{3} -> 三分之一
        sub(#"\\d?frac\{([^{}]+)\}\{([^{}]+)\}"#) { g in
            let num = Int(g[1].trimmingCharacters(in: .whitespaces)).map(cn) ?? g[1]
            let den = Int(g[2].trimmingCharacters(in: .whitespaces)).map(cn) ?? g[2]
            return "\(den)分之\(num)"
        }
        // Square roots: \sqrt{9} or √9 -> 根号九
        sub(#"\\sqrt\{([^{}]+)\}"#) { g in "根号" + (Int(g[1].trimmingCharacters(in: .whitespaces)).map(cn) ?? g[1]) }
        sub(#"√(\d+(?:\.\d+)?|[A-Za-z])"#) { g in "根号" + (g[1].first?.isNumber == true ? number(g[1]) : g[1]) }
        // Exponents: 3^3, 3^{3}, x^2 -> 三的三次方, x的平方
        sub(#"(\d+(?:\.\d+)?|[A-Za-z])\s*\^\s*\{?(-?\d+)\}?"#) { g in
            let base = g[1].first?.isNumber == true ? number(g[1]) : g[1]
            let expStr = g[2]
            if expStr == "2" { return "\(base)的平方" }
            if expStr == "3" { return "\(base)的三次方" }
            return "\(base)的\(number(expStr))次方"
        }
        // Unicode superscripts: 3³ -> 三的三次方, x² -> x的平方
        let superscripts: [(String, String)] = [
            ("²", "的平方"), ("³", "的三次方"), ("⁴", "的四次方"), ("⁵", "的五次方"),
            ("⁶", "的六次方"), ("⁷", "的七次方"), ("⁸", "的八次方"), ("⁹", "的九次方"),
            ("¹", "的一次方"), ("⁰", "的零次方"), ("ⁿ", "的n次方")
        ]
        for (sym, spoken) in superscripts {
            sub("(\\d+(?:\\.\\d+)?|[A-Za-z])" + NSRegularExpression.escapedPattern(for: sym)) { g in
                let base = g[1].first?.isNumber == true ? number(g[1]) : g[1]
                return base + spoken
            }
        }
        // Plain fractions like 1/3 (dates like 2026年10/30 are already handled before this).
        sub(#"(?<!\d)(\d{1,3})/(\d{1,3})(?!\d)"#) { g in
            guard let num = Int(g[1]), let den = Int(g[2]), den > 0 else { return g[0] }
            return "\(cn(den))分之\(cn(num))"
        }
        // Subtraction between numbers/variables: 5 - 3 -> 五减三 (ranges like 3-5次 are handled when no spaces or followed by unit)
        sub(#"(\d+(?:\.\d+)?)\s+-\s+(\d+(?:\.\d+)?)"#) { g in "\(number(g[1]))减\(number(g[2]))" }
        // Cube/fourth roots: ∛8 -> 三次根号八, ∜16 -> 四次根号十六
        sub(#"∛(\d+(?:\.\d+)?|[A-Za-z])"#) { g in "三次根号" + (g[1].first?.isNumber == true ? number(g[1]) : g[1]) }
        sub(#"∜(\d+(?:\.\d+)?|[A-Za-z])"#) { g in "四次根号" + (g[1].first?.isNumber == true ? number(g[1]) : g[1]) }
        // Algebraic division like a / b, x / 2 -> a 除以 b, x 除以二
        sub(#"(?<![A-Za-z])([A-Za-z])\s*/\s*(\d+(?:\.\d+)?|[A-Za-z](?![A-Za-z]))"#) { g in
            "\(g[1])除以" + (g[2].first?.isNumber == true ? number(g[2]) : g[2])
        }
        // Operators, functions, logic, sets, geometry & Greek letters
        let replacements: [(String, String)] = [
            ("\\times", "乘"), ("\\div", "除以"), ("\\cdot", "乘"), ("\\pm", "正负"), ("\\mp", "负正"),
            ("\\neq", "不等于"), ("\\ne", "不等于"), ("\\approx", "约等于"), ("\\equiv", "恒等于"),
            ("\\leq", "小于等于"), ("\\geq", "大于等于"), ("\\le", "小于等于"), ("\\ge", "大于等于"),
            ("\\sin", "正弦"), ("\\cos", "余弦"), ("\\tan", "正切"), ("\\log", "对数"), ("\\ln", "自然对数"), ("\\lim", "极限"),
            ("\\forall", "对任意"), ("\\exists", "存在"), ("\\because", "因为"), ("\\therefore", "所以"),
            ("\\in", "属于"), ("\\notin", "不属于"), ("\\subseteq", "包含于"), ("\\subset", "真包含于"),
            ("\\cup", "并"), ("\\cap", "交"), ("\\emptyset", "空集"),
            ("\\angle", "角"), ("\\triangle", "三角形"), ("\\perp", "垂直于"), ("\\parallel", "平行于"),
            ("\\alpha", "阿尔法"), ("\\beta", "贝塔"), ("\\gamma", "伽马"), ("\\Gamma", "伽马"),
            ("\\delta", "德尔塔"), ("\\Delta", "德尔塔"), ("\\epsilon", "艾普西隆"), ("\\varepsilon", "艾普西隆"),
            ("\\zeta", "泽塔"), ("\\eta", "伊塔"), ("\\theta", "西塔"), ("\\Theta", "西塔"),
            ("\\kappa", "卡帕"), ("\\lambda", "拉姆达"), ("\\Lambda", "拉姆达"), ("\\mu", "缪"),
            ("\\nu", "纽"), ("\\xi", "克西"), ("\\pi", "派"), ("\\Pi", "派"), ("\\rho", "罗"),
            ("\\sigma", "西格玛"), ("\\Sigma", "西格玛"), ("\\tau", "陶"), ("\\phi", "斐"), ("\\Phi", "斐"),
            ("\\chi", "凯"), ("\\psi", "普西"), ("\\Psi", "普西"), ("\\omega", "欧米伽"), ("\\Omega", "欧米伽"),
            ("\\infty", "无穷大"), ("\\sum", "求和"), ("\\prod", "连乘"), ("\\int", "积分"), ("\\partial", "偏导"), ("\\nabla", "梯度"),
            ("<=", "小于等于"), (">=", "大于等于"), ("!=", "不等于"), ("==", "等于"),
            ("×", "乘"), ("⋅", "乘"), ("∗", "乘"), ("÷", "除以"), ("±", "正负"), ("∓", "负正"),
            ("≠", "不等于"), ("≈", "约等于"), ("≃", "约等于"), ("≡", "恒等于"), ("∝", "正比于"),
            ("≤", "小于等于"), ("≥", "大于等于"), ("≦", "小于等于"), ("≧", "大于等于"), ("≪", "远小于"), ("≫", "远大于"),
            ("=", "等于"), ("+", "加"), ("<", "小于"), (">", "大于"),
            ("∞", "无穷大"), ("∑", "求和"), ("∏", "连乘"), ("∫", "积分"), ("∂", "偏导"), ("∇", "梯度"),
            ("∵", "因为"), ("∴", "所以"), ("∀", "对任意"), ("∃", "存在"), ("¬", "非"), ("∧", "且"), ("∨", "或"),
            ("∠", "角"), ("△", "三角形"), ("⊥", "垂直于"), ("∥", "平行于"), ("≅", "全等于"), ("∼", "相似于"),
            ("∈", "属于"), ("∉", "不属于"), ("⊆", "包含于"), ("⊂", "真包含于"), ("⊇", "包含"), ("⊃", "真包含"),
            ("∪", "并"), ("∩", "交"), ("∅", "空集"), ("‰", "千分之"), ("&", "和"),
            ("α", "阿尔法"), ("β", "贝塔"), ("γ", "伽马"), ("Γ", "伽马"), ("δ", "德尔塔"), ("Δ", "德尔塔"),
            ("ε", "艾普西隆"), ("ζ", "泽塔"), ("η", "伊塔"), ("θ", "西塔"), ("Θ", "西塔"),
            ("κ", "卡帕"), ("λ", "拉姆达"), ("Λ", "拉姆达"), ("μ", "缪"), ("ν", "纽"), ("ξ", "克西"),
            ("π", "派"), ("Π", "派"), ("ρ", "罗"), ("σ", "西格玛"), ("Σ", "西格玛"), ("τ", "陶"),
            ("φ", "斐"), ("Φ", "斐"), ("χ", "凯"), ("ψ", "普西"), ("Ψ", "普西"), ("ω", "欧米伽"), ("Ω", "欧米伽")
        ]
        for (a, b) in replacements { t = t.replacingOccurrences(of: a, with: b) }
        t = t.replacingOccurrences(of: #"\\[A-Za-z]+"#, with: "", options: .regularExpression)
        for leftover in ["{", "}", "\\", "^"] { t = t.replacingOccurrences(of: leftover, with: "") }
        return t
    }

    /// Converts mathematical notation into natural spoken English for pure-English chunks.
    private static func normalizeMathEnglish(_ s: String) -> String {
        var t = s
        func sub(_ pattern: String, _ f: ([String]) -> String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            var result = "", last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                result += f(groups); last = m.range.location + m.range.length
            }
            result += ns.substring(from: last); t = result
        }
        sub(#"\\d?frac\{([^{}]+)\}\{([^{}]+)\}"#) { g in "\(g[1]) over \(g[2])" }
        sub(#"\\sqrt\{([^{}]+)\}"#) { g in "square root of \(g[1])" }
        sub(#"√(\d+(?:\.\d+)?|[A-Za-z])"#) { g in "square root of \(g[1])" }
        sub(#"(\d+(?:\.\d+)?|[A-Za-z])\s*\^\s*\{?(-?\d+)\}?"#) { g in
            if g[2] == "2" { return "\(g[1]) squared" }
            if g[2] == "3" { return "\(g[1]) cubed" }
            return "\(g[1]) to the power of \(g[2])"
        }
        let superscripts: [(String, String)] = [
            ("²", " squared"), ("³", " cubed"), ("⁴", " to the fourth power"),
            ("⁵", " to the fifth power"), ("¹", " to the first power"), ("⁰", " to the zero power")
        ]
        for (sym, spoken) in superscripts {
            sub("(\\d+(?:\\.\\d+)?|[A-Za-z])" + NSRegularExpression.escapedPattern(for: sym)) { g in g[1] + spoken }
        }
        sub(#"(?<!\d)(\d{1,3})/(\d{1,3})(?!\d)"#) { g in
            switch (g[1], g[2]) {
            case ("1", "2"): "one half"
            case ("1", "3"): "one third"
            case ("2", "3"): "two thirds"
            case ("1", "4"): "one quarter"
            case ("3", "4"): "three quarters"
            default: "\(g[1]) over \(g[2])"
            }
        }
        sub(#"(\d+(?:\.\d+)?)\s*%"#) { g in "\(g[1]) percent" }
        let replacements: [(String, String)] = [
            ("\\times", " times "), ("\\div", " divided by "), ("\\cdot", " times "), ("\\pm", " plus or minus "),
            ("\\neq", " not equal to "), ("\\approx", " approximately "), ("\\leq", " less than or equal to "), ("\\geq", " greater than or equal to "),
            ("\\pi", " pi "), ("\\infty", " infinity "), ("&", " and "),
            ("<=", " less than or equal to "), (">=", " greater than or equal to "), ("!=", " not equal to "),
            ("×", " times "), ("÷", " divided by "), ("±", " plus or minus "), ("≠", " not equal to "), ("≈", " approximately "),
            ("≤", " less than or equal to "), ("≥", " greater than or equal to "), ("=", " equals "), ("+", " plus "),
            ("<", " less than "), (">", " greater than "), ("π", " pi "), ("∞", " infinity ")
        ]
        for (a, b) in replacements { t = t.replacingOccurrences(of: a, with: b) }
        t = t.replacingOccurrences(of: #"\\[A-Za-z]+"#, with: "", options: .regularExpression)
        for leftover in ["{", "}", "\\", "^"] { t = t.replacingOccurrences(of: leftover, with: "") }
        return t
    }

    /// Normalizes numbers, dates, currencies, units, math expressions, hyphens, and CJK-Latin spacing for both Chinese and English.
    public static func normalize(_ s: String) -> String {
        let halfwidth = normalizeFullwidthASCII(s)
        if isEnglishOnly(halfwidth) {
            return whitelistForSpeech(normalizeMathEnglish(halfwidth))
        }
        var t = rewriteHyphensForChinese(halfwidth)
        func sub(_ pattern: String, _ f: ([String]) -> String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            var result = "", last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                result += f(groups); last = m.range.location + m.range.length
            }
            result += ns.substring(from: last); t = result
        }
        // Comma-grouped numbers like 1,048,576 -> 1048576
        sub(#"(?<!\d)(\d{1,3}(?:,\d{3})+)(?!\d)"#) { g in g[1].replacingOccurrences(of: ",", with: "") }
        // Currencies: ¥50, $10, €20
        sub(#"[¥￥]\s*(\d+(?:\.\d+)?)"#) { g in number(g[1]) + "元" }
        sub(#"\$\s*(\d+(?:\.\d+)?)"#) { g in number(g[1]) + "美元" }
        sub(#"€\s*(\d+(?:\.\d+)?)"#) { g in number(g[1]) + "欧元" }
        // ISO dates: 2026-11-28 -> 二零二六年十一月二十八日
        sub(#"(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"#) { g in
            g[1].map { digit($0) }.joined() + "年\(cn(Int(g[2])!))月\(cn(Int(g[3])!))日"
        }
        sub(#"(\d{1,2})[:：](\d{2})"#) { g in "\(cn(Int(g[1])!))点" + (Int(g[2])! == 0 ? "" : (g[2].hasPrefix("0") ? "零" : "") + "\(cn(Int(g[2])!))分") }
        sub(#"(\d{4})年(\d{1,2})/(\d{1,2})(?!\d)"#) { g in g[1].map { digit($0) }.joined() + "年\(cn(Int(g[2])!))月\(cn(Int(g[3])!))日" }
        sub(#"(\d{4})年"#) { g in g[1].map { digit($0) }.joined() + "年" }                                      // 2026年 → 二零二六年
        t = normalizeMathChinese(t)
        // Convert numeric ranges (including 2–14°C) BEFORE single-number unit patterns so 2–14°C reads "二到十四摄氏度".
        sub(#"(-?\d+(?:\.\d+)?)\s*[-–—~～到至]\s*(-?\d+(?:\.\d+)?)\s*(°C|℃)"#) { g in number(g[1]) + "到" + number(g[2]) + "摄氏度" }
        sub(#"(-?\d+(?:\.\d+)?)\s*[-–—~～到至]\s*(-?\d+(?:\.\d+)?)\s*(°F|℉)"#) { g in number(g[1]) + "到" + number(g[2]) + "华氏度" }
        sub(#"(-?\d+(?:\.\d+)?)\s*[-–—~～到至]\s*(-?\d+(?:\.\d+)?)\s*[%％]"#) { g in "百分之" + number(g[1]) + "到" + number(g[2]) }
        sub(#"(\d+(?:\.\d+)?)\s*[-–—~～到至]\s*(\d+(?:\.\d+)?)"#) { g in number(g[1]) + "到" + number(g[2]) }
        sub(#"(-?\d+(?:\.\d+)?)\s*[%％]"#) { g in "百分之" + number(g[1]) }
        sub(#"(-?\d+(?:\.\d+)?)\s*(°C|℃)"#) { g in number(g[1]) + "摄氏度" }
        sub(#"(-?\d+(?:\.\d+)?)\s*(°F|℉)"#) { g in number(g[1]) + "华氏度" }
        sub(#"(-?\d+(?:\.\d+)?)\s*°"#) { g in number(g[1]) + "度" }
        let units = ["km": "公里", "kg": "公斤", "cm": "厘米", "mm": "毫米", "ml": "毫升", "mg": "毫克", "kcal": "千卡", "bpm": "次每分钟", "g": "克", "m": "米"]
        sub(#"(\d+(?:\.\d+)?)\s*(kcal|bpm|km|kg|cm|mm|ml|mg|g|m)\b"#) { g in number(g[1]) + (units[g[2].lowercased()] ?? g[2]) }
        sub(#"(?<![\d.])(-?\d+\.\d+)(?![\d.])"#) { g in number(g[1]) }                                          // -3.5 → 负三点五
        sub(#"(?<!\d)(1\d{10})(?!\d)"#) { g in g[1].map { $0 == "1" ? "幺" : digit($0) }.joined() }                // phone numbers
        // Algebraic coefficients like 10x, 2a -> 十 x, 二 a
        sub(#"(?<![\dA-Za-z.])(\d{1,4})(?=[A-Za-z](?![A-Za-z]))"#) { g in number(g[1]) + " " }
        // Negative standalone integers: -5 -> 负五
        sub(#"(?<![\dA-Za-z])-(\d{1,8})(?!\d)"#) { g in "负" + number(g[1]) }
        // Positive standalone integers in Chinese context (e.g. "30 秒" -> "三十秒", "第 3 步" -> "第三步")
        sub(#"(?<![\dA-Za-z.])(\d{1,8})(?![\dA-Za-z.])"#) { g in number(g[1]) }
        return whitelistForSpeech(t)
    }

    static func digit(_ c: Character) -> String { ["0": "零", "1": "一", "2": "二", "3": "三", "4": "四", "5": "五", "6": "六", "7": "七", "8": "八", "9": "九"][c] ?? String(c) }

    static func number(_ s: String) -> String {
        var t = s, sign = ""
        if t.hasPrefix("-") { sign = "负"; t.removeFirst() }
        let parts = t.split(separator: ".", maxSplits: 1)
        guard let whole = Int(parts[0]) else { return s }
        var out = sign + cn(whole)
        if parts.count == 2 { out += "点" + parts[1].map { digit($0) }.joined() }
        return out
    }

    /// Integer → Chinese numerals (0 … 99,999,999), with 两 handled by the synthesizer's own reading.
    public static func cn(_ n: Int) -> String {
        if n == 0 { return "零" }
        if n >= 100_000_000 { return String(n) }
        if n >= 10_000 {
            let high = n / 10_000, low = n % 10_000
            return cn(high) + "万" + (low == 0 ? "" : (low < 1000 ? "零" : "") + cn(low))
        }
        let units = ["", "十", "百", "千"]
        var digits = String(n).map { digit($0) }, out = "", zero = false
        let count = digits.count
        for (i, d) in digits.enumerated() {
            let pos = count - 1 - i
            if d == "零" { zero = true; continue }
            if zero { out += "零"; zero = false }
            out += d + units[pos]
        }
        if out.hasPrefix("一十") { out.removeFirst() }      // 十二, not 一十二
        digits.removeAll()
        return out
    }
}

/// Requested delivery style. A provider exposes only the styles it can actually render (`SpeechCapabilities`).
public enum SpeechStyle: String, Codable, CaseIterable, Sendable {
    case neutral, warm, calm, cheerful, empathetic, curious, serious
    public var label: String {
        switch self { case .neutral: "自然"; case .warm: "温暖"; case .calm: "平静"; case .cheerful: "轻快"; case .empathetic: "体贴"; case .curious: "好奇"; case .serious: "认真" }
    }
    /// Resolution order: explicit user choice wins; health/consequential content is spoken neutrally for clarity;
    /// otherwise the reply's delivery intent, falling back to neutral when the provider cannot render it.
    public static func resolve(userChoice: SpeechStyle?, intent: VoiceEmotion, consequential: Bool, supported: Set<SpeechStyle>) -> SpeechStyle {
        if let userChoice, supported.contains(userChoice) { return userChoice }
        if consequential { return .neutral }
        let wanted: SpeechStyle = switch intent {
        case .neutral: .neutral; case .happy: .cheerful; case .calm: .calm; case .sad: .empathetic; case .curious: .curious; case .serious: .serious
        }
        return supported.contains(wanted) ? wanted : .neutral
    }
}

/// A voice the user may later create from their own recordings. Creation requires the voice owner's explicit, recorded
/// consent; no profile can be made from arbitrary imported audio. Voice cloning itself is NOT shipped yet (no model has been
/// verified on iPhone); this is the storage/consent contract it will use.
public struct VoiceProfile: Codable, Sendable, Equatable, Identifiable {
    public enum Processing: String, Codable, Sendable { case onDevice, cloud }
    public var id: UUID
    public var displayName: String
    public var processing: Processing
    public var consent: VoiceConsent
    public var createdAt: Date
    /// Relative paths of reference recordings inside the app's protected container (never synced, deleted with the profile).
    public var referenceRecordings: [String]
}

public struct VoiceConsent: Codable, Sendable, Equatable {
    /// The statement the owner read aloud, e.g. 「我同意 iTalk 用我的声音为我自己生成语音。」
    public var statement: String
    /// ASR transcript of the owner's recorded statement; must match `statement` (see `isValid`).
    public var spokenTranscript: String
    public var ownerConfirmedSelf: Bool
    public var cloudDisclosureAccepted: Bool
    public var recordedAt: Date

    public static let requiredStatement = "我同意 iTalk 用我的声音为我自己生成语音"

    /// Live recording of the statement by the owner, the self-confirmation, and (for cloud processing) the transmission disclosure.
    public func isValid(for processing: VoiceProfile.Processing) -> Bool {
        let norm: (String) -> String = { $0.filter { !$0.isPunctuation && !$0.isWhitespace } }
        return ownerConfirmedSelf && norm(spokenTranscript).contains(norm(statement)) && norm(statement) == norm(Self.requiredStatement)
            && (processing == .onDevice || cloudDisclosureAccepted)
    }
}

/// Releases stable spoken chunks from a growing (streamed) answer. Text is only released once a sentence boundary has been
/// generated after it, so nothing still being written is spoken. The first chunk may be cut at a comma to start audio early;
/// very short sentences are merged so playback has no choppy gaps.
public struct StreamingSpeechSplitter: Sendable {
    /// The first phrase is released at its first comma once it has this many characters (time-to-first-audio).
    public var firstChunkMinCharacters = 4
    /// …or, with no punctuation yet, cut at this length so the voice never waits for a long first sentence.
    public var firstChunkMaxCharacters = 20
    /// Later chunks coalesce longer spans (amortizing MOSS reference-audio prefill across full sentences).
    public var laterCommaSplit = 65
    public var mergeBelow = 24
    private var consumed = 0            // characters of the cleaned text already released
    private var released = 0
    private let realtime: Bool
    private let continuous: Bool
    public init(realtime: Bool = false, continuous: Bool = false) {
        self.realtime = realtime
        self.continuous = continuous
        if realtime {
            // Keep the normal phrase threshold for later punctuation. The
            // first stable fragment can already start synthesis during prefill.
            firstChunkMinCharacters = 8
            firstChunkMaxCharacters = 12
            laterCommaSplit = 14
            mergeBelow = 8
        }
    }

    /// Release the first actual speakable fragment immediately. A token may
    /// still be part of a Latin word, number, URL or markup: don't pronounce
    /// such an unfinished fragment. Chinese does not need word-space boundaries.
    private static func openingEnd(_ chars: [Character], from start: Int) -> Int? {
        guard start < chars.count else { return nil }
        var letters = 0, hasCJK = false, safeEnd: Int?
        for i in start..<chars.count {
            let c = chars[i]
            if c.isNumber || "`#*_~[]{}<>/$\\|".contains(c) { break }
            if c.isLetter {
                letters += 1
                if !c.isASCII { hasCJK = true; if letters >= 2 { safeEnd = i + 1 } }
            } else if c.isWhitespace || "，。！？；、,.!?;".contains(c) {
                if letters >= 2 { safeEnd = i + 1 }
                if safeEnd != nil && !c.isWhitespace { break }
            } else { break }
            if i - start >= 11, safeEnd != nil { break }
        }
        // Latin words are committed only after a boundary; never split a
        // partially streamed English word. CJK may start on the first fragment.
        if !hasCJK, let end = safeEnd, end == chars.count, chars[end - 1].isLetter { return nil }
        return safeEnd
    }

    /// Feed the cumulative answer so far; returns newly stable chunks (already stripped/normalized for speech).
    public mutating func update(_ cumulative: String) -> [String] { take(from: cumulative, final: false).map(\.text) }
    /// The answer is complete: returns everything not yet released.
    public mutating func finish(_ full: String) -> [String] { take(from: full, final: true).map(\.text) }

    /// A chunk released for speech and where its source begins in the cumulative text that was fed.
    public struct Chunk: Sendable, Equatable {
        public var text: String
        /// Characters of the cumulative text before the source of this chunk (the unit `TextSanitizer.plain` output is counted in).
        public var sourceStart: Int
        public init(text: String, sourceStart: Int) { self.text = text; self.sourceStart = sourceStart }
    }
    /// Same as `update`, with each chunk's start offset (used to follow the spoken position through the answer's segments).
    public mutating func updateChunks(_ cumulative: String) -> [Chunk] { take(from: cumulative, final: false) }
    public mutating func finishChunks(_ full: String) -> [Chunk] { take(from: full, final: true) }

    /// The text being fed starts over (a new model step after a tool step restarts its cumulative text at zero). Releases whatever
    /// `previous` still held back, then counts from the first character again; without this the new text would be skipped up to the
    /// old offset, or not spoken at all while it is shorter than that.
    public mutating func restart(flushing previous: String) -> [Chunk] {
        let rest = take(from: previous, final: true)
        consumed = 0; released = 0
        return rest
    }

    private static func maskFencedBlocks(_ text: String) -> [Character] {
        var chars = Array(text)
        var i = 0
        while i + 2 < chars.count {
            let marker = chars[i]
            if (marker == "`" || marker == "~"), chars[i + 1] == marker, chars[i + 2] == marker {
                let start = i
                i += 3
                var closed = false
                while i + 2 < chars.count {
                    if chars[i] == marker, chars[i + 1] == marker, chars[i + 2] == marker {
                        i += 3
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed { i = chars.count }
                // Keep the original offsets for companion cues, but mark the
                // fenced range as non-speech instead of a huge string of spaces.
                for j in start..<min(i, chars.count) { chars[j] = "\u{0}" }
            } else {
                i += 1
            }
        }
        return chars
    }

    // IT-1225-PROSODY (CallStream.swift). Normalize once, before the legacy opening shortcut
    // inserts a comma, and never pass quoted speech or colons through a second splitter.
    private mutating func takeContinuous(_ chars: [Character], final: Bool) -> [Chunk] {
        var chunks = [Chunk]()
        while consumed < chars.count,
              let end = ExpressivePlayout.boundary(in: chars[consumed...], final: final) {
            let start = consumed
            consumed = end
            let raw = String(chars[start..<end]).replacingOccurrences(of: "\u{0}", with: " ")
            let speech = SpokenText.finalizeChunk(SpokenText.normalize(SpokenText.strip(raw)))
            if SpokenText.hasSpeakableContent(speech) {
                chunks.append(Chunk(text: speech, sourceStart: start))
            }
        }
        return chunks
    }

    private mutating func take(from text: String, final: Bool) -> [Chunk] {
        let chars = Self.maskFencedBlocks(text)
        guard consumed <= chars.count else { return [] }
        if continuous { return takeContinuous(chars, final: final) }
        var out: [(piece: String, start: Int)] = []
        var start = consumed, i = consumed
        if realtime, released == 0, !final,
           let end = Self.openingEnd(chars, from: start), end - start >= 3 {
            // IT-1222: openingEnd waits for a Latin boundary, skips numeric
            // fragments and stops before markup. Preserve cumulative offsets.
            var opening = String(chars[start..<end])
            // A fragment is not a completed sentence. Give the synthesizer a
            // continuation contour rather than forcing a full stop.
            let trimmed = opening.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = trimmed.last, last.isLetter {
                opening = trimmed + (last.isASCII ? "," : "，")
            }
            out.append((opening, start))
            start = end; i = end
        }
        while i < chars.count {
            let c = chars[i]
            if c == "\u{0}" {
                // Flush any real prose preceding the fence, then advance over
                // its entire body. Repeated cumulative updates can end inside
                // the fence; its original offsets remain valid on the next feed.
                if start < i {
                    let piece = String(chars[start..<i])
                    if SpokenText.hasSpeakableContent(piece) { out.append((piece, start)) }
                }
                repeat { i += 1 } while i < chars.count && chars[i] == "\u{0}"
                start = i
                continue
            }
            let englishPeriod = c == "."
                && !(i > start && chars[i - 1].isNumber && i + 1 < chars.count && chars[i + 1].isNumber)
                && !(realtime && !final && i > start && chars[i - 1].isNumber && i + 1 == chars.count)
                && (i + 1 == chars.count || chars[i + 1].isWhitespace || chars[i + 1] == "\n")
            let hardStop = "。！？；!?;\n".contains(c) || englishPeriod
            let first = released == 0 && out.isEmpty
            // Never split a chunk on 顿号 (、) so lists like "时间线、日程、健康" stay intact.
            let numericColon = "：:".contains(c) && i > start && chars[i - 1].isNumber
            let numericComma = realtime && c == "," && i > start && chars[i - 1].isNumber
                && (i + 1 == chars.count || chars[i + 1].isNumber)
            let comma = "，,：:".contains(c) && !numericColon && !numericComma
            let currentLen = i - start + 1
            let softStop = comma && currentLen >= (first ? firstChunkMinCharacters : laterCommaSplit)
            let lengthCap = first && !final && currentLen >= firstChunkMaxCharacters && (!realtime || c.isWhitespace || comma || (c.isLetter && !c.isASCII))
            let isEnglishSlice = !realtime && currentLen >= 90 && SpokenText.isEnglishOnly(String(chars[start...i]))
            let realtimeBoundary = c.isWhitespace || comma || (c.isLetter && !c.isASCII)
            let maxCap = (!first && currentLen >= (realtime ? 22 : (isEnglishSlice ? 200 : 95)))
                && (realtime ? realtimeBoundary : (!isEnglishSlice || c.isWhitespace || comma))
            if hardStop || softStop || lengthCap || maxCap {
                var piece = String(chars[start...i])
                if SpokenText.strip(piece).trimmingCharacters(in: .whitespacesAndNewlines).count < (first ? firstChunkMinCharacters : mergeBelow), i + 1 < chars.count || !final {
                    i += 1; continue                                   // too short: merge with what follows
                }
                if realtime && maxCap && !hardStop && !softStop,
                   let last = piece.trimmingCharacters(in: .whitespacesAndNewlines).last, last.isLetter {
                    piece = piece.trimmingCharacters(in: .whitespacesAndNewlines) + (last.isASCII ? "," : "，")
                }
                out.append((piece, start)); start = i + 1
            }
            i += 1
        }
        if final, start < chars.count { out.append((String(chars[start...]), start)); start = chars.count }
        consumed = start
        let spoken = out.compactMap { item -> Chunk? in
            let spokenText = SpokenText.finalizeChunk(SpokenText.normalize(SpokenText.strip(item.piece)))
            return SpokenText.hasSpeakableContent(spokenText) ? Chunk(text: spokenText, sourceStart: item.start) : nil
        }
        released += spoken.count
        return spoken
    }
}
