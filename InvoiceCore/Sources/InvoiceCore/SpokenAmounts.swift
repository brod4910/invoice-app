import Foundation

/// Convert common US whole-dollar phrases before checking the model's numbers.
/// Keep the original transcript intact for display and evidence checks.
enum SpokenAmounts {
    private static let small = ["zero","one","two","three","four","five","six","seven","eight","nine",
                                "ten","eleven","twelve","thirteen","fourteen","fifteen","sixteen",
                                "seventeen","eighteen","nineteen"]
    private static let tens = ["twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"]
    private static let words = try! NSRegularExpression(
        pattern: #"\b(?:"# + (small + tens + ["hundred", "thousand"]).joined(separator: "|") + #")\b"#)

    static func normalized(_ text: String) -> String {
        let source = text.lowercased().replacingOccurrences(of: #"\ba hundred\b"#, with: "one hundred", options: .regularExpression) as NSString
        let matches = words.matches(in: source as String, range: NSRange(location: 0, length: source.length))
        var output = "", cursor = 0, i = 0
        while i < matches.count {
            let start = matches[i].range.location
            output += source.substring(with: NSRange(location: cursor, length: start - cursor))
            func next() -> String? {
                guard i < matches.count else { return nil }
                if matches[i].range.location != start {
                    let gap = source.substring(with: NSRange(location: cursor, length: matches[i].range.location - cursor))
                    guard gap == " " || gap == "-" || gap == " and " && source.substring(with: matches[i - 1].range) == "hundred" else { return nil }
                }
                return source.substring(with: matches[i].range)
            }
            func advance() { cursor = NSMaxRange(matches[i].range); i += 1 }
            func pair() -> Int? {
                guard let word = next() else { return nil }
                if let n = small.firstIndex(of: word) { advance(); return n }
                guard let t = tens.firstIndex(of: word) else { return nil }
                advance()
                var n = (t + 2) * 10
                if let one = next(), let v = small.firstIndex(of: one), (1...9).contains(v) {
                    advance()
                    n += v
                }
                return n
            }
            guard var n = pair() else {
                output += source.substring(with: matches[i].range)
                advance()
                continue
            }
            if next() == "thousand" {
                advance()
                n *= 1000
                n += pair() ?? 0
            }
            if next() == "hundred" {
                advance()
                let thousands = n / 1000 * 1000
                n = thousands + (n - thousands) * 100 + (pair() ?? 0)
            } else if (1...9).contains(n), let word = next(), tens.contains(word), let rest = pair() {
                // Tradespeople routinely say "two fifty" for $250.
                n = n * 100 + rest
            }
            output += String(n)
        }
        return output + source.substring(from: cursor)
    }

    /// Do not accept a number merely because it occurs elsewhere, such as a unit,
    /// count, address or a usual rate that the speaker explicitly discounted.
    static func priceText(_ text: String) -> String {
        var s = normalized(text)
        for pattern in [
            #"\b(?:normally|usually|regular price|usual price)\b[^,.;]*?(?=\bbut\b|[,;])"#,
            #"\b(?:apt|apartment|unit|suite|address|invoice)\b[. :#-]*(?:is )?\d+\w*"#,
            #"#\s*\d+\w*"#,
            #"\b\d+(?:\.\d+)?\s+(?:hours?|hrs?|bedrooms?|doors?|windows?|units?|feet|boards?|coats?|days?|cents?)\b"#,
            #"\b\d+\s+(?:[a-z0-9]+\s+){1,4}(?:st|street|ave|avenue|rd|road|drive|dr|way|lane|ln|blvd|boulevard|place|pl|court|ct)\b"#,
            #"\b\d{3}[-. ]\d{3}[-. ]\d{4}\b"#,
            #"\b\d{1,2}/\d{1,2}/\d{2,4}\b"#
        ] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return s
    }

    struct Evidence {
        let transcript: String
        let prices: Set<Decimal>
        let quantities: Set<Decimal>
        let pricing: String

        init(_ transcript: String) {
            self.transcript = transcript.lowercased()
            pricing = priceText(transcript)
            prices = ExtractionGrounding.spokenNumbers(pricing)
            quantities = ExtractionGrounding.spokenNumbers(normalized(transcript))
        }

        func supports(_ cents: Int, quote: String?) -> Bool {
            let amount = Decimal(cents) / 100
            guard cents >= 0, prices.contains(amount) else { return false }
            guard let quote else { return true } // Earlier proxies omit this field.
            let phrase = quote.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, transcript.contains(phrase) else { return false }
            let quotedPrices = ExtractionGrounding.spokenNumbers(priceText(phrase))
            return quotedPrices.contains(amount)
        }
    }
}
