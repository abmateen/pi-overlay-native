import AppKit
import AVFoundation
import Darwin
import Foundation
import QuartzCore
import Speech
import UniformTypeIdentifiers
import WebKit

// ---------------------------------------------------------------------------
// TIOCSTI injection
// ---------------------------------------------------------------------------

let TIOCSTI: UInt = 0x80017472 // macOS: _IOW('t', 114, char)

func debugLog(_ message: String) {
    let line = "[\(Date())] \(message)\n"
    // O_APPEND: two processes logging at once (an overlay plus a scripted test run)
    // used to seek to the same offset and overwrite each other's lines.
    let fd = open("/tmp/pi-overlay-native.log", O_WRONLY | O_CREAT | O_APPEND, 0o644)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let bytes = Array(line.utf8)
    _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
}
// Ignore job-control signals so a background overlay doesn't get suspended
// when it writes to the terminal.
signal(SIGTTOU, SIG_IGN)
signal(SIGTTIN, SIG_IGN)
signal(SIGPIPE, SIG_IGN)

/// Canonical filesystem paths, matching Node's `realpathSync`, which is what pi uses
/// to key its trust store and session directories.
///
/// Foundation's `resolvingSymlinksInPath()` is *not* enough: it leaves the
/// `/tmp` → `/private/tmp` and `/var` → `/private/var` symlinks alone, so a project
/// under `/tmp` would be keyed differently from the same project as pi sees it.
enum PiPaths {
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

// ---------------------------------------------------------------------------
// Feature flags
// ---------------------------------------------------------------------------

/// Build-time switch for the Lark / IM profile features.
///
/// Release builds pass `-D IM_DISABLED` (the Makefile does it for `universal`,
/// `stage` and `package`; `make IM=1 universal` keeps them), which removes the IM
/// entry points from the UI and stops the event stream from ever starting. The
/// profiles.conf IM keys are still parsed and written, so an IM profile opened in a
/// build without the flag just behaves like an ordinary workspace profile instead of
/// losing its configuration.
///
/// `PI_OVERLAY_IM=0` turns the features off at runtime in a build that has them, for
/// testing without a rebuild.
enum FeatureFlags {
    static let im: Bool = {
        #if IM_DISABLED
        return false
        #else
        if let raw = ProcessInfo.processInfo.environment["PI_OVERLAY_IM"]?.lowercased(),
           raw == "0" || raw == "off" || raw == "false" {
            return false
        }
        return true
        #endif
    }()
}

// ---------------------------------------------------------------------------
// Theme
// ---------------------------------------------------------------------------

/// Single source of truth for the overlay's look. The palette follows the
/// light card design: white rounded card, lavender-free neutral surfaces,
/// white input card, purple accent.
enum Theme {
    static let card = NSColor(calibratedWhite: 1.0, alpha: 1)
    static let tabStrip = NSColor(calibratedWhite: 1.0, alpha: 1)
    static let text = NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1)
    static let textSecondary = NSColor(calibratedRed: 0.42, green: 0.42, blue: 0.48, alpha: 1)
    static let textTertiary = NSColor(calibratedWhite: 0.62, alpha: 1)
    static let border = NSColor(calibratedRed: 0.90, green: 0.90, blue: 0.93, alpha: 1)
    static let borderStrong = NSColor(calibratedRed: 0.82, green: 0.82, blue: 0.86, alpha: 1)
    static let field = NSColor(calibratedWhite: 1.0, alpha: 1)
    static let fieldAlt = NSColor(calibratedRed: 0.955, green: 0.955, blue: 0.972, alpha: 1)
    static let fieldHover = NSColor(calibratedRed: 0.94, green: 0.94, blue: 0.96, alpha: 1)

    static let accent = NSColor(calibratedRed: 0.49, green: 0.36, blue: 1.0, alpha: 1)   // #7C5CFF
    static let accentSoft = NSColor(calibratedRed: 0.92, green: 0.89, blue: 1.0, alpha: 1)
    static let accentText = NSColor.white

    static let ok = NSColor(calibratedRed: 0.16, green: 0.60, blue: 0.35, alpha: 1)
    static let okFill = NSColor(calibratedRed: 0.87, green: 0.95, blue: 0.89, alpha: 1)
    static let warn = NSColor(calibratedRed: 0.93, green: 0.57, blue: 0.10, alpha: 1)
    static let warnFill = NSColor(calibratedRed: 0.99, green: 0.95, blue: 0.87, alpha: 1)
    static let bad = NSColor(calibratedRed: 0.85, green: 0.22, blue: 0.24, alpha: 1)
    static let badFill = NSColor(calibratedRed: 0.99, green: 0.90, blue: 0.90, alpha: 1)

    static let input = NSColor(calibratedRed: 0.050, green: 0.050, blue: 0.062, alpha: 1)
    static let inputRaised = NSColor(calibratedRed: 0.115, green: 0.115, blue: 0.135, alpha: 1)
    static let inputBorder = NSColor(calibratedRed: 0.17, green: 0.17, blue: 0.19, alpha: 1)
    static let inputText = NSColor(calibratedRed: 0.95, green: 0.95, blue: 0.96, alpha: 1)
    static let inputMuted = NSColor(calibratedRed: 0.50, green: 0.50, blue: 0.55, alpha: 1)

    static let tabStripHeight: CGFloat = 56
    static let controlHeight: CGFloat = 34
    static let fieldRadius: CGFloat = 9
    static let inputRadius: CGFloat = 16
    static let responseRadius: CGFloat = 12
    /// Bottom strip that shows the context window usage and the token rate.
    static let footerHeight: CGFloat = 26

    /// Reasoning-effort dropdown, sits next to the model dropdown.
    static let thinkingPopupWidth: CGFloat = 106
    static let thinkingTint = NSColor(calibratedRed: 0.45, green: 0.36, blue: 0.86, alpha: 1)

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    /// SF Symbol rotated in a square canvas. The result is a template image,
    /// so `contentTintColor` on the button still controls its color.
    static func rotatedSymbol(
        _ name: String,
        size: CGFloat,
        weight: NSFont.Weight = .semibold,
        degrees: CGFloat
    ) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let image = base.withSymbolConfiguration(config) else { return nil }

        let width = image.size.width
        let height = image.size.height
        let side = max(width, height)
        let canvas = NSImage(size: NSSize(width: side, height: side))
        canvas.lockFocus()
        let transform = NSAffineTransform()
        transform.translateX(by: side / 2, yBy: side / 2)
        transform.rotate(byDegrees: degrees)
        transform.concat()
        image.draw(in: NSRect(
            x: -width / 2,
            y: -height / 2,
            width: width,
            height: height
        ))
        canvas.unlockFocus()
        canvas.isTemplate = true
        return canvas
    }

    /// SF Symbol tinted through a palette configuration (macOS 12+).
    static func symbol(
        _ name: String,
        size: CGFloat,
        weight: NSFont.Weight = .semibold,
        color: NSColor
    ) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return base.withSymbolConfiguration(config)
    }

    struct PillTone {
        let fill: NSColor
        let dot: NSColor
    }

    static func tone(for status: String) -> PillTone {
        let value = status.uppercased()
        let badWords = [
            "ERROR", "FAILED", "EXITED", "MISSING", "DENIED", "BUSY", "CANCELED",
            "CANCELLED", "NO ", "UNAVAILABLE",
        ]
        if badWords.contains(where: { value.contains($0) }) {
            return PillTone(fill: badFill, dot: bad)
        }
        if value.contains("READY") || value.contains("DONE") {
            return PillTone(fill: okFill, dot: ok)
        }
        let busyWords = [
            "PROCESS", "START", "CONNECT", "SWITCH", "SEND", "CHOOSE", "SELECT",
            "LOADING", "RESTART",
        ]
        if busyWords.contains(where: { value.contains($0) }) {
            return PillTone(fill: warnFill, dot: warn)
        }
        return PillTone(fill: fieldAlt, dot: textTertiary)
    }
}

/// Header status chip. Keeps `stringValue` / `textColor` (the controller sets
/// those in dozens of places) but draws a rounded pill with a status dot.
final class StatusPillLabel: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        let text = stringValue
        guard !text.isEmpty else { return }

        let font = Theme.font(12, .semibold)
        let tone = Theme.tone(for: text)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: tone.dot,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let width = min(bounds.width, max(54, textSize.width + 34))
        let pill = NSRect(x: 0, y: (bounds.height - 26) / 2, width: width, height: 26)
        tone.fill.setFill()
        Theme.rounded(pill, 8).fill()

        tone.dot.setFill()
        NSBezierPath(ovalIn: NSRect(x: 11, y: pill.midY - 4, width: 8, height: 8)).fill()

        (text as NSString).draw(
            at: NSPoint(
                x: 25,
                y: pill.minY + (pill.height - textSize.height) / 2
            ),
            withAttributes: attrs
        )
    }
}

/// Neutral rounded chip for the pid / remote host label.
final class ChipLabel: NSTextField {
    var symbolName: String?

    override func draw(_ dirtyRect: NSRect) {
        let text = stringValue
        guard !text.isEmpty else { return }

        Theme.fieldAlt.setFill()
        Theme.rounded(bounds, 8).fill()

        let font = Theme.mono(10, .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Theme.textSecondary,
        ]
        var x: CGFloat = 9
        if let symbolName,
           let symbol = Theme.symbol(symbolName, size: 10, weight: .medium, color: Theme.textTertiary) {
            symbol.draw(in: NSRect(x: x, y: (bounds.height - symbol.size.height) / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            x += symbol.size.width + 6
        }
        let textSize = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(
            at: NSPoint(x: x, y: (bounds.height - textSize.height) / 2),
            withAttributes: attrs
        )
    }
}

/// Small translucent caption used above the compact capsule to name the
/// profile and tab that the textbox will send to.
final class PillCaption: NSTextField {
    var symbolName: String?

    override func draw(_ dirtyRect: NSRect) {
        let text = stringValue
        guard !text.isEmpty else { return }

        let font = Theme.font(11, .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            .paragraphStyle: paragraph,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let iconWidth: CGFloat = symbolName == nil ? 0 : 17
        let width = min(bounds.width, textSize.width + iconWidth + 22)
        let pill = NSRect(x: 0, y: (bounds.height - 22) / 2, width: width, height: 22)
        NSColor(calibratedWhite: 0.02, alpha: 0.55).setFill()
        Theme.rounded(pill, 11).fill()

        var x: CGFloat = 10
        if let symbolName,
           let symbol = Theme.symbol(
                symbolName,
                size: 10,
                color: NSColor.white.withAlphaComponent(0.85)
           ) {
            symbol.draw(in: NSRect(
                x: x,
                y: (bounds.height - symbol.size.height) / 2,
                width: symbol.size.width,
                height: symbol.size.height
            ))
            x += symbol.size.width + 5
        }
        (text as NSString).draw(
            in: NSRect(
                x: x,
                y: (bounds.height - textSize.height) / 2,
                width: max(8, width - x - 9),
                height: textSize.height
            ),
            withAttributes: attrs
        )
    }
}

/// Footer strip along the bottom edge: the context window (current/total) with
/// a small usage meter, and the output token rate for the turn that is running
/// — or for the last one while idle. The numbers come from pi: RPC
/// `get_session_stats`, the `usage` on each assistant message, or the
/// extension's `usage` event in tty mode.
final class FooterView: NSView {
    var contextTokens: Int?
    var contextWindow: Int?
    var tokensPerSecond: Double?
    /// A live rate reads in the accent colour; a finished turn reads as history.
    var isStreaming = false
    /// True when the rate is our char-count estimate rather than usage reported
    /// by the provider. It reads as `≈ 12 tok/s` so the two are not confused.
    var rateIsEstimated = false
    /// The active tab's last compaction. The usage number is already the
    /// post-compaction estimate, so the amount freed is drawn next to it; without it
    /// the meter looks like it dropped by itself.
    var compactedFrom: Int?
    var compactedTo: Int?
    /// Time to the turn's first token, drawn left of the rate: `⚡1.2s` once measured,
    /// `⏳3s` while still waiting. This is the number a local model makes obvious.
    var firstTokenText: String?
    var firstTokenIsWaiting = false
    /// IM profiles only: state of the channel event stream (`Lark 2/2 · 27 ev`) and the
    /// Start/Stop button next to it.
    var imStreamText: String?
    var imStreamRunning = false
    var imStreamPaused = false
    var onImToggle: (() -> Void)?
    /// Compact view: folder, model and reasoning moved down from the hidden
    /// header row, drawn as one left cluster before the context meter.
    var infoParts: [String] = []
    /// Compact view: the hidden status pill's current message, drawn in place of
    /// the info cluster while it is not the idle READY state.
    var noticeText: String?
    var noticeColor: NSColor = Theme.textSecondary

    private var imButtonRect: NSRect = .zero
    private var imTextRect: NSRect = .zero

    private static let font = Theme.mono(11, .medium)
    private static let meterWidth: CGFloat = 56
    private static let meterHeight: CGFloat = 8
    private static let inset: CGFloat = 16

    override var isFlipped: Bool { true }

    static func tokenCount(_ value: Int) -> String {
        if abs(value) < 1000 { return String(value) }
        let k = Double(value) / 1000.0
        return k < 10 ? String(format: "%.1fk", k) : String(format: "%.0fk", k)
    }

    private var contextText: String {
        guard let window = contextWindow, window > 0 else { return "context —" }
        guard let tokens = contextTokens else { return "— / \(Self.tokenCount(window))" }
        return "\(Self.tokenCount(tokens)) / \(Self.tokenCount(window))"
    }

    private var rateText: String {
        guard let rate = tokensPerSecond, rate > 0 else { return "— tok/s" }
        let number = rate < 10 ? String(format: "%.1f", rate) : String(format: "%.0f", rate)
        return (rateIsEstimated ? "≈ " : "") + number + " tok/s"
    }

    private var meterFraction: CGFloat {
        guard let tokens = contextTokens, let window = contextWindow, window > 0 else { return 0 }
        return min(1, max(0, CGFloat(tokens) / CGFloat(window)))
    }

    private var meterTone: NSColor {
        let used = meterFraction
        if used >= 0.85 { return Theme.bad }
        if used >= 0.70 { return Theme.warn }
        return Theme.accent
    }

    private static func truncated(
        _ text: NSString,
        to width: CGFloat,
        attrs: [NSAttributedString.Key: Any]
    ) -> NSString {
        guard width > 0, text.size(withAttributes: attrs).width > width else { return text }
        let ellipsis = "…" as NSString
        let ellipsisWidth = ellipsis.size(withAttributes: attrs).width
        guard width > ellipsisWidth else { return "" as NSString }
        var cut = text as String
        while !cut.isEmpty {
            cut.removeLast()
            let candidate = (cut + "…") as NSString
            if candidate.size(withAttributes: attrs).width <= width { return candidate }
        }
        return ellipsis
    }

    /// Joins the compact-view info parts and shrinks the folder (the only part
    /// with unbounded length) before the footer's numbers get pushed out.
    private static func fittedInfo(
        _ parts: [String],
        maxWidth: CGFloat,
        attrs: [NSAttributedString.Key: Any]
    ) -> NSString {
        let separator = "  ·  "
        let separatorWidth = (separator as NSString).size(withAttributes: attrs).width
        var kept = parts.filter { !$0.isEmpty }
        guard !kept.isEmpty, maxWidth > 0 else { return "" }
        func width(_ list: [String]) -> CGFloat {
            var total: CGFloat = 0
            for (index, part) in list.enumerated() {
                if index > 0 { total += separatorWidth }
                total += (part as NSString).size(withAttributes: attrs).width
            }
            return total
        }
        if width(kept) > maxWidth, kept.count > 1 {
            let rest = width(kept) - (kept[0] as NSString).size(withAttributes: attrs).width
                - separatorWidth
            let room = max(0, maxWidth - rest)
            kept[0] = truncated(kept[0] as NSString, to: room, attrs: attrs) as String
        }
        while kept.count > 1, width(kept) > maxWidth { kept.removeLast() }
        return truncated(
            kept.joined(separator: separator) as NSString,
            to: maxWidth,
            attrs: attrs
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let height = bounds.height
        guard height > 12, bounds.width > 2 * Self.inset else { return }

        Theme.border.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: 1)).fill()

        let neutral: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: Theme.textSecondary,
        ]
        let rateColor = isStreaming ? Theme.accent : Theme.textSecondary
        let rateAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: rateColor,
        ]
        let contextString = contextText as NSString
        let rateString = rateText as NSString
        let savedAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: Theme.ok,
        ]
        var savedString: NSString?
        var savedWidth: CGFloat = 0
        if let from = compactedFrom, let to = compactedTo, from > to {
            let text = ("↓" + Self.tokenCount(from - to)) as NSString
            savedString = text
            savedWidth = text.size(withAttributes: savedAttrs).width
        }
        let firstAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: firstTokenIsWaiting ? Theme.warn : Theme.textSecondary,
        ]
        let firstString = (firstTokenText ?? "") as NSString
        let firstWidth = firstTokenText == nil ? 0 : firstString.size(withAttributes: firstAttrs).width
        let contextWidth = contextString.size(withAttributes: neutral).width
        let rateWidth = rateString.size(withAttributes: rateAttrs).width
        let gap: CGFloat = 9
        // The rate stays pinned right; the first-token clock sits just left of it.
        let rightWidth = rateWidth + (firstWidth > 0 ? gap + firstWidth : 0)

        // Compact view: folder/model/reasoning (or the hidden status pill's
        // message) sit left of the meter, shrinking before the numbers do.
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: noticeText != nil ? noticeColor : Theme.textSecondary,
        ]
        let infoMax = max(
            0,
            bounds.width - 2 * Self.inset - rightWidth - gap - contextWidth
                - (savedWidth > 0 ? gap + savedWidth : 0) - gap - Self.meterWidth
        )
        let infoString: NSString
        if let notice = noticeText {
            infoString = Self.truncated(notice as NSString, to: infoMax, attrs: infoAttrs)
        } else {
            infoString = Self.fittedInfo(infoParts, maxWidth: infoMax, attrs: infoAttrs)
        }
        let infoWidth = infoString.size(withAttributes: infoAttrs).width
        let infoGap: CGFloat = infoWidth > 0 ? gap : 0

        // IM stream status + its Start/Stop button, in the space between the left
        // cluster and the rate. Hidden when the window is too narrow for it.
        let imAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: imStreamRunning
                ? Theme.textSecondary
                : (imStreamPaused ? Theme.warn : Theme.textTertiary),
        ]
        let imString = (imStreamText ?? "") as NSString
        let imWidth = imStreamText == nil ? 0 : imString.size(withAttributes: imAttrs).width
        let imButtonTitle = (imStreamRunning ? "Stop" : "Start") as NSString
        let imButtonAttrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(10, .semibold),
            .foregroundColor: imStreamRunning ? Theme.bad : Theme.accent,
        ]
        let imButtonTextWidth = imButtonTitle.size(withAttributes: imButtonAttrs).width
        let imButtonWidth = imButtonTextWidth + 16
        let imButtonHeight: CGFloat = 18
        let imDot: CGFloat = 6
        let imGap: CGFloat = 6
        let imTotal = imWidth > 0 ? imDot + imGap + imWidth + 8 + imButtonWidth : 0

        // Drop the meter when the window is too narrow for meter + both texts.
        let showMeter = bounds.width >= Self.inset + infoWidth + infoGap + Self.meterWidth + gap
            + contextWidth + (savedWidth > 0 ? gap + savedWidth : 0) + 18 + rightWidth + Self.inset
        let textTop = (height - (Self.font.ascender - Self.font.descender)) / 2

        var x = Self.inset
        if infoWidth > 0 {
            infoString.draw(at: NSPoint(x: x, y: textTop), withAttributes: infoAttrs)
            x += infoWidth + gap
        }
        var imX = x + 0
        if showMeter {
            let track = NSRect(
                x: x,
                y: (height - Self.meterHeight) / 2,
                width: Self.meterWidth,
                height: Self.meterHeight
            )
            Theme.fieldAlt.setFill()
            Theme.rounded(track, Self.meterHeight / 2).fill()
            if meterFraction > 0 {
                meterTone.setFill()
                Theme.rounded(
                    NSRect(
                        x: track.minX,
                        y: track.minY,
                        width: max(2, track.width * meterFraction),
                        height: track.height
                    ),
                    Self.meterHeight / 2
                ).fill()
            }
            x += Self.meterWidth + gap
        }

        contextString.draw(at: NSPoint(x: x, y: textTop), withAttributes: neutral)
        if let savedString,
           x + contextWidth + gap + savedWidth + 18 <= bounds.width - Self.inset - rightWidth {
            savedString.draw(at: NSPoint(x: x + contextWidth + gap, y: textTop), withAttributes: savedAttrs)
        }

        imButtonRect = .zero
        imTextRect = .zero
        if imTotal > 0 {
            let leftEnd = x + contextWidth
                + (savedString != nil && savedWidth > 0 ? gap + savedWidth : 0)
            let candidate = leftEnd + 18
            let rightStart = bounds.width - Self.inset - rightWidth
            if candidate + imTotal <= rightStart - 12 {
                imX = candidate
                let dotY = (height - imDot) / 2
                (imStreamRunning ? Theme.ok : (imStreamPaused ? Theme.warn : Theme.textTertiary))
                    .setFill()
                NSBezierPath(ovalIn: NSRect(x: imX, y: dotY, width: imDot, height: imDot)).fill()
                imString.draw(
                    at: NSPoint(x: imX + imDot + imGap, y: textTop),
                    withAttributes: imAttrs
                )
                imTextRect = NSRect(
                    x: imX,
                    y: 0,
                    width: imDot + imGap + imWidth,
                    height: height
                )
                let buttonX = imX + imDot + imGap + imWidth + 8
                let buttonRect = NSRect(
                    x: buttonX,
                    y: (height - imButtonHeight) / 2,
                    width: imButtonWidth,
                    height: imButtonHeight
                )
                let path = Theme.rounded(buttonRect, imButtonHeight / 2)
                (imStreamRunning ? Theme.fieldAlt : Theme.accentSoft).setFill()
                path.fill()
                (imStreamRunning ? Theme.borderStrong : Theme.accent).setStroke()
                path.lineWidth = 1
                path.stroke()
                imButtonTitle.draw(
                    at: NSPoint(
                        x: buttonRect.midX - imButtonTextWidth / 2,
                        y: buttonRect.midY - (Theme.font(10, .semibold).ascender
                            - Theme.font(10, .semibold).descender) / 2
                    ),
                    withAttributes: imButtonAttrs
                )
                imButtonRect = buttonRect
            }
        }
        if firstWidth > 0 {
            firstString.draw(
                at: NSPoint(
                    x: bounds.width - Self.inset - rateWidth - gap - firstWidth,
                    y: textTop
                ),
                withAttributes: firstAttrs
            )
        }
        rateString.draw(
            at: NSPoint(x: bounds.width - Self.inset - rateWidth, y: textTop),
            withAttributes: rateAttrs
        )
    }

    /// The Start/Stop pill is the only clickable part of the footer.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !imButtonRect.isEmpty, imButtonRect.contains(point) else { return }
        onImToggle?()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !imButtonRect.isEmpty {
            addCursorRect(imButtonRect, cursor: .pointingHand)
        }
    }
}

/// Popup button drawn as a rounded white field with an SF Symbol and a
/// chevron. `NSPopUpButton` still owns the menu and the title/selection API.
final class ThemedPopUpButton: NSPopUpButton {
    var symbolName: String?
    var symbolTint: NSColor = Theme.textSecondary
    var titleFont: NSFont = Theme.font(12, .medium)

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = Theme.rounded(rect, Theme.fieldRadius)

        (isEnabled ? Theme.field : Theme.fieldAlt).setFill()
        path.fill()
        (isHighlighted ? Theme.borderStrong : Theme.border).setStroke()
        path.lineWidth = 1
        path.stroke()

        var x: CGFloat = 11
        if let symbolName,
           let symbol = Theme.symbol(
                symbolName,
                size: 12,
                color: isEnabled ? symbolTint : Theme.textTertiary
           ) {
            symbol.draw(in: NSRect(
                x: x,
                y: (bounds.height - symbol.size.height) / 2,
                width: symbol.size.width,
                height: symbol.size.height
            ))
            x += symbol.size.width + 7
        }

        let chevronWidth: CGFloat = 20
        let textRect = NSRect(
            x: x,
            y: (bounds.height - 17) / 2,
            width: max(8, bounds.width - x - chevronWidth - 6),
            height: 17
        )
        let raw = title
            .replacingOccurrences(of: "📁 ", with: "")
            .replacingOccurrences(of: "👤 ", with: "")
            .replacingOccurrences(of: "☁ ", with: "☁ ")
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (raw as NSString).draw(
            in: textRect,
            withAttributes: [
                .font: titleFont,
                .foregroundColor: isEnabled ? Theme.text : Theme.textTertiary,
                .paragraphStyle: paragraph,
            ]
        )

        if let chevron = Theme.symbol("chevron.down", size: 10, color: Theme.textTertiary) {
            chevron.draw(in: NSRect(
                x: bounds.width - chevron.size.width - 9,
                y: (bounds.height - chevron.size.height) / 2,
                width: chevron.size.width,
                height: chevron.size.height
            ))
        }
    }
}

/// Flat SF Symbol button used by the tab strip and the response row.
final class IconButton: NSButton {
    var symbolName: String = "circle"
    var symbolSize: CGFloat = 14
    var symbolTint: NSColor = Theme.textSecondary
    var hoverFill: NSColor = Theme.fieldAlt
    var baseFill: NSColor = .clear
    var symbolRotation: CGFloat = 0

    convenience init(
        symbol: String,
        size: CGFloat = 14,
        tint: NSColor = Theme.textSecondary,
        tooltip: String? = nil,
        rotation: CGFloat = 0
    ) {
        self.init(frame: .zero)
        symbolName = symbol
        symbolSize = size
        symbolTint = tint
        symbolRotation = rotation
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        wantsLayer = true
        layer?.cornerRadius = 7
        setSymbol(symbol, size: size, tint: tint)
        toolTip = tooltip
    }

    func setSymbol(_ name: String, size: CGFloat? = nil, tint: NSColor? = nil) {
        symbolName = name
        if let size { symbolSize = size }
        if let tint { symbolTint = tint }
        if symbolRotation == 0 {
            image = Theme.symbol(name, size: symbolSize, weight: .medium, color: symbolTint)
        } else {
            image = Theme.rotatedSymbol(
                name,
                size: symbolSize,
                weight: .medium,
                degrees: symbolRotation
            )
        }
        contentTintColor = symbolTint
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = isHighlighted
            ? hoverFill.cgColor
            : baseFill.cgColor
    }
}

/// Filled pill button used for Send and the small attachment chip.
final class PillButton: NSButton {
    var fillColor: NSColor = Theme.accent
    var textColor: NSColor = Theme.accentText

    override func draw(_ dirtyRect: NSRect) {
        fillColor.setFill()
        Theme.rounded(bounds, bounds.height / 2).fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? Theme.font(12, .semibold),
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
        let textSize = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(
            in: NSRect(
                x: 10,
                y: (bounds.height - textSize.height) / 2,
                width: max(10, bounds.width - 20),
                height: textSize.height
            ),
            withAttributes: attrs
        )
    }
}

/// One discoverable pi command (`get_commands`). Only skills and the MCP
/// command are kept for now.
struct PiCommand: Equatable {
    enum Action: Equatable {
        case setSessionName
        case reloadPi
        case trustProject
        case compactSession
        case switchSession
        case selectModel
        case toggleParallel
        case startNewSession
        case refreshModels
    }

    let name: String
    let description: String
    let source: String
    let sourceInfo: String?
    let action: Action?

    init(
        name: String,
        description: String,
        source: String,
        sourceInfo: String? = nil,
        action: Action? = nil
    ) {
        self.name = name
        self.description = description
        self.source = source
        self.sourceInfo = sourceInfo
        self.action = action
    }

    init?(json: [String: Any]) {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        let description = (json["description"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = json["source"] as? String ?? ""
        var sourceInfo: String?
        if let info = json["sourceInfo"] as? [String: Any] {
            var parts: [String] = []
            if let scope = info["scope"] as? String, !scope.isEmpty { parts.append(scope) }
            if let path = info["path"] as? String, !path.isEmpty { parts.append(path) }
            sourceInfo = parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        self.init(
            name: name,
            description: description,
            source: source,
            sourceInfo: sourceInfo,
            action: nil
        )
    }

    static let sessionName = PiCommand(
        name: "name",
        description: "Set the session display name",
        source: "builtin",
        action: .setSessionName
    )

    static let reload = PiCommand(
        name: "reload",
        description: "Restart the pi RPC process and reload extensions/skills",
        source: "builtin",
        action: .reloadPi
    )

    static let trust = PiCommand(
        name: "trust",
        description: "Trust this folder and load its .pi settings, extensions and MCP servers",
        source: "builtin",
        action: .trustProject
    )

    static let compact = PiCommand(
        name: "compact",
        description: "Summarise older context to free the context window",
        source: "builtin",
        action: .compactSession
    )

    static let session = PiCommand(
        name: "session",
        description: "Choose a saved session to switch to (/session <n|name>)",
        source: "builtin",
        action: .switchSession
    )

    static let model = PiCommand(
        name: "model",
        description: "Choose a model (/model <name>, /model thinking <level>)",
        source: "builtin",
        action: .selectModel
    )

    static let parallel = PiCommand(
        name: "parallel",
        description: "Toggle parallel sessions for this tab",
        source: "builtin",
        action: .toggleParallel
    )

    static let newSession = PiCommand(
        name: "new",
        description: "Start a new session",
        source: "builtin",
        action: .startNewSession
    )

    static let refreshModels = PiCommand(
        name: "refresh-models",
        description: "Re-read pi's model catalogue (restarts pi, resumes this session)",
        source: "builtin",
        action: .refreshModels
    )
}

/// One row in the slash-command palette.
final class CommandRowView: NSView {
    override var isFlipped: Bool { true }

    let command: PiCommand
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }
    var onAccept: ((PiCommand) -> Void)?

    init(command: PiCommand) {
        self.command = command
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onAccept?(command)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            Theme.accentSoft.setFill()
            Theme.rounded(bounds.insetBy(dx: 2, dy: 1), 8).fill()
        }

        let badgeFont = Theme.font(9, .semibold)
        let badgeText = command.name == "mcp" ? "mcp" : command.source
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: Theme.textSecondary,
        ]
        let badgeSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
        let badgeWidth = badgeSize.width + 12
        let badgeRect = NSRect(
            x: bounds.width - badgeWidth - 10,
            y: (bounds.height - 16) / 2,
            width: badgeWidth,
            height: 16
        )
        Theme.fieldAlt.setFill()
        Theme.rounded(badgeRect, 8).fill()
        (badgeText as NSString).draw(
            at: NSPoint(x: badgeRect.minX + 6, y: badgeRect.minY + 3),
            withAttributes: badgeAttrs
        )

        let nameFont = Theme.mono(12, .medium)
        let nameParagraph = NSMutableParagraphStyle()
        nameParagraph.lineBreakMode = .byTruncatingMiddle
        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: nameFont,
            .foregroundColor: Theme.text,
            .paragraphStyle: nameParagraph,
        ]
        (("/" + command.name) as NSString).draw(
            in: NSRect(
                x: 12,
                y: 6,
                width: max(20, badgeRect.minX - 20),
                height: 16
            ),
            withAttributes: nameAttrs
        )

        if !command.description.isEmpty {
            let descParagraph = NSMutableParagraphStyle()
            descParagraph.lineBreakMode = .byTruncatingTail
            let descAttrs: [NSAttributedString.Key: Any] = [
                .font: Theme.font(10.5, .regular),
                .foregroundColor: Theme.textSecondary,
                .paragraphStyle: descParagraph,
            ]
            (command.description as NSString).draw(
                in: NSRect(
                    x: 12,
                    y: 21,
                    width: max(20, badgeRect.minX - 20),
                    height: 14
                ),
                withAttributes: descAttrs
            )
        }
    }
}

/// Floating list of slash commands. Rows are created from `PiCommand`s and
/// kept in a scroll view so a long skill list still works.
final class CommandPaletteView: NSView {
    private let scrollView = NSScrollView()
    private let document = CommandPaletteDocumentView()
    private var rows: [CommandRowView] = []
    private(set) var commands: [PiCommand] = []
    private(set) var selectedIndex = 0
    var onAccept: ((PiCommand) -> Void)?

    override var isFlipped: Bool { true }

    var preferredHeight: CGFloat {
        min(320, CGFloat(max(1, commands.count)) * 38 + 12)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = document
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.card.setFill()
        Theme.rounded(bounds, 12).fill()
        Theme.border.setStroke()
        let border = Theme.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), 12)
        border.lineWidth = 1
        border.stroke()
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: 6, dy: 6)
        let width = max(10, scrollView.contentSize.width)
        let height = max(scrollView.contentSize.height, CGFloat(rows.count) * 38)
        document.frame = NSRect(x: 0, y: 0, width: width, height: height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * 38, width: width, height: 38)
        }
    }

    func setCommands(_ commands: [PiCommand]) {
        self.commands = commands
        for row in rows { row.removeFromSuperview() }
        rows = commands.map { command in
            let row = CommandRowView(command: command)
            row.onAccept = { [weak self] selected in
                self?.onAccept?(selected)
            }
            document.addSubview(row)
            return row
        }
        selectedIndex = 0
        updateSelection()
        needsLayout = true
    }

    func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + rows.count) % rows.count
        updateSelection()
    }

    func selectedCommand() -> PiCommand? {
        guard rows.indices.contains(selectedIndex) else { return nil }
        return rows[selectedIndex].command
    }

    private func updateSelection() {
        for (index, row) in rows.enumerated() {
            row.isSelected = index == selectedIndex
        }
        guard rows.indices.contains(selectedIndex) else { return }
        rows[selectedIndex].scrollToVisible(rows[selectedIndex].bounds)
    }
}

/// Flipped document view for top-down command rows.
final class CommandPaletteDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Non-activating floating panel so the command list can extend above the
/// overlay window without stealing focus from the prompt text view.
final class CommandPalettePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // The overlay window is itself .floating; the list must sit one level
        // above it or ordering the main window front covers the palette/picker.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
}

/// One row in the inline model/session picker. The id is opaque to the view;
/// the controller maps it back to the actual model or session on accept.
struct InlinePickerRow {
    let id: String
    let title: String
    let subtitle: String
    let trailing: String
    let isCurrent: Bool
    let monospacedTitle: Bool
}

enum InlinePickerAction {
    case model(provider: String, modelId: String)
    case session(PiSessionInfo)
}

final class InlinePickerRowView: NSView {
    override var isFlipped: Bool { true }

    let row: InlinePickerRow
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }
    var onAccept: ((InlinePickerRow) -> Void)?

    init(row: InlinePickerRow) {
        self.row = row
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onAccept?(row)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            Theme.accentSoft.setFill()
            Theme.rounded(bounds.insetBy(dx: 2, dy: 1), 8).fill()
        }

        var trailingMinX = bounds.width - 10
        if !row.trailing.isEmpty {
            let badgeFont = Theme.font(9, .semibold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: badgeFont,
                .foregroundColor: Theme.textSecondary,
            ]
            let badgeSize = (row.trailing as NSString).size(withAttributes: badgeAttrs)
            let badgeWidth = badgeSize.width + 12
            let badgeRect = NSRect(
                x: bounds.width - badgeWidth - 10,
                y: (bounds.height - 16) / 2,
                width: badgeWidth,
                height: 16
            )
            Theme.fieldAlt.setFill()
            Theme.rounded(badgeRect, 8).fill()
            (row.trailing as NSString).draw(
                at: NSPoint(x: badgeRect.minX + 6, y: badgeRect.minY + 3),
                withAttributes: badgeAttrs
            )
            trailingMinX = badgeRect.minX
        }

        let titleX: CGFloat = 28
        if row.isCurrent {
            let checkAttrs: [NSAttributedString.Key: Any] = [
                .font: Theme.font(11, .semibold),
                .foregroundColor: Theme.accent,
            ]
            ("\u{2713}" as NSString).draw(
                in: NSRect(x: 10, y: 10, width: 16, height: 16),
                withAttributes: checkAttrs
            )
        }

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingMiddle
        let titleFont = row.monospacedTitle ? Theme.mono(11.5, .medium) : Theme.font(12, .medium)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: Theme.text,
            .paragraphStyle: titleParagraph,
        ]
        (row.title as NSString).draw(
            in: NSRect(
                x: titleX,
                y: 6,
                width: max(20, trailingMinX - titleX - 12),
                height: 16
            ),
            withAttributes: titleAttrs
        )

        if !row.subtitle.isEmpty {
            let subtitleParagraph = NSMutableParagraphStyle()
            subtitleParagraph.lineBreakMode = .byTruncatingTail
            let subtitleAttrs: [NSAttributedString.Key: Any] = [
                .font: Theme.font(10.5, .regular),
                .foregroundColor: Theme.textSecondary,
                .paragraphStyle: subtitleParagraph,
            ]
            (row.subtitle as NSString).draw(
                in: NSRect(
                    x: titleX,
                    y: 21,
                    width: max(20, trailingMinX - titleX - 12),
                    height: 14
                ),
                withAttributes: subtitleAttrs
            )
        }
    }
}

/// Floating inline picker for `/model` and `/session`, shaped like the slash
/// command palette above the prompt card. Supports click, arrows, Return,
/// Esc and live filtering from the prompt text.
final class InlinePickerView: NSView {
    private let scrollView = NSScrollView()
    private let document = CommandPaletteDocumentView()
    private var rowViews: [InlinePickerRowView] = []
    private(set) var rows: [InlinePickerRow] = []
    private(set) var selectedIndex = 0
    var onAccept: ((InlinePickerRow) -> Void)?

    override var isFlipped: Bool { true }

    var preferredHeight: CGFloat {
        min(320, CGFloat(max(1, rows.count)) * 38 + 12)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = document
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.card.setFill()
        Theme.rounded(bounds, 12).fill()
        Theme.border.setStroke()
        let border = Theme.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), 12)
        border.lineWidth = 1
        border.stroke()

        if rows.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Theme.font(12, .regular),
                .foregroundColor: Theme.textSecondary,
                .paragraphStyle: paragraph,
            ]
            ("No matches" as NSString).draw(
                in: NSRect(x: 12, y: 15, width: bounds.width - 24, height: 18),
                withAttributes: attrs
            )
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: 6, dy: 6)
        let width = max(10, scrollView.contentSize.width)
        let height = max(scrollView.contentSize.height, CGFloat(rowViews.count) * 38)
        document.frame = NSRect(x: 0, y: 0, width: width, height: height)
        for (index, row) in rowViews.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * 38, width: width, height: 38)
        }
    }

    func setRows(_ rows: [InlinePickerRow]) {
        self.rows = rows
        for row in rowViews { row.removeFromSuperview() }
        rowViews = rows.map { row in
            let view = InlinePickerRowView(row: row)
            view.onAccept = { [weak self] selected in
                self?.onAccept?(selected)
            }
            document.addSubview(view)
            return view
        }
        selectedIndex = rows.firstIndex { $0.isCurrent } ?? 0
        updateSelection()
        needsLayout = true
        needsDisplay = true
    }

    func moveSelection(_ delta: Int) {
        guard !rowViews.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + rowViews.count) % rowViews.count
        updateSelection()
    }

    func selectedRow() -> InlinePickerRow? {
        guard rows.indices.contains(selectedIndex) else { return nil }
        return rows[selectedIndex]
    }

    private func updateSelection() {
        for (index, row) in rowViews.enumerated() {
            row.isSelected = index == selectedIndex
        }
        guard rowViews.indices.contains(selectedIndex) else { return }
        rowViews[selectedIndex].scrollToVisible(rowViews[selectedIndex].bounds)
    }
}

enum Mode {
    case dry
    case tty
    case apple
    case terminal
    case selfHost        // RPC backend (default)
    case selfTerminal    // Launch a pi TUI in Terminal.app
}

final class AppleScriptInjector {
    let ttyPath: String
    var windowId: String?
    var lastError: String = ""

    init(ttyPath: String, windowId: String? = nil) {
        self.ttyPath = ttyPath
        self.windowId = windowId
    }

    private func targetWindow() -> String {
        if let id = windowId, !id.isEmpty, id.allSatisfy({ $0.isNumber }) {
            return "first window whose id is \(id)"
        }
        let escaped = ttyPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "first window whose tty is \"\(escaped)\""
    }

    private func run(_ source: String) -> Bool {
        let script = NSAppleScript(source: source)
        var errorDict: NSDictionary? = nil
        _ = script?.executeAndReturnError(&errorDict)
        if let err = errorDict {
            lastError = err["NSAppleScriptErrorBriefString"] as? String
                ?? err.description
            debugLog("apple error: \(lastError)")
            return false
        }
        return true
    }

    func terminalWindowName() -> String? {
        let source = "tell application \"Terminal\" to get name of (\(targetWindow()))"
        let script = NSAppleScript(source: source)
        var errorDict: NSDictionary? = nil
        let result = script?.executeAndReturnError(&errorDict)
        if let err = errorDict {
            debugLog("terminal name error: \(err)")
            return nil
        }
        return result?.stringValue
    }

    func activateWindow() -> Bool {
        let source = """
        tell application "Terminal"
            set frontmost of (\(targetWindow())) to true
        end tell
        """
        return run(source)
    }

    func closeWindow() -> Bool {
        let source = """
        tell application "Terminal"
            close (\(targetWindow()))
        end tell
        """
        return run(source)
    }

    func sendKey(_ keyCode: Int) -> Bool {
        let source = """
        tell application "System Events"
            key code \(keyCode)
        end tell
        """
        return run(source)
    }

    func sendTerminalScript(_ text: String) -> Bool {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let source = """
        tell application "Terminal"
            do script "\(escaped)" in tab 1 of (\(targetWindow()))
        end tell
        """
        return run(source)
    }

    func sendText(_ text: String) -> Bool {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let source = """
        tell application "System Events"
            keystroke "\(escaped)"
        end tell
        """
        return run(source)
    }
}

final class TtyInjector {
    let path: String
    private var fd: Int32 = -1
    var lastError: String = ""

    init(path: String) {
        self.path = path
    }

    func openIfNeeded() -> Bool {
        guard fd == -1 else { return true }
        debugLog("open tty path=\(path)")
        fd = open(path, O_RDWR | O_NOCTTY)
        if fd == -1 {
            lastError = "open failed errno=\(errno)"
            return false
        }
        return true
    }

    func closeAll() {
        if fd != -1 {
            close(fd)
            fd = -1
        }
    }

    func inject(_ text: String) -> Bool {
        guard openIfNeeded() else { return false }
        for byte in text.utf8 {
            var b = byte
            let rc = ioctl(fd, TIOCSTI, &b)
            if rc == -1 {
                if errno == EPERM || errno == EACCES {
                    lastError = "TIOCSTI denied: not the controlling TTY"
                } else {
                    lastError = "ioctl failed errno=\(errno)"
                }
                closeAll()
                return false
            }
        }
        return true
    }
}

// ---------------------------------------------------------------------------
// Speech input
// ---------------------------------------------------------------------------

final class SpeechInput {
    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var isListening = false

    var onTranscript: ((String, Bool) -> Void)?
    var onError: ((String) -> Void)?

    func requestPermissions(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        }
    }

    func start() {
        guard !isListening else { return }
        guard let recognizer, recognizer.isAvailable else {
            onError?("Speech recognizer unavailable")
            return
        }

        do {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            self.request = request

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.request?.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    let final = result.isFinal
                    DispatchQueue.main.async {
                        self.onTranscript?(text, final)
                    }
                }
                if let error {
                    DispatchQueue.main.async {
                        self.onError?(error.localizedDescription)
                    }
                }
            }
        } catch {
            onError?(error.localizedDescription)
        }
    }

    func stop() {
        guard isListening else { return }
        isListening = false
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
    }
}

// ---------------------------------------------------------------------------
// Key tape view
// ---------------------------------------------------------------------------

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Content view that turns the outer few points of a borderless window into
/// resize handles. AppKit only gives titled windows native edge-resize
/// behaviour, and this overlay deliberately has no title bar.
final class OverlayContainerView: NSView {
    private enum Edge {
        case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
    }

    private let grab: CGFloat = 6

    private func edge(at point: NSPoint) -> Edge? {
        let nearLeft = point.x <= grab
        let nearRight = point.x >= bounds.width - grab
        let nearTop = point.y >= bounds.height - grab
        let nearBottom = point.y <= grab

        switch (nearLeft, nearRight, nearTop, nearBottom) {
        case (true, _, true, _): return .topLeft
        case (true, _, _, true): return .bottomLeft
        case (_, true, true, _): return .topRight
        case (_, true, _, true): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .top
        case (_, _, _, true): return .bottom
        default: return nil
        }
    }

    /// Claim the border band before any subview (tab strip, key tape) sees it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if edge(at: convert(point, from: superview)) != nil { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let w = bounds.width
        let h = bounds.height
        guard w > 4 * grab, h > 4 * grab else { return }

        addCursorRect(NSRect(x: 0, y: grab, width: grab, height: h - 2 * grab),
                      cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: w - grab, y: grab, width: grab, height: h - 2 * grab),
                      cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: grab, y: 0, width: w - 2 * grab, height: grab),
                      cursor: .resizeUpDown)
        addCursorRect(NSRect(x: grab, y: h - grab, width: w - 2 * grab, height: grab),
                      cursor: .resizeUpDown)
        for corner in [
            NSRect(x: 0, y: 0, width: grab, height: grab),
            NSRect(x: w - grab, y: 0, width: grab, height: grab),
            NSRect(x: 0, y: h - grab, width: grab, height: grab),
            NSRect(x: w - grab, y: h - grab, width: grab, height: grab),
        ] {
            addCursorRect(corner, cursor: .crosshair)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window,
              let edge = edge(at: convert(event.locationInWindow, from: nil)) else {
            // Background drag: keep the "drag anywhere to move" behaviour.
            if let window, window.isMovableByWindowBackground {
                window.performDrag(with: event)
            } else {
                super.mouseDown(with: event)
            }
            return
        }

        let startFrame = window.frame
        let startMouse = NSEvent.mouseLocation

        let left = edge == .left || edge == .topLeft || edge == .bottomLeft
        let right = edge == .right || edge == .topRight || edge == .bottomRight
        let top = edge == .top || edge == .topLeft || edge == .topRight
        let bottom = edge == .bottom || edge == .bottomLeft || edge == .bottomRight

        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }

            // Re-read the floors every event: minSize carries the response
            // panel's room requirement, and a toggle mid-drag must clamp the
            // rest of the drag to the new floor instead of a stale one.
            let minWidth = max(window.minSize.width, 240)
            let minHeight = max(window.minSize.height, 150)

            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - startMouse.x
            let dy = mouse.y - startMouse.y

            let width = max(startFrame.width + (right ? dx : 0) - (left ? dx : 0), minWidth)
            let height = max(startFrame.height + (top ? dy : 0) - (bottom ? dy : 0), minHeight)

            var x = startFrame.origin.x
            var y = startFrame.origin.y
            if left { x = startFrame.maxX - width }
            if bottom { y = startFrame.maxY - height }

            window.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        }
    }
}

/// Prompt text box. A real `NSTextView` inside a scroll view supplies the native
/// caret, selection, arrow keys, mouse placement, cut/copy/paste and undo; this
/// view only draws the black rounded background, the placeholder, and the
/// agent-status pill in the band along the bottom edge.
final class KeyTapeView: NSView, NSTextViewDelegate {
    enum AgentStatus {
        case idle
        case processing
        case done
    }

    static let font = Theme.font(16, .regular)
    /// Prompt card: white with the same hairline border as the response panel.
    /// The capsule (`isCompact`) keeps its translucent dark styling.
    static let background = Theme.card
    static let textColor = Theme.text
    static let borderColor = Theme.border
    static let placeholderColor = Theme.textTertiary
    static let selectionColor = Theme.accent.withAlphaComponent(0.28)

    private var promptTextColor: NSColor { isCompact ? Theme.inputText : Self.textColor }
    private var promptBorderColor: NSColor {
        isCompact ? NSColor.white.withAlphaComponent(0.14) : Self.borderColor
    }
    private var promptPlaceholderColor: NSColor {
        isCompact ? NSColor.white.withAlphaComponent(0.55) : Self.placeholderColor
    }
    static var paragraphStyle: NSParagraphStyle {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.alignment = .left
        return para
    }

    /// Height of the strip along the bottom edge reserved for the Speak button
    /// and the status pill, so wrapped text never runs underneath them.
    static let bottomBand: CGFloat = 58
    private static let textInset = NSSize(width: 10, height: 8)
    private var bottomBand: CGFloat { isCompact ? 0 : Self.bottomBand }

    weak var controller: OverlayController? {
        didSet { textView.controller = controller }
    }

    var agentStatus: AgentStatus = .idle {
        didSet {
            guard agentStatus != oldValue else { return }
            needsDisplay = true
            onStatusChange?(agentStatus)
        }
    }
    /// Called when the Processing/Done state changes (drives the Send button).
    var onStatusChange: ((AgentStatus) -> Void)?
    /// Space reserved on the right of the bottom band for the Send button.
    var statusRightInset: CGFloat = 18
    /// Compact single-capsule mode: no status band, the text area sits between
    /// the microphone and the pid/Send controls.
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            applyTextAppearance()
            needsDisplay = true
            needsLayout = true
        }
    }
    /// Right-hand space (pid + Send) reserved in compact mode.
    var compactRightInset: CGFloat = 200

    let scrollView: NSScrollView
    let textView: OverlayTextView

    /// The prompt text, as the text view holds it.
    var text: String { textView.string }

    override var isFlipped: Bool { true }
    /// The inner text view is the first responder; this view is just the frame.
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        let inner = NSRect(x: 0, y: 0, width: max(10, frameRect.width), height: 24)
        textView = OverlayTextView(frame: inner)
        scrollView = NSScrollView(frame: inner)
        super.init(frame: frameRect)
        configureTextView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureTextView() {
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.font = Self.font
        textView.defaultParagraphStyle = Self.paragraphStyle
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.delegate = self

        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = textView
        addSubview(scrollView)
        applyTextAppearance()
    }

    /// Keeps the text view's colours and scroller in step with the card style:
    /// dark text on the white card, light text on the compact capsule.
    private func applyTextAppearance() {
        let color = promptTextColor
        textView.textColor = color
        textView.insertionPointColor = Theme.accent
        textView.typingAttributes = [
            .font: Self.font,
            .foregroundColor: color,
        ]
        textView.selectedTextAttributes = [
            .backgroundColor: Self.selectionColor,
            .foregroundColor: color,
        ]
        scrollView.appearance = NSAppearance(named: isCompact ? .darkAqua : .aqua)
    }

    /// Area inside the border that holds the text, above the bottom band.
    var textArea: NSRect {
        if isCompact {
            let left: CGFloat = 64
            let top = max(8, (bounds.height - 26) / 2)
            return NSRect(
                x: left,
                y: top,
                width: max(10, bounds.width - left - compactRightInset),
                height: 26
            )
        }
        let inset = Self.textInset
        return NSRect(
            x: inset.width,
            y: inset.height,
            width: max(10, bounds.width - inset.width * 2),
            height: max(10, bounds.height - inset.height - bottomBand)
        )
    }

    override func layout() {
        super.layout()
        let area = textArea
        scrollView.frame = area
        // Track the visible width so wrapping is stable even while the window
        // is still settling.
        textView.textContainer?.containerSize = NSSize(
            width: max(10, area.width - 2),
            height: .greatestFiniteMagnitude
        )

        let clip = scrollView.contentSize
        guard clip.width > 1, clip.height > 1 else { return }
        if abs(textView.frame.width - clip.width) > 0.5 {
            textView.setFrameSize(
                NSSize(width: clip.width, height: max(clip.height, textView.frame.height))
            )
        }
        fitTextView(minHeight: clip.height)
    }

    /// Grows (or shrinks) the text view to the height its text needs, so the
    /// scroll view only scrolls once the visible box is actually full.
    private func fitTextView(minHeight: CGFloat) {
        guard let manager = textView.layoutManager,
              let container = textView.textContainer else { return }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container).height + textView.textContainerInset.height * 2
        let height = max(max(1, minHeight), ceil(used))
        if abs(textView.frame.height - height) > 0.5 {
            textView.setFrameSize(NSSize(width: textView.frame.width, height: height))
        }
    }

    /// Replaces the whole prompt (voice transcripts, tab switches, resets) and
    /// leaves the caret at the end.
    func setText(_ text: String) {
        guard textView.string != text else { return }
        textView.string = text
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        needsLayout = true
        needsDisplay = true
        fitTextView(minHeight: scrollView.contentSize.height)
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// Inserts at the caret, replacing the selection (Cmd+V).
    func insert(_ addition: String) {
        textView.insertText(addition, replacementRange: textView.selectedRange())
        fitTextView(minHeight: scrollView.contentSize.height)
        textView.scrollRangeToVisible(textView.selectedRange())
        needsDisplay = true
    }

    func focusTextView() {
        window?.makeFirstResponder(textView)
    }

    override func mouseDown(with event: NSEvent) {
        focusTextView()
        if isCompact, let window {
            window.performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        controller?.promptTextChanged(textView.string)
        fitTextView(minHeight: scrollView.contentSize.height)
        needsDisplay = true
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    override func draw(_ dirtyRect: NSRect) {
        // White input card matching the response panel; the capsule stays
        // translucent dark so the text keeps contrast over the desktop.
        let radius = isCompact ? bounds.height / 2 : Theme.inputRadius
        let fill = isCompact
            ? NSColor(calibratedWhite: 0.03, alpha: 0.30)
            : Self.background
        NSGraphicsContext.saveGraphicsState()
        Theme.rounded(bounds, radius).addClip()
        fill.setFill()
        dirtyRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        let stroke = promptBorderColor
        stroke.setStroke()
        let border = Theme.rounded(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius
        )
        border.lineWidth = 1
        border.stroke()

        // The placeholder sits under the (transparent) text view.
        if textView.string.isEmpty {
            let area = textArea
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.font,
                .foregroundColor: promptPlaceholderColor,
                .paragraphStyle: Self.paragraphStyle,
            ]
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: area).addClip()
            NSAttributedString(string: "type…", attributes: attrs)
                .draw(
                    with: NSRect(
                        x: area.minX,
                        y: area.minY + 2,
                        width: area.width,
                        height: area.height
                    ),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
            NSGraphicsContext.restoreGraphicsState()
        }

        drawAgentStatus()
    }

    /// Bottom-right status pill in this view's (flipped) coordinates. When
    /// idle, the "Done" geometry is returned so the Speak button stays put.
    var statusPillRect: NSRect {
        let label = agentStatus == .processing ? "●  Processing" : "✓  Done"
        let font = Theme.font(11, .semibold)
        let size = (label as NSString).size(withAttributes: [.font: font])
        return NSRect(
            x: bounds.width - statusRightInset - size.width - 18,
            y: bounds.height - size.height - 22,
            width: size.width + 18,
            height: size.height + 10
        )
    }

    private func drawAgentStatus() {
        guard agentStatus != .idle, !isCompact else { return }

        let label = agentStatus == .processing ? "●  Processing" : "✓  Done"
        let font = Theme.font(11, .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: agentStatus == .processing ? Theme.warn : Theme.accentText,
        ]
        let pill = statusPillRect

        let fill = agentStatus == .processing ? Theme.inputRaised : Theme.accent
        fill.setFill()
        Theme.rounded(pill, pill.height / 2).fill()
        label.draw(at: NSPoint(x: pill.minX + 9, y: pill.minY + 5), withAttributes: attrs)
    }
}

/// The prompt's text view: hands the overlay's window chords to the controller
/// and lets AppKit do everything else (typing, arrows, selection, undo).
final class OverlayTextView: NSTextView {
    weak var controller: OverlayController?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        debugLog("keyDown code=\(event.keyCode) chars='\(event.characters ?? "")' mods=\(event.modifierFlags)")
        if controller?.handlePromptKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if controller?.handlePromptKeyEquivalent(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

// ---------------------------------------------------------------------------
// Directory history and pi session launching (self mode)
// ---------------------------------------------------------------------------

final class DirectoryStore {
    private let defaults = UserDefaults.standard
    private let lastKey = "piOverlay.lastDirectory"
    private let recentsKey = "piOverlay.recentDirectories"
    private let remoteRecentsKey = "piOverlay.recentRemoteLocations"
    private let remoteLastKey = "piOverlay.lastRemoteLocation"
    private let maxRecents = 10

    func normalize(_ raw: String) -> URL? {
        let expanded = (raw as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return nil }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue else { return nil }
        return url.resolvingSymlinksInPath()
    }

    var lastDirectory: URL? {
        guard let raw = defaults.string(forKey: lastKey) else { return nil }
        return normalize(raw)
    }

    var recents: [URL] {
        let paths = defaults.stringArray(forKey: recentsKey) ?? []
        return paths.compactMap { normalize($0) }
    }

    func addRecent(_ url: URL) {
        let key = url.standardizedFileURL.resolvingSymlinksInPath().path
        defaults.set(key, forKey: lastKey)

        var paths = defaults.stringArray(forKey: recentsKey) ?? []
        paths.removeAll { $0 == key }
        paths.insert(key, at: 0)
        if paths.count > maxRecents {
            paths = Array(paths.prefix(maxRecents))
        }
        defaults.set(paths, forKey: recentsKey)
    }

    // MARK: - Remote recents

    /// Remote folders are remembered as `ssh://host[:port]/abs/path` strings,
    /// so one array holds them without touching the local filesystem checks
    /// that `recents` applies.
    func remoteRecents() -> [(host: RemoteHost, path: String)] {
        let raw = defaults.stringArray(forKey: remoteRecentsKey) ?? []
        return raw.compactMap { entry in
            let decoded = TabLocationCodec.decode(entry)
            guard let host = decoded.host, !decoded.path.isEmpty else { return nil }
            return (host, decoded.path)
        }
    }

    func addRemoteRecent(host: RemoteHost, path: String) {
        let key = TabLocationCodec.encode(host: host, path: path)
        defaults.set(key, forKey: remoteLastKey)

        var entries = defaults.stringArray(forKey: remoteRecentsKey) ?? []
        entries.removeAll { $0 == key }
        entries.insert(key, at: 0)
        if entries.count > maxRecents {
            entries = Array(entries.prefix(maxRecents))
        }
        defaults.set(entries, forKey: remoteRecentsKey)
    }

    var lastRemote: (host: RemoteHost, path: String)? {
        guard let raw = defaults.string(forKey: remoteLastKey) else { return nil }
        let decoded = TabLocationCodec.decode(raw)
        guard let host = decoded.host else { return nil }
        return (host, decoded.path)
    }

    func resolveInitialDirectory(cliDirectory: String?) -> URL {
        if let cliDirectory, let url = normalize(cliDirectory) { return url }
        if let env = ProcessInfo.processInfo.environment["PI_OVERLAY_DIR"],
           let url = normalize(env) { return url }
        if let url = lastDirectory { return url }

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .standardizedFileURL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDir),
           isDir.boolValue {
            return cwd.resolvingSymlinksInPath()
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }
}

/// Legacy single-profile tab list in `~/.config/pi-overlay/tabs.conf`.
///
/// Profiles are now stored in `profiles.conf`; this file is only read once to
/// import the old tab set into a profile named `default`.
///
///     # pi-overlay: open tabs, one directory per line, '*' = active tab
///     * /Users/me/code/project-a
///       /Users/me/code/project-b
///
/// A tab may pin the conversation it is viewing by appending a tab and the
/// session file path.
/// How the response panel renders markdown.
enum ResponseStyle: String {
    /// The light document look (default).
    case classic
    /// A light, monospace look with black text on white, the way the pi TUI's box
    /// tables render: headings with a `#` prefix and Unicode box tables.
    case terminal
}

/// `~/.config/pi-overlay/ui.conf`: a flat `key = value` file for display preferences
/// that are not part of a profile. Unknown keys are preserved on write.
final class UiStore {
    let url: URL
    private var values: [String: String] = [:]

    init() {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_UI"],
           !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        } else if ProfileStore.isPreviewRun {
            url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("pi-overlay-preview-ui.conf")
        } else {
            url = TabStore.configDirectory().appendingPathComponent("ui.conf")
        }
        load()
    }

    func value(_ key: String) -> String? {
        values[key]
    }

    func set(_ key: String, to value: String) {
        guard values[key] != value else { return }
        values[key] = value
        save()
    }

    private func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { values[key] = value }
        }
    }

    private func save() {
        var lines = ["# pi-overlay: display preferences (not per profile)."]
        for key in values.keys.sorted() {
            lines.append("\(key) = \(values[key] ?? "")")
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

final class TabStore {
    struct Entry {
        let path: String
        let active: Bool
        let session: String?
    }

    /// Override with PI_OVERLAY_TABS (handy for testing or per-project config).
    let url: URL
    private var lastWritten: String?

    init() {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_TABS"],
           !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            return
        }
        url = Self.configDirectory().appendingPathComponent("tabs.conf")
    }

    /// `~/.config/pi-overlay` (or `$XDG_CONFIG_HOME/pi-overlay`).
    static func configDirectory() -> URL {
        let configHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config")
        return configHome.appendingPathComponent("pi-overlay")
    }

    func load() -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var entries: [Entry] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            var active = false
            if line.hasPrefix("*") {
                active = true
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }

            // Optional tab-separated session file pinned to this tab.
            var session: String?
            if let separator = line.firstIndex(of: "\t") {
                let suffix = line[line.index(after: separator)...]
                    .trimmingCharacters(in: .whitespaces)
                session = suffix.isEmpty
                    ? nil
                    : (suffix as NSString).expandingTildeInPath
                line = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            }

            guard !line.isEmpty else { continue }
            entries.append(Entry(
                path: (line as NSString).expandingTildeInPath,
                active: active,
                session: session
            ))
        }

        // Seed the change detector with what we would write ourselves, so an
        // untouched file (including its comments) is left alone.
        lastWritten = render(entries)
        return entries
    }

    @discardableResult
    func save(_ entries: [Entry]) -> Bool {
        let text = render(entries)
        guard text != lastWritten else { return true }

        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Write through symlinks so a dotfiles-managed tabs.conf keeps working.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let isSymlink = (attributes?[.type] as? FileAttributeType) == .typeSymbolicLink

        do {
            if isSymlink {
                try text.write(to: url, atomically: false, encoding: .utf8)
            } else {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            lastWritten = text
            return true
        } catch {
            debugLog("tabs.conf write failed: \(error.localizedDescription)")
            return false
        }
    }

    private func render(_ entries: [Entry]) -> String {
        let body = entries
            .map { entry -> String in
                let suffix = entry.session.map { "\t\($0)" } ?? ""
                return (entry.active ? "* " : "  ") + entry.path + suffix
            }
            .joined(separator: "\n")
        return """
        # pi-overlay: open tabs, one directory per line, '*' = active tab
        # An optional tab-separated session file pins the conversation to resume.
        # Written by the overlay. Edit freely; it is read on next launch.
        \(body.isEmpty ? "" : body + "\n")
        """
    }
}

struct PiSession {
    let directory: URL
    var ttyPath: String?
    let terminalWindowId: String?
}

/// One tab inside a profile: a project directory plus the conversation pinned
/// to it, and whether it was the active tab when the profile was saved.
struct ProfileTab {
    let path: String
    let active: Bool
    let session: String?
    /// Parallel sessions for this tab: every session gets its own pi in its own tab.
    var parallelSessions: Bool = false
}

/// Chat-account configuration carried by a profile. A profile with one of
/// these is an IM profile: it still owns tabs and is switched exactly like any
/// other profile, but it also knows which CLI and account its message bridge
/// should use.
struct ImAccount {
    var provider: String = "lark"
    var cliPath: String = ""
    var userID: String = ""
    var userLabel: String = ""
    var appID: String = ""
    var appName: String = ""
    /// Shell command whose stdout is newline-delimited JSON events. Stored so a
    /// profile keeps a fixed source instead of re-deriving one per launch; when
    /// empty, `resolvedEventCommand` supplies the provider default.
    var eventCommand: String = ""
    /// Extra event keys watched next to the message command, separated by commas
    /// or spaces. `watch = none` disables them; empty means the provider default.
    /// Lark's `event consume` subscribes to one key per process, so each key here
    /// becomes its own child.
    var watchKeys: String = ""
    /// Where a chat that the bot is added to gets its folder. Empty means "next to
    /// the profile's first tab", so groups land in the same workspace.
    var rootPath: String = ""
    /// The bot's own open id (`ou_…`), used to recognise a mention of this bot. Empty
    /// is normal: it is learned from the chat's bot list (`app_id` → `member_id`) and
    /// cached.
    var botID: String = ""
    /// Investigate every incoming message automatically and offer the drafted reply for
    /// confirmation — nothing is ever posted to the channel without that confirmation.
    var autoInvestigate: Bool = false
    /// How many threads one ⟳ press creates (`sync = 5`). Threads come newest
    /// first, so pressing again walks further back in chunks of this size instead
    /// of flooding the session list with a channel's whole history.
    var syncLimit: String = ""
    /// What becomes a session: `messages` (default) turns every top-level message
    /// into its own conversation, `threads` only gives sessions to messages that
    /// belong to a thread. A monitoring channel posts standalone cards, which is why
    /// the default counts every message as a conversation.
    var sessionsMode: String = ""

    /// Key that turns a newly joined chat into a tab.
    static let groupWatchKey = "im.chat.member.bot.added_v1"

    /// Threads created by one ⟳ press unless `sync = n` says otherwise.
    static let defaultSyncThreads = 5

    /// A chat message becomes a session either on its own or only through its thread.
    enum SessionUnit {
        case messages
        case threads
    }

    var sessionUnit: SessionUnit {
        let raw = sessionsMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw.hasPrefix("thread") ? .threads : .messages
    }

    var syncThreadsPerPress: Int {
        guard let value = Int(syncLimit.trimmingCharacters(in: .whitespaces)), value > 0 else {
            return Self.defaultSyncThreads
        }
        // An upper bound keeps a typo (`sync = 9999`) from trying to create a
        // channel's entire history in one press.
        return min(value, 200)
    }

    /// `event = none` turns the streamer off for a profile that would otherwise
    /// inherit the provider default — an escape hatch for a user who already runs
    /// a consumer elsewhere and does not want a second subscription.
    var isEventStreamDisabled: Bool {
        let explicit = eventCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return explicit == "none" || explicit == "off" || explicit == "-"
    }

    /// Event keys subscribed to in addition to `resolvedEventCommand`.
    var watchEventKeys: [String] {
        let raw = watchKeys.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw == "none" || raw == "off" || raw == "-" { return [] }
        let keys = watchKeys
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
        return keys.isEmpty ? [Self.groupWatchKey] : keys
    }

    /// The command the streamer actually runs. Lark's `event consume` connects to
    /// the local event-bus daemon (starting it if needed) and prints one JSON
    /// object per line, so it is a long-lived subscriber, not a poll loop.
    var resolvedEventCommand: String {
        let explicit = eventCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEventStreamDisabled { return "" }
        if !explicit.isEmpty { return explicit }

        guard provider.lowercased() == "lark" else { return "" }
        return eventConsumeCommand(for: "im.message.receive_v1")
    }

    /// Every child the watchdog runs: the message command plus one per watched
    /// key. A key already covered by the configured command is skipped, otherwise
    /// two consumers of the same key would report every event twice.
    var resolvedEventCommands: [String] {
        let primary = resolvedEventCommand
        var commands = primary.isEmpty ? [] : [primary]
        guard !isEventStreamDisabled, provider.lowercased() == "lark" else {
            return commands
        }
        for key in watchEventKeys where !primary.contains(key) {
            commands.append(eventConsumeCommand(for: key))
        }
        return commands
    }

    private func eventConsumeCommand(for key: String) -> String {
        let cli = cliPath.isEmpty ? "lark-cli" : cliPath
        var parts = [PiLauncher.shellQuote(cli), "event", "consume", key]
        // Every IM event key is bot-scoped (`event list` shows `bot` for
        // im.message.receive_v1 and the chat-membership keys), and `lark-cli`
        // defaults to the signed-in *user* identity, which it then rejects with
        // "this command only supports: bot". A bot that is not in the chat sees
        // nothing, so this is the identity that matches the subscription.
        parts.append(contentsOf: ["--as", "bot"])
        // `--profile` is a global flag: appending it keeps the event key next to
        // `consume`, where `lark-cli` expects it.
        if !appName.isEmpty {
            parts.append(contentsOf: ["--profile", PiLauncher.shellQuote(appName)])
        }
        return parts.joined(separator: " ")
    }

    var providerDisplayName: String {
        switch provider.lowercased() {
        case "lark": return "Lark"
        case "slack": return "Slack"
        default:
            return provider.isEmpty
                ? "IM"
                : provider.prefix(1).uppercased() + provider.dropFirst()
        }
    }

    var accountDescription: String {
        var parts: [String] = []
        if !appName.isEmpty { parts.append(appName) }
        if !userLabel.isEmpty { parts.append(userLabel) }
        if !userID.isEmpty { parts.append(userID) }
        return parts.joined(separator: " · ")
    }
}

/// A Chrome-style profile: a named, ordered set of tabs. `im` is nil for a
/// workspace profile and non-nil for an IM profile.
struct OverlayProfile {
    var name: String
    var tabs: [ProfileTab]
    var im: ImAccount? = nil

    var isIm: Bool { im != nil }
}

/// Stores named profiles in `~/.config/pi-overlay/profiles.conf`, next to the
/// legacy `tabs.conf`:
///
///     # pi-overlay: profiles. Each [name] section lists its tabs.
///     # '*' marks the active tab; 'active' names the profile opened on launch.
///     active = daily
///
///     [daily]
///     * /Users/me/code/project-a	/Users/me/.pi/.../session.jsonl
///       /Users/me/code/project-b
///
///     [Lark · jr · Abdul Mateen]
///     provider = lark
///     cli = /opt/homebrew/bin/lark-cli
///     user = Abdul Mateen
///     event = lark-cli event consume im.message.receive_v1 --profile jr
///     watch = im.chat.member.bot.added_v1
///     root = ~/Work/Glints/Lark
///     * /Users/me/code/lark-work
///
/// The optional IM keys make a profile an IM profile; its tabs are parsed from
/// the same lines as every other profile. `event` is the shell command the
/// profile's event streamer runs when the profile is first selected, `watch`
/// lists extra event keys and `root` is where a newly joined chat gets a folder.
final class ProfileStore {
    static let defaultName = "default"

    struct Loaded {
        let active: String
        let profiles: [OverlayProfile]
    }

    let url: URL
    private var lastWritten: String?

    init() {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_PROFILES"],
           !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            return
        }
        // A preview run seeds fake tabs and profiles (see `renderPreview`). Give it
        // a scratch file so no render can reach the real profiles.
        if Self.isPreviewRun {
            url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("pi-overlay-preview-profiles.conf")
            return
        }
        url = TabStore.configDirectory().appendingPathComponent("profiles.conf")
    }

    /// `PI_OVERLAY_PREVIEW` runs render one PNG and exit; they never own user state.
    static var isPreviewRun: Bool {
        ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW"] != nil
    }

    func load() -> Loaded {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return Loaded(active: Self.defaultName, profiles: [])
        }

        var active = Self.defaultName
        var profiles: [OverlayProfile] = []
        var current: Int?

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("["), line.hasSuffix("]"), line.count > 2 {
                let name = String(line.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                if let index = profiles.firstIndex(where: { $0.name == name }) {
                    current = index
                } else {
                    profiles.append(OverlayProfile(name: name, tabs: []))
                    current = profiles.count - 1
                }
                continue
            }

            if let equals = line.firstIndex(of: ":"),
               String(line[..<equals]).trimmingCharacters(in: .whitespaces).lowercased() == "active" {
                let value = String(line[line.index(after: equals)...])
                    .trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { active = value }
                continue
            }

            // Section metadata for IM profiles. Unknown keys fall through so a
            // tab path containing '=' is still a tab path.
            if let equals = line.firstIndex(of: "=") {
                let key = String(line[..<equals])
                    .trimmingCharacters(in: .whitespaces)
                    .lowercased()
                let value = String(line[line.index(after: equals)...])
                    .trimmingCharacters(in: .whitespaces)

                if key == "active" {
                    if !value.isEmpty { active = value }
                    continue
                }

                if let index = current {
                    switch key {
                    case "provider", "cli", "cli_path", "user", "user_label", "user_id",
                         "app", "app_id", "event", "event_command", "stream",
                         "watch", "watch_keys", "root", "root_path", "sync", "sync_threads",
                         "sessions", "session_unit", "bot", "bot_id",
                         "investigate", "auto_investigate":
                        var account = profiles[index].im ?? ImAccount()
                        switch key {
                        case "provider":
                            account.provider = value.isEmpty ? "lark" : value
                        case "cli", "cli_path":
                            account.cliPath = (value as NSString).expandingTildeInPath
                        case "event", "event_command", "stream":
                            // A command, not a path: keep it verbatim so `~` and
                            // `$HOME` are expanded by the login shell that runs it.
                            account.eventCommand = value
                        case "watch", "watch_keys":
                            account.watchKeys = value
                        case "root", "root_path":
                            account.rootPath = (value as NSString).expandingTildeInPath
                        case "sync", "sync_threads":
                            account.syncLimit = value
                        case "sessions", "session_unit":
                            account.sessionsMode = value
                        case "bot", "bot_id":
                            account.botID = value
                        case "investigate", "auto_investigate":
                            account.autoInvestigate = ["on", "true", "1", "yes"]
                                .contains(value.lowercased())
                        case "user", "user_label":
                            account.userLabel = value
                        case "user_id":
                            account.userID = value
                        case "app":
                            account.appName = value
                        case "app_id":
                            account.appID = value
                        default:
                            break
                        }
                        profiles[index].im = account
                        continue
                    default:
                        break
                    }
                }
            }

            var tabLine = line
            var tabActive = false
            if tabLine.hasPrefix("*") {
                tabActive = true
                tabLine = String(tabLine.dropFirst()).trimmingCharacters(in: .whitespaces)
            }

            var rawSession: String?
            var tabFlags = ""
            if let separator = tabLine.firstIndex(of: "\t") {
                let suffix = String(tabLine[tabLine.index(after: separator)...])
                // Columns after the path: session file, then comma-separated flags.
                // An empty session column keeps the flags in the third column.
                let columns = suffix
                    .split(separator: "\t", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                rawSession = columns.first.flatMap { $0.isEmpty ? nil : $0 }
                tabFlags = columns.dropFirst().joined(separator: ",").lowercased()
                tabLine = String(tabLine[..<separator]).trimmingCharacters(in: .whitespaces)
            }
            guard !tabLine.isEmpty else { continue }

            // `ssh://host/abs/path` is a remote tab; anything else is local and
            // keeps the historical `~` expansion.
            let location = TabLocationCodec.decode(tabLine)
            guard !location.path.isEmpty else { continue }
            let session = rawSession.map { value -> String in
                location.host == nil ? (value as NSString).expandingTildeInPath : value
            }

            if current == nil {
                profiles.append(OverlayProfile(name: Self.defaultName, tabs: []))
                current = profiles.count - 1
            }
            guard let index = current else { continue }
            profiles[index].tabs.append(ProfileTab(
                path: TabLocationCodec.encode(host: location.host, path: location.path),
                active: tabActive,
                session: session,
                parallelSessions: tabFlags.contains("parallel")
            ))
        }

        guard !profiles.isEmpty else {
            return Loaded(active: Self.defaultName, profiles: [])
        }
        if !profiles.contains(where: { $0.name == active }) {
            active = profiles[0].name
        }
        return Loaded(active: active, profiles: profiles)
    }

    @discardableResult
    func save(active: String, profiles: [OverlayProfile]) -> Bool {
        let text = render(active: active, profiles: profiles)
        guard text != lastWritten else { return true }

        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Write through symlinks so a dotfiles-managed file keeps working.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let isSymlink = (attributes?[.type] as? FileAttributeType) == .typeSymbolicLink

        // Keep one previous generation before replacing the file. A clobbered
        // in-memory list (or a preview seed) must never be able to erase saved
        // profiles without a copy to restore from.
        if let existing = try? String(contentsOf: url, encoding: .utf8),
           existing != text {
            try? existing.write(
                to: url.appendingPathExtension("bak"),
                atomically: true,
                encoding: .utf8
            )
        }

        do {
            if isSymlink {
                try text.write(to: url, atomically: false, encoding: .utf8)
            } else {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            lastWritten = text
            return true
        } catch {
            debugLog("profiles.conf write failed: \(error.localizedDescription)")
            return false
        }
    }

    private func render(active: String, profiles: [OverlayProfile]) -> String {
        var lines = [
            "# pi-overlay: profiles. Each [name] section lists its tabs.",
            "# '*' marks the active tab; 'active' names the profile opened on launch.",
            "active = \(active)",
            "",
        ]
        for profile in profiles {
            lines.append("[\(profile.name)]")
            if let im = profile.im {
                lines.append("provider = \(im.provider)")
                if !im.cliPath.isEmpty { lines.append("cli = \(im.cliPath)") }
                if !im.userLabel.isEmpty { lines.append("user = \(im.userLabel)") }
                if !im.userID.isEmpty { lines.append("user_id = \(im.userID)") }
                if !im.appName.isEmpty { lines.append("app = \(im.appName)") }
                if !im.appID.isEmpty { lines.append("app_id = \(im.appID)") }
                if !im.eventCommand.isEmpty { lines.append("event = \(im.eventCommand)") }
                if !im.watchKeys.isEmpty { lines.append("watch = \(im.watchKeys)") }
                if !im.rootPath.isEmpty { lines.append("root = \(im.rootPath)") }
                if !im.syncLimit.isEmpty { lines.append("sync = \(im.syncLimit)") }
                if !im.sessionsMode.isEmpty { lines.append("sessions = \(im.sessionsMode)") }
                if !im.botID.isEmpty { lines.append("bot = \(im.botID)") }
                if im.autoInvestigate { lines.append("investigate = on") }
                lines.append("")
            }
            for tab in profile.tabs {
                let marker = tab.active ? "* " : "  "
                var line = marker + tab.path
                if tab.parallelSessions {
                    line += "\t" + (tab.session ?? "") + "\tparallel"
                } else if let session = tab.session {
                    line += "\t" + session
                }
                lines.append(line)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// One profile from the short-lived IM-only format. The first IM build stored
/// chat accounts in `im-profiles.conf`; they are imported into `profiles.conf`
/// once and the old file is renamed so it is not imported twice.
struct LegacyImProfile {
    let name: String
    let provider: String
    let cliPath: String
    let userID: String
    let userLabel: String
    let appID: String
    let appName: String
}

final class LegacyImProfileStore {
    let url: URL

    init() {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_IM_PROFILES"],
           !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            return
        }
        // Previews must not archive the user's legacy file as a side effect.
        if ProfileStore.isPreviewRun {
            url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("pi-overlay-preview-im-profiles.conf")
            return
        }
        url = TabStore.configDirectory().appendingPathComponent("im-profiles.conf")
    }

    func exists() -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func load() -> [LegacyImProfile] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var profiles: [LegacyImProfile] = []
        var values: [String: String] = [:]
        var section: String?

        func flush() {
            guard let name = section, !name.isEmpty else { return }
            let cli = values["cli"] ?? values["cli_path"] ?? ""
            let user = values["user"] ?? values["user_label"] ?? ""
            guard !cli.isEmpty, !user.isEmpty else { return }
            guard !profiles.contains(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) else { return }
            profiles.append(LegacyImProfile(
                name: name,
                provider: values["provider"] ?? "lark",
                cliPath: (cli as NSString).expandingTildeInPath,
                userID: values["user_id"] ?? "",
                userLabel: user,
                appID: values["app_id"] ?? "",
                appName: values["app"] ?? ""
            ))
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("["), line.hasSuffix("]"), line.count > 2 {
                flush()
                section = String(line.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                values = [:]
                continue
            }

            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = String(line[line.index(after: equals)...])
                .trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        flush()
        return profiles
    }

    /// Keep the old file for reference, but make sure it is not imported again.
    func archive() {
        let destination = url.appendingPathExtension("migrated")
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            debugLog("legacy im-profiles.conf archived to \(destination.path)")
        } catch {
            debugLog("could not archive legacy im-profiles.conf: \(error.localizedDescription)")
        }
    }
}

/// One account declared by a Lark CLI config. `~/.lark-cli/config.json` lists
/// apps, and each app has the users that signed in to it.
struct LarkUserProfile {
    let appName: String
    let appID: String
    let userID: String
    let userName: String

    var userLabel: String {
        userID.isEmpty ? userName : (userName.isEmpty ? userID : userName)
    }

    var appLabel: String {
        appName.isEmpty ? appID : appName
    }

    /// Shown in the dialog's combo box.
    var displayName: String {
        var parts = [userLabel]
        if !appLabel.isEmpty { parts.append(appLabel) }
        if !userID.isEmpty { parts.append(userID) }
        return parts.joined(separator: " · ")
    }

    /// Default profile name, e.g. "Lark · jr · Abdul Mateen".
    var profileName: String {
        var parts = ["Lark"]
        if !appLabel.isEmpty { parts.append(appLabel) }
        if !userLabel.isEmpty { parts.append(userLabel) }
        return parts.joined(separator: " · ")
    }
}

/// Reads the accounts already signed in to the Lark CLI. The CLI keeps its
/// state in `~/.lark-cli/config.json`; older/newer layouts under
/// `~/.config/lark-cli` are checked too, and PI_OVERLAY_LARK_CONFIG overrides.
enum LarkProfileScanner {
    static func configURLs() -> [URL] {
        var urls: [URL] = []
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_LARK_CONFIG"],
           !override.isEmpty {
            urls.append(URL(fileURLWithPath: (override as NSString).expandingTildeInPath))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        urls.append(home.appendingPathComponent(".lark-cli/config.json"))
        let configHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? home.appendingPathComponent(".config")
        urls.append(configHome.appendingPathComponent("lark-cli/config.json"))
        urls.append(configHome.appendingPathComponent("lark/config.json"))

        var seen = Set<String>()
        return urls.filter { url in
            let path = url.standardizedFileURL.path
            guard !seen.contains(path) else { return false }
            seen.insert(path)
            return FileManager.default.fileExists(atPath: path)
        }
    }

    static func configuredProfiles() -> (profiles: [LarkUserProfile], configPaths: [String]) {
        var profiles: [LarkUserProfile] = []
        var paths: [String] = []
        var seen = Set<String>()

        for url in configURLs() {
            paths.append((url.path as NSString).abbreviatingWithTildeInPath)
            for profile in loadProfiles(from: url) {
                let key = "\(profile.appID)|\(profile.userID)|\(profile.userName)|\(profile.appName)"
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                profiles.append(profile)
            }
        }
        return (profiles, paths)
    }

    static func loadProfiles(from url: URL) -> [LarkUserProfile] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return [] }

        func text(_ value: Any?) -> String {
            (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        var result: [LarkUserProfile] = []

        func appendUser(app: [String: Any], user: [String: Any]) {
            let userID = text(user["userOpenId"]).isEmpty
                ? text(user["openId"])
                : text(user["userOpenId"])
            let userName = text(user["userName"])
            let appName = text(app["name"])
            let appID = text(app["appId"])
            guard !userID.isEmpty || !userName.isEmpty else { return }
            result.append(LarkUserProfile(
                appName: appName,
                appID: appID,
                userID: userID,
                userName: userName
            ))
        }

        if let apps = root["apps"] as? [[String: Any]] {
            for app in apps {
                if let users = app["users"] as? [[String: Any]] {
                    for user in users { appendUser(app: app, user: user) }
                }
            }
        }
        // A config with a single app may put users at the root.
        if let users = root["users"] as? [[String: Any]] {
            for user in users { appendUser(app: root, user: user) }
        }
        return result
    }

    /// `lark-cli` as found on PATH, then the usual Homebrew locations.
    static func resolveCLI() -> String {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_LARK_CLI"],
           !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }

        let names = ["lark-cli", "lark"]
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let fixed = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("go/bin").path,
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin").path,
        ]
        for directory in pathDirs + fixed {
            for name in names {
                let path = (directory as NSString).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            }
        }
        return "lark-cli"
    }
}

// ---------------------------------------------------------------------------
// IM event streamer
// ---------------------------------------------------------------------------

/// Field access for the two shapes Lark events arrive in. `im.message.receive_v1`
/// is flattened to the top level (`type`, `chat_id`, `content`, `sender_id`);
/// chat/membership events keep the raw envelope (`header.event_type` plus a
/// nested `event` object), and a hand-written bridge may send a plain
/// `{"event":"message","text":"…"}`. Everything downstream reads events through
/// these helpers instead of casting the record itself.
enum ImEventPayload {
    /// The event key, whatever the shape: `message`, `im.message.receive_v1`, …
    static func kind(from event: [String: Any]) -> String {
        if let kind = event["event"] as? String { return kind }
        if let type = event["type"] as? String { return type }
        if let header = event["header"] as? [String: Any],
           let type = header["event_type"] as? String { return type }
        if let nested = event["event"] as? [String: Any],
           let type = nested["type"] as? String { return type }
        return "unknown"
    }

    /// The raw-envelope body, when the key uses one.
    static func body(from event: [String: Any]) -> [String: Any]?
    {
        event["event"] as? [String: Any]
    }

    /// First non-empty string for `keys`, at the top level or inside the envelope.
    private static func string(_ keys: [String], in event: [String: Any]) -> String {
        for source in [event, body(from: event) ?? [:]] {
            for key in keys {
                guard let value = source[key] as? String else { continue }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    /// Best-effort message body, for the prompt prefill.
    static func messageText(from event: [String: Any]) -> String {
        string(["text", "message", "content", "body"], in: event)
    }

    /// Sender open id (`ou_…`) when the event carries one. Used to ignore the
    /// account's own messages, which would otherwise come back as prompts.
    static func senderID(from event: [String: Any]) -> String {
        string(["sender_id", "sender"], in: event)
    }

    /// A chat the bot was just added to: `(chat id, display name)`.
    static func chatAddition(from event: [String: Any]) -> (chatID: String, name: String)? {
        let chatID = string(["chat_id"], in: event)
        guard !chatID.isEmpty else { return nil }
        var name = string(["name", "chat_name", "chat_title"], in: event)
        if name.isEmpty { name = localizedName(from: event) }
        // An empty name is returned as empty, not replaced by the chat id: the caller
        // resolves the real name (`im chats get`) and only falls back to the profile
        // folder when there is none. Substituting the id here made the folder
        // `oc_…` — or, for an already root-mapped chat, kept it at the root and then
        // reported "tab exists" with no tab to show.
        if name == chatID { name = "" }
        return (chatID, name)
    }

    /// Groups can carry translated names; English first, then whatever exists.
    private static func localizedName(from event: [String: Any]) -> String {
        guard let names = (body(from: event) ?? event)["i18n_names"] as? [String: Any] else {
            return ""
        }
        for key in ["en_us", "zh_cn", "ja_jp"] {
            if let value = names[key] as? String,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return ""
    }

    /// A folder name for a chat: the group name, minus anything a path or the
    /// profiles file cannot carry. Falls back to the chat id when the event has no
    /// usable name.
    static func directoryName(for name: String, chatID: String) -> String {
        let sanitized = name
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        // A path separator or a colon in a chat name would create extra folders or
        // confuse the tab label, so each becomes the separator the overlay uses
        // between title parts.
        var cleaned = sanitized
            .components(separatedBy: CharacterSet(charactersIn: "/\\:"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " - ")
        // A leading dot would hide the folder; a leading dash looks like a flag.
        while cleaned.hasPrefix(".") || cleaned.hasPrefix("-") {
            cleaned.removeFirst()
        }
        cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty {
            let suffix = chatID.suffix(6)
            cleaned = suffix.isEmpty ? "chat" : "chat-\(suffix)"
        }
        return cleaned
    }

    /// One conversation a message belongs to.
    ///
    /// `unit == .messages`: every top-level message is its own conversation (a
    /// monitoring channel posts standalone cards, and each is worth a session), and
    /// a reply joins the conversation of the message it answers.
    ///
    /// `unit == .threads`: only messages carrying a `thread_id` count — in a group a
    /// thread is created by replying, so the announcing event is the reply.
    ///
    /// The `key` is the identity used for deduplication: the thread id when the
    /// message is in one, else the root message id, else its own id.
    static func conversation(
        from event: [String: Any],
        unit: ImAccount.SessionUnit,
        fallbackChatID: String = "",
        mentioned: Bool = false
    ) -> (
        chatID: String,
        threadID: String,
        rootID: String,
        messageID: String,
        key: String,
        chatName: String,
        text: String,
        mentions: [String]
    )? {
        var chatID = string(["chat_id"], in: event)
        // A `+chat-messages-list` record is fetched per channel, so the caller knows
        // the chat even when the record omits it.
        if chatID.isEmpty { chatID = fallbackChatID }
        guard !chatID.isEmpty else { return nil }

        let threadID = string(["thread_id"], in: event)
        // In `threads` mode a plain message is not a conversation — unless the bot is
        // mentioned, which is a direct request to this account and always deserves one.
        if unit == .threads, threadID.isEmpty, !mentioned { return nil }

        let messageID = string(["message_id", "id"], in: event)
        guard !messageID.isEmpty else { return nil }

        let rootID = string(["root_id"], in: event)
        let isReply = !rootID.isEmpty && rootID != messageID
        // A reply is identified by its root, so every reply in a conversation lands
        // in the same session; a top-level message is identified by itself.
        let key = isReply ? rootID : messageID

        return (
            chatID,
            threadID,
            isReply ? rootID : "",
            messageID,
            key,
            string(["chat_name", "chat_title"], in: event),
            messageText(from: event),
            mentionNames(from: event)
        )
    }

    /// Open ids of the mentioned accounts (`mentions[].id`), which is how a mention of
    /// this bot is recognised: the bot's own id comes from the chat's bot list
    /// (`app_id` → `member_id`).
    static func mentionIDs(from event: [String: Any]) -> [String] {
        var ids: [String] = []
        for source in [event, body(from: event) ?? [:]] {
            guard let mentions = source["mentions"] as? [[String: Any]] else { continue }
            for mention in mentions {
                if let id = mention["id"] as? String, !id.isEmpty { ids.append(id) }
            }
        }
        return ids
    }

    /// `@`-prefixed spellings of the event's mentions. Lark renders them either as
    /// the raw key (`@_user_1`) or already resolved (`@Ying Cong Seah`), and both
    /// are noise in a session name.
    static func mentionNames(from event: [String: Any]) -> [String] {
        var names: [String] = []
        for source in [event, body(from: event) ?? [:]] {
            guard let mentions = source["mentions"] as? [[String: Any]] else { continue }
            for mention in mentions {
                if let key = mention["key"] as? String, !key.isEmpty { names.append(key) }
                if let name = mention["name"] as? String, !name.isEmpty { names.append(name) }
            }
        }
        return names
    }

    /// Session display name for a thread: what the first message says, cleaned for
    /// a filename-sized label, or the thread id when nothing usable is left.
    ///
    /// Lark hands `content` over already rendered, which means markup — `<file
    /// key="…">`, `<calendar_share …>`, `<p>` — plus mentions inlined as `@_user_1`
    /// or `@Ying Cong Seah`. Pasting that straight into a session name is what made
    /// synced titles look malformed, so tags become `[file]`-style labels, HTML is
    /// stripped, entities are decoded and mentions are dropped.
    static func sessionTitle(
        from text: String,
        mentions: [String] = [],
        threadID: String
    ) -> String {
        var value = text

        value = value.replacingOccurrences(
            of: "(?s)<at\\b[^>]*>.*?</at>",
            with: " ",
            options: .regularExpression
        )
        for mention in mentions where !mention.isEmpty {
            value = value.replacingOccurrences(of: "@" + mention, with: " ", options: .literal)
            value = value.replacingOccurrences(of: mention, with: " ", options: .literal)
        }
        value = value.replacingOccurrences(of: "@_user_\\d+", with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: "@_all", with: " ", options: .literal)

        // Cards and calendar shares carry their subject in an attribute; that reads
        // far better than the body underneath it.
        value = value.replacingOccurrences(
            of: #"<[a-z_]+[^>]*\btitle="([^"]+)"[^>]*>"#,
            with: " $1 ",
            options: .regularExpression
        )

        // Rich message placeholders keep a readable word so an attachment-only
        // message is still identifiable. A file that carries its name reads better
        // than "[file]".
        value = value.replacingOccurrences(
            of: #"<(file|image|audio|video|media|sticker)\b[^>]*\bname="([^"]+)"[^>]*>"#,
            with: " $2 ",
            options: .regularExpression
        )
        for label in ["file", "image", "audio", "video", "media", "sticker"] {
            value = value.replacingOccurrences(
                of: "<\(label)\\b[^>]*>",
                with: " [\(label)] ",
                options: .regularExpression
            )
        }
        value = value.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        for (entity, replacement) in [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
        ] {
            value = value.replacingOccurrences(of: entity, with: replacement, options: .literal)
        }

        // A card or post keeps its subject on the first line and its body below, so
        // the title is the first line rather than the whole message run together.
        if let firstLine = value
            .split(whereSeparator: { $0.isNewline })
            .map(String.init)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            value = firstLine
        }
        value = value.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tags and mentions leave dangling separators behind ("- , :").
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "-–—:;,|/·. "))

        guard !value.isEmpty else {
            let suffix = threadID.suffix(6)
            return suffix.isEmpty ? "Thread" : "Thread \(suffix)"
        }

        let limit = 60
        guard value.count > limit else { return value }
        let cut = value.prefix(limit)
        // Prefer a word boundary; a hard cut mid-word reads like corruption.
        if let space = cut.lastIndex(of: " "),
           cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            return String(cut[..<space]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return String(cut) + "…"
    }

    /// `im.chat.member.bot.added_v1` / `bot_added` style keys.
    static func isGroupAddition(_ kind: String) -> Bool {
        kind == ImAccount.groupWatchKey || kind == "bot_added" || kind == "chat_added"
    }
}

/// One-shot IM CLI calls (thread sync). The long-lived event stream has its own
/// child in `ImEventChild`; these are short requests that run to completion, so
/// they use a timeout instead of a pipe handler. Output goes to temp files rather
/// than pipes: a chat history dump can exceed a pipe buffer, and reading the pipe
/// only after `waitUntilExit` would deadlock.
enum ImCLI {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        /// lark-cli reports throttling as a retryable `"subtype": "rate_limit"`.
        var isRateLimited: Bool {
            stderr.contains("rate_limit") || stderr.contains("HTTP 429")
        }
    }

    static func run(_ command: String, timeout: TimeInterval = 30) -> Result {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        let outURL = directory.appendingPathComponent("pi-overlay-im-\(UUID().uuidString).out")
        let errURL = directory.appendingPathComponent("pi-overlay-im-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return Result(status: -1, stdout: "", stderr: "could not open capture files")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.environment = PiEnvironment.loginShell()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            usleep(50_000)
        }
        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
        }
        process.waitUntilExit()

        func text(_ url: URL) -> String {
            (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        return Result(
            status: timedOut ? -2 : process.terminationStatus,
            stdout: text(outURL),
            stderr: timedOut ? "timed out after \(Int(timeout))s" : text(errURL)
        )
    }
}

/// One event-command child: a long-lived subscriber, not a poll loop.
///
/// `lark-cli event consume` attaches to the local event-bus daemon and holds that
/// subscription, so each command must exist at most once per profile — a second
/// copy would deliver every event twice. Hence `start()` refuses to launch twice.
final class ImEventChild {
    let profileName: String
    let command: String

    private let account: ImAccount

    private(set) var isRunning = false
    private(set) var pid: Int32 = 0
    private(set) var eventCount = 0
    private(set) var lastEventAt: Date?
    /// Last stdout line that was not JSON, or the last message preview. Chat
    /// CLIs narrate progress on the same pipe, so this is worth keeping.
    private(set) var lastLine: String?
    /// "stopped", "exited 1" or a launch error. Shown in the profile tooltip.
    private(set) var exitReason: String?
    /// One line of the child's last complaint (`--as bot` missing, bad scope, …).
    /// "exited 2" on its own tells nobody what to fix.
    private(set) var lastErrorLine: String?

    var onEvent: (([String: Any]) -> Void)?
    var onExit: ((Int32) -> Void)?

    /// Recreated per `start()`: a `Process` can only be run once, and a streamer
    /// that outlived its child has to be able to start again.
    private var process: Process?
    private var stdoutPipe = Pipe()
    private var stderrPipe = Pipe()
    private var stdinPipe = Pipe()
    /// NDJSON accumulator, touched only on `bufferQueue`.
    private var buffer = Data()
    private let bufferQueue = DispatchQueue(label: "pi-overlay.im-stream")
    /// Set by `stop()` so the termination handler can tell a deliberate stop
    /// from the child dying on its own.
    private var isStopping = false
    /// Closing an already-closed `FileHandle` raises an ObjC exception Swift
    /// cannot catch, so stdin is closed at most once.
    private var isStdinClosed = false

    init(profileName: String, command: String, account: ImAccount) {
        self.profileName = profileName
        self.command = command
        self.account = account
    }

    /// Human-readable state for one child.
    var statusLine: String {
        var line: String
        if isRunning {
            line = "running (pid \(pid))"
        } else if let exitReason {
            line = exitReason
        } else {
            line = "not started"
        }
        if !isRunning, let lastErrorLine { line += " — \(lastErrorLine)" }
        return line
    }

    /// Keeps a one-line reason from stderr. `lark-cli` prints a pretty JSON error
    /// object there, so the `message` field is worth more than the first line.
    private func recordStderr(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var reason = ""
        if let key = trimmed.range(of: "\"message\"") {
            let rest = trimmed[key.upperBound...]
            if let open = rest.firstIndex(of: "\""),
               let close = rest[rest.index(after: open)...].firstIndex(of: "\"") {
                reason = String(rest[rest.index(after: open)..<close])
            }
        }
        if reason.isEmpty {
            reason = trimmed.split(separator: "\n").first.map(String.init) ?? trimmed
        }
        lastErrorLine = String(reason.prefix(140))
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard !command.isEmpty else {
            exitReason = "no event command configured"
            return false
        }

        // A login shell resolves `lark-cli` on the user's PATH; a Finder-launched
        // app starts with a minimal one. Running through zsh also means the
        // command may be a pipeline or use `~`/`$HOME`.
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        self.stdinPipe = stdinPipe

        let process = Process()
        self.process = process
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        var environment = PiEnvironment.loginShell()
        environment["PI_OVERLAY_IM_PROFILE"] = profileName
        environment["PI_OVERLAY_IM_PROVIDER"] = account.provider
        if !account.userLabel.isEmpty {
            environment["PI_OVERLAY_IM_USER"] = account.userLabel
        }
        if !account.userID.isEmpty {
            environment["PI_OVERLAY_IM_USER_ID"] = account.userID
        }
        if !account.appName.isEmpty {
            environment["PI_OVERLAY_IM_APP"] = account.appName
        }
        if !account.appID.isEmpty {
            environment["PI_OVERLAY_IM_APP_ID"] = account.appID
        }
        if !account.cliPath.isEmpty {
            environment["PI_OVERLAY_IM_CLI"] = account.cliPath
        }
        process.environment = environment

        isStopping = false
        exitReason = nil
        lastErrorLine = nil
        buffer.removeAll(keepingCapacity: true)
        isStdinClosed = false

        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                // A restarted streamer already owns newer pipes; only clear the
                // state of the child this handler belongs to.
                guard self.process === proc else { return }
                self.isRunning = false
                proc.standardOutput.map { ($0 as? Pipe)?.fileHandleForReading.readabilityHandler = nil }
                proc.standardError.map { ($0 as? Pipe)?.fileHandleForReading.readabilityHandler = nil }
                self.exitReason = self.isStopping ? "stopped" : "exited \(status)"
                self.onExit?(status)
            }
        }

        do {
            try process.run()
        } catch {
            exitReason = "launch failed: \(error.localizedDescription)"
            debugLog("im stream launch failed profile=\(profileName): \(error.localizedDescription)")
            return false
        }

        isRunning = true
        pid = process.processIdentifier

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.bufferQueue.async { [weak self] in
                self?.consume(data)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            debugLog("im stream stderr profile=\(self?.profileName ?? ""): \(trimmed)")
            // `lastErrorLine` is read on the main queue (profile tooltip).
            DispatchQueue.main.async { self?.recordStderr(trimmed) }
        }

        debugLog("im stream launched profile=\(profileName) pid=\(pid)")
        return true
    }

    func stop() {
        guard isRunning, let process else { return }
        isStopping = true
        // Closing stdin is the polite stop: a consumer loop that watches for EOF
        // exits on its own and closes the socket it owns. SIGTERM is the fallback
        // for commands that ignore it.
        if !isStdinClosed {
            // Closing an already-closed FileHandle raises an ObjC exception Swift
            // cannot catch, so this happens at most once.
            try? stdinPipe.fileHandleForWriting.close()
            isStdinClosed = true
        }
        let proc = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if proc.isRunning { proc.terminate() }
        }
        debugLog("im stream stopping profile=\(profileName) pid=\(pid)")
    }

    /// Splits the NDJSON stream on newlines and hands each object to `onEvent`.
    private func consume(_ data: Data) {
        buffer.append(data)
        // A command that prints without newlines must not grow this forever.
        if buffer.count > 1 << 20 {
            buffer.removeAll(keepingCapacity: true)
            return
        }

        while let index = buffer.firstIndex(of: 0x0A) {
            let lineData = Data(buffer[buffer.startIndex..<index])
            buffer.removeSubrange(buffer.startIndex...index)
            guard let text = String(data: lineData, encoding: .utf8) else { continue }
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            guard let json = line.data(using: .utf8),
                  let event = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
            else {
                // Not every line is an event: `lark-cli` prints ready/exit markers
                // unless `--quiet` is passed, and those are worth keeping.
                DispatchQueue.main.async { [weak self] in
                    self?.lastLine = String(line.prefix(200))
                }
                continue
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.eventCount += 1
                self.lastEventAt = Date()
                self.onEvent?(event)
            }
        }
    }
}

/// The watchdog for one IM profile: one `ImEventChild` per event command.
///
/// Lark's `event consume` subscribes to a single EventKey, so watching messages
/// *and* chat membership means two children. They are kept apart rather than
/// merged through a shell (`cmd & cmd & wait`) because two processes writing to
/// one pipe can interleave a JSON line that is longer than a pipe buffer.
final class ImEventStreamer {
    let profileName: String
    let commands: [String]

    private let account: ImAccount
    private var children: [ImEventChild] = []

    var onEvent: (([String: Any]) -> Void)?
    /// Called for one child's exit; the rest usually keep running.
    var onExit: ((String, Int32) -> Void)?

    init(profileName: String, account: ImAccount) {
        self.profileName = profileName
        self.account = account
        self.commands = account.resolvedEventCommands
    }

    var isRunning: Bool { children.contains { $0.isRunning } }
    var runningCount: Int { children.filter { $0.isRunning }.count }
    var totalCount: Int { commands.count }
    var eventCount: Int { children.reduce(0) { $0 + $1.eventCount } }
    var pids: [Int32] { children.filter { $0.isRunning }.map { $0.pid } }

    /// State for the profile tooltip.
    var statusLine: String {
        let running = children.filter { $0.isRunning }
        var line: String
        if !children.isEmpty, running.count == children.count {
            let pids = running.map { "pid \($0.pid)" }.joined(separator: ", ")
            line = "Stream: running (\(pids))"
        } else if !running.isEmpty {
            line = "Stream: \(running.count)/\(children.count) running"
        } else if let failed = children.first(where: { $0.exitReason != nil }) {
            line = "Stream: \(failed.exitReason ?? "")"
            if let detail = failed.lastErrorLine { line += " — \(detail)" }
        } else {
            line = "Stream: not started"
        }
        if eventCount > 0 { line += " · \(eventCount) event(s)" }
        return line
    }

    /// Starts every command that is not already running. A running child is left
    /// alone: it holds a daemon subscription, and a second copy would duplicate
    /// every event. Returns true when at least one child is up.
    @discardableResult
    func start() -> Bool {
        guard !commands.isEmpty else { return false }

        // Match by command so a restarted profile reuses the child that survived
        // (an earlier version of this profile may have had fewer commands).
        var live: [String: ImEventChild] = [:]
        for child in children where child.isRunning {
            live[child.command] = child
        }

        children = commands.map { command in
            if let running = live[command] { return running }
            let child = ImEventChild(
                profileName: profileName,
                command: command,
                account: account
            )
            child.onEvent = { [weak self] event in self?.onEvent?(event) }
            child.onExit = { [weak self] status in self?.onExit?(command, status) }
            _ = child.start()
            return child
        }
        return isRunning
    }

    func stop() {
        for child in children { child.stop() }
        children.removeAll()
    }
}

/// Per-profile chat bookkeeping for IM profiles.
///
/// A chat's tab is a folder (`<root>/<group name>`), and a thread gets a session
/// file inside it. Neither can be re-derived from a message event — the event
/// carries only `chat_id`, and the folder name came from the chat's *name* — so the
/// two mappings are persisted next to profiles.conf:
///
///     { "chats":   { "<profile>": { "<chat_id>": "<folder>" } },
///       "threads": { "<profile>": { "<chat_id>|<thread_id>": "<session>" } } }
///
/// The thread map also makes the session idempotent: a redelivered thread-start
/// event must not create a second empty session.
final class ImChatStore {
    let url: URL
    /// The thread sync makes its API calls off the main queue and then writes here
    /// while live events read the same maps.
    private let lock = NSLock()
    private var chats: [String: [String: String]] = [:]
    private var threads: [String: [String: String]] = [:]
    /// Pagination cursor per chat: a channel can hold years of messages, so one
    /// sync reads a bounded window and the next press continues from here.
    private var cursors: [String: [String: String]] = [:]
    /// session path -> Lark ids it was created from.
    private var sessionMeta: [String: [String: String]] = [:]
    /// profile -> ["id": bot open id, "name": display name].
    private var bots: [String: [String: String]] = [:]

    init() {
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_IM_CHATS"],
           !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        } else if ProfileStore.isPreviewRun {
            // Previews must not touch the user's chat map.
            url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("pi-overlay-preview-im-chats.json")
        } else {
            url = TabStore.configDirectory().appendingPathComponent("im-chats.json")
        }
        load()
    }

    func chatFolder(profile: String, chatID: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let path = chats[profile]?[chatID], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    func setChatFolder(_ folder: URL, profile: String, chatID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard chats[profile]?[chatID] != folder.path else { return }
        chats[profile, default: [:]][chatID] = folder.path
        save()
    }

    func chatCursor(profile: String, chatID: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cursors[profile]?[chatID]
    }

    /// Empty string clears the cursor, so the next sync starts at the newest
    /// message again.
    func setChatCursor(_ token: String, profile: String, chatID: String) {
        lock.lock()
        defer { lock.unlock() }
        if token.isEmpty {
            cursors[profile]?.removeValue(forKey: chatID)
            if cursors[profile]?.isEmpty == true { cursors.removeValue(forKey: profile) }
        } else {
            cursors[profile, default: [:]][chatID] = token
        }
        save()
    }

    /// Saves the Lark ids of many sessions with one file write.
    func setSessionMetas(_ entries: [(path: String, meta: [String: String])]) {
        guard !entries.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for entry in entries where !entry.meta.isEmpty {
            sessionMeta[entry.path] = entry.meta
        }
        save()
    }

    /// Saves many thread sessions with one file write; a first sync of a busy
    /// channel can add hundreds.
    func setThreadSessions(
        _ paths: [(threadID: String, path: String)],
        profile: String,
        chatID: String
    ) {
        guard !paths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for entry in paths {
            threads[profile, default: [:]][threadKey(chatID: chatID, threadID: entry.threadID)] = entry.path
        }
        save()
    }

    /// The chat a folder belongs to, for the sync button: a tab knows its folder,
    /// not its channel.
    func chatID(profile: String, folder: URL) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let target = PiPaths.canonical(folder.path)
        for (chatID, path) in chats[profile] ?? [:] where PiPaths.canonical(path) == target {
            return chatID
        }
        return nil
    }

    /// The bot identity learned for a profile: its open id (what `mentions[].id`
    /// uses) and display name, resolved once from a chat's bot list.
    func bot(profile: String) -> (id: String, name: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = bots[profile], let id = entry["id"], !id.isEmpty else { return nil }
        return (id, entry["name"] ?? "")
    }

    func setBot(profile: String, id: String, name: String) {
        guard !id.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        bots[profile] = ["id": id, "name": name]
        save()
    }

    /// Every chat known for a profile, for one-off lookups that need a chat id.
    func chatIDs(profile: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array((chats[profile] ?? [:]).keys)
    }

    /// The Lark ids a generated session came from, keyed by session file path:
    /// `chat_id`, `thread_id`, `message_id`, `root_id`, `message_link`, `title`.
    func sessionMeta(path: String) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }
        return sessionMeta[path]
    }

    /// Session already recorded for any of `keys` (a thread id and a conversation
    /// root id can both point at the same session).
    func conversationSession(profile: String, chatID: String, keys: [String]) -> String? {
        lock.lock()
        defer { lock.unlock() }
        for key in keys where !key.isEmpty {
            if let path = threads[profile]?[threadKey(chatID: chatID, threadID: key)] {
                return path
            }
        }
        return nil
    }

    /// Records one session under every key it answers to, so a later reply that only
    /// knows the thread id finds what a message-mode root created, and keeps the Lark
    /// ids next to it.
    func setConversationSession(
        _ path: String,
        profile: String,
        chatID: String,
        keys: [String],
        meta: [String: String] = [:]
    ) {
        lock.lock()
        defer { lock.unlock() }
        for key in keys where !key.isEmpty {
            threads[profile, default: [:]][threadKey(chatID: chatID, threadID: key)] = path
        }
        if !meta.isEmpty {
            sessionMeta[path] = meta
        }
        save()
    }

    func setThreadSession(_ path: String, profile: String, chatID: String, threadID: String) {
        lock.lock()
        defer { lock.unlock() }
        threads[profile, default: [:]][threadKey(chatID: chatID, threadID: threadID)] = path
        save()
    }

    private func threadKey(chatID: String, threadID: String) -> String {
        "\(chatID)|\(threadID)"
    }

    private func load() {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return }
        chats = sanitize(root["chats"])
        threads = sanitize(root["threads"])
        cursors = sanitize(root["cursors"])
        sessionMeta = sanitize(root["sessions"])
        bots = sanitize(root["bots"])
    }

    private func sanitize(_ value: Any?) -> [String: [String: String]] {
        guard let root = value as? [String: Any] else { return [:] }
        var result: [String: [String: String]] = [:]
        for (profile, entries) in root {
            guard let map = entries as? [String: String], !map.isEmpty else { continue }
            result[profile] = map
        }
        return result
    }

    private func save() {
        let payload: [String: Any] = [
            "chats": chats, "threads": threads, "cursors": cursors, "sessions": sessionMeta,
            "bots": bots,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            debugLog("im-chats.json write failed: \(error.localizedDescription)")
        }
    }
}

/// A message that is being investigated automatically, remembered until its turn
/// settles so the drafted reply can be offered for confirmation.
struct AutoInvestigation {
    let chatID: String
    let messageID: String
    let inThread: Bool
    let chatName: String
    let startedAt: Date
}

/// Which first token a turn is being timed against.
enum RpcStreamToken {
    case thinking
    case text
}

/// A tool pi is executing right now, for the status pill and the thinking panel.
///
/// RPC streams `tool_execution_start` / `tool_execution_end` with `toolCallId`,
/// `toolName` and the call's `args`; between them the agent is not generating
/// anything, so without this the UI looks frozen for the whole tool call.
struct ToolActivity {
    let callID: String
    let name: String
    let summary: String
    let startedAt: Date

    /// One short line describing the call: the command for `bash`, the path for
    /// read/write/edit, the pattern for a search — trimmed to fit a pill.
    static func describe(name: String, args: [String: Any]?) -> String {
        let keys = ["command", "pattern", "query", "path", "file_path", "url", "title"]
        var raw = ""
        for key in keys {
            if let value = args?[key] as? String, !value.isEmpty { raw = value; break }
        }
        if raw.isEmpty {
            raw = (args ?? [:])
                .compactMap { $0.value as? String }
                .first(where: { !$0.isEmpty }) ?? ""
        }
        let line = raw
            .split(whereSeparator: { $0.isNewline })
            .first
            .map(String.init) ?? raw
        let cleaned = line
            .replacingOccurrences(of: "`", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count <= 60 ? cleaned : String(cleaned.prefix(59)) + "…"
    }
}

/// One step of a turn, in the order pi produced it: reasoning that streamed, or a
/// tool call with its output.
///
/// The TUI shows this as an interleaved transcript. The overlay used to keep only the
/// latest reasoning string and the *currently running* tool, so a turn with two model
/// calls lost the first one's reasoning and every tool's output.
enum TurnSegment {
    case thinking(String)
    case tool(TurnTool)
}

struct TurnTool {
    let callID: String
    let name: String
    /// One-line view of the arguments (command, path, pattern).
    let summary: String
    var output: String
    var isError: Bool
    /// `nil` while the call is still running.
    var duration: TimeInterval?
    let startedAt: Date

    /// The call block the panel shows: `$ command`, then the tail of the output with
    /// a count of what was cut, like the TUI's collapsed tool cards.
    func rendered(maxLines: Int = 12, maxChars: Int = 1400) -> String {
        var header = "**⚙ \(name)"
        if let duration {
            header += String(format: " · %.1fs", duration)
        } else {
            header += " · running"
        }
        if isError { header += " · failed" }
        header += "**"

        var body: [String] = []
        if !summary.isEmpty { body.append("$ " + summary) }
        var lines = output
            .replacingOccurrences(of: "```", with: "'''")
            .split(whereSeparator: { $0.isNewline })
            .map(String.init)
        var dropped = 0
        if lines.count > maxLines {
            dropped = lines.count - maxLines
            lines = Array(lines.suffix(maxLines))
        }
        var text = lines.joined(separator: "\n")
        if text.count > maxChars {
            let cut = text.index(text.endIndex, offsetBy: -maxChars)
            dropped += 1
            text = String(text[cut...])
        }
        if dropped > 0 {
            body.append("… (\(dropped) earlier line\(dropped == 1 ? "" : "s"))")
        }
        if !text.isEmpty {
            body.append(text)
        } else if duration != nil, !isError {
            body.append("_no output_")
        }
        return header + "\n\n```console\n" + body.joined(separator: "\n") + "\n```"
    }

    /// Plain text of a tool result payload (`result.content` / `partialResult.content`).
    static func text(from payload: Any?) -> String {
        guard let object = payload as? [String: Any] else { return "" }
        if let text = object["content"] as? String { return text }
        guard let blocks = object["content"] as? [[String: Any]] else { return "" }
        return blocks.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n")
    }
}

/// One saved pi conversation on disk.
struct PiSessionInfo {
    let path: String
    /// Explicit name from `/name`, when one was set.
    let name: String?
    /// First user message, used as the list label when there is no name.
    let preview: String?
    let modified: Date

    /// Label shown in the Sessions dropdown and the `/session` chooser.
    var displayLabel: String {
        let raw = name ?? preview ?? (path as NSString).lastPathComponent
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (path as NSString).lastPathComponent : trimmed
    }

    /// Compact timestamp in the same format as the Sessions dropdown.
    var timestampLabel: String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(modified) {
            formatter.dateFormat = "HH:mm"
        } else if calendar.isDate(modified, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MMM d"
        } else {
            formatter.dateFormat = "MMM d, yyyy"
        }
        return formatter.string(from: modified)
    }
}

/// Reads pi's on-disk session list for a working directory.
///
/// pi stores sessions in `<agentDir>/sessions/--<encoded-cwd>--/*.jsonl` where
/// the encoding is the absolute cwd with a single leading slash removed and
/// every `/`, `\` and `:` replaced by `-` (see pi's session-manager).
enum PiSessionStore {
    /// `--<encoded-cwd>--`, pi's on-disk grouping name for a project folder.
    static func encodedDirectoryName(for path: String) -> String {
        var stripped = path
        if stripped.hasPrefix("/") { stripped.removeFirst() }
        return "--"
            + stripped.replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "\\", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            + "--"
    }

    /// pi's agent directory: `PI_CODING_AGENT_DIR` when set, else `~/.pi/agent`.
    static func agentDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["PI_CODING_AGENT_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".pi")
            .appendingPathComponent("agent")
    }

    static func directory(for cwd: URL) -> URL {
        let environment = ProcessInfo.processInfo.environment

        if let custom = environment["PI_CODING_AGENT_SESSION_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }

        let resolved = PiPaths.canonical(cwd.path)
        return agentDirectory()
            .appendingPathComponent("sessions")
            .appendingPathComponent(encodedDirectoryName(for: resolved))
    }

    /// Creates an empty, named session for `cwd` in pi's session folder.
    ///
    /// The file is what pi itself would write for a session nobody has talked in
    /// yet: a `version 3` header line plus a `session_info` entry carrying the
    /// display name (see pi's `docs/session-format.md`). pi creates sessions lazily
    /// on the first prompt, so a chat thread needs this placeholder to be pickable
    /// in the Sessions row before anyone continues it. Nothing is sent to a model.
    @discardableResult
    /// Creates an empty, named session. `metadata` is written as a `custom` entry so
    /// the session file itself remembers where it came from (a Lark chat/message) even
    /// if the overlay's own store is lost — pi keeps unknown `custom` entries as
    /// metadata and never puts them in model context.
    static func createEmptySession(
        in cwd: URL,
        name: String,
        metadata: [String: String] = [:]
    ) -> URL? {
        let resolvedCwd = PiPaths.canonical(cwd.path)
        let directory = directory(for: URL(fileURLWithPath: resolvedCwd))
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            debugLog("session create failed dir=\(directory.path): \(error.localizedDescription)")
            return nil
        }

        let now = Date()
        let sessionID = UUID().uuidString.lowercased()
        var lines: [String] = []

        guard let header = jsonLine([
            "type": "session",
            "version": 3,
            "id": sessionID,
            "timestamp": isoTimestamp(now),
            "cwd": resolvedCwd,
        ]) else { return nil }
        lines.append(header)

        // Same sanitiser pi applies to `/name`: newlines collapse to spaces.
        let cleaned = name
            .replacingOccurrences(of: "[\r\n]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var lastEntryID: String?
        if !cleaned.isEmpty,
           let info = jsonLine([
               "type": "session_info",
               "id": String(sessionID.prefix(8)),
               "parentId": NSNull(),
               "timestamp": isoTimestamp(now),
               "name": cleaned,
           ]) {
            lines.append(info)
            lastEntryID = String(sessionID.prefix(8))
        }

        if !metadata.isEmpty, let custom = jsonLine([
            "type": "custom",
            "customType": "pi-overlay.lark",
            "data": metadata,
            "id": String(sessionID.suffix(8)),
            "parentId": lastEntryID ?? NSNull(),
            "timestamp": isoTimestamp(now),
        ]) {
            lines.append(custom)
        }

        // `<timestamp>_<id>.jsonl`, with `:`/`.` replaced so the name is safe and
        // still sorts by time — pi's own naming.
        let stamp = isoTimestamp(now)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let file = directory.appendingPathComponent("\(stamp)_\(sessionID).jsonl")
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch {
            debugLog("session create failed file=\(file.path): \(error.localizedDescription)")
            return nil
        }
        return file
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func jsonLine(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Most recently active sessions first, capped at `limit`.
    static func list(for cwd: URL, limit: Int = 40) -> [PiSessionInfo] {
        let directory = directory(for: cwd)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let files = entries
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { url -> (URL, Date)? in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                return (url, values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)

        return files.compactMap { url, modified in
            guard let summary = summarize(url.path) else { return nil }
            return PiSessionInfo(
                path: url.path,
                name: summary.name,
                preview: summary.preview,
                modified: modified
            )
        }
    }

    /// Reads the newest `session_info` name from the tail and the first user
    /// message from the head, without loading whole (possibly multi-MB) files.
    /// `RemotePiSessionStore` feeds the same parser with fetched head/tail
    /// bytes, so local and remote session rows label sessions identically.
    /// Reads a session file from disk.
    ///
    /// The whole file is streamed instead of sampling head and tail: pi appends a
    /// `session_info` entry wherever `/name` is run, so a session renamed halfway
    /// through a long conversation kept no name at all (both windows missed it) and
    /// the Sessions row fell back to the first prompt. Streaming is bounded by the
    /// file size and only parses lines that look like a name or the first user
    /// message.
    static func summarize(_ path: String) -> (name: String?, preview: String?)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        var name: String?
        var preview: String?
        var carry = Data()
        var scanned = 0
        let chunkSize = 64 * 1024
        /// The first user message is always near the top, so the preview stops
        /// looking after this much of the file.
        let previewWindow = 128 * 1024
        let nameMarker = Data("session_info".utf8)
        let userMarker = Data("\"role\":\"user\"".utf8)

        func consume(_ line: Data) {
            guard !line.isEmpty else { return }
            if line.range(of: nameMarker) != nil, let value = sessionInfoName(line) {
                // Latest wins: the file is append-only and a later entry renames.
                name = value
            }
            guard preview == nil, scanned <= previewWindow,
                  line.range(of: userMarker) != nil,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "message",
                  let message = object["message"] as? [String: Any],
                  message["role"] as? String == "user",
                  let text = messageText(message) else { return }
            preview = text
        }

        while let data = try? handle.read(upToCount: chunkSize), !data.isEmpty {
            scanned += data.count
            carry.append(data)
            while let newline = carry.firstIndex(of: 0x0A) {
                consume(Data(carry[carry.startIndex..<newline]))
                carry.removeSubrange(carry.startIndex...newline)
            }
            // No pi entry is this long; drop a runaway line instead of buffering it.
            if carry.count > 4 * 1024 * 1024 { carry.removeAll(keepingCapacity: true) }
        }
        consume(carry)

        guard scanned > 0 else { return nil }
        return (name, preview.map(condense))
    }

    /// Summarises already-read fragments. Used for remote listings, where the shell
    /// side sends the head, the tail and the last `session_info` line so the gap in
    /// the middle (and long names set there) is not lost.
    static func summarize(
        head: Data,
        tail: Data,
        latestNameLine: Data? = nil
    ) -> (name: String?, preview: String?) {
        // Newest name wins: the explicit line, then the tail, then the head — a
        // chat-thread session is created with its name at the top.
        var name = latestNameLine.flatMap(sessionInfoName)
        if name == nil {
            for line in tail.split(separator: 0x0A).reversed() {
                if let value = sessionInfoName(Data(line)) { name = value; break }
            }
        }
        if name == nil {
            for line in head.split(separator: 0x0A) {
                if let value = sessionInfoName(Data(line)) { name = value; break }
            }
        }

        // Preview: first user message in the head.
        var preview: String?
        for line in head.split(separator: 0x0A) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "message",
                  let message = object["message"] as? [String: Any],
                  message["role"] as? String == "user",
                  let text = messageText(message) else { continue }
            preview = text
            break
        }

        return (name, preview.map(condense))
    }

    /// The display name carried by one JSONL line, when that line is a
    /// `session_info` entry.
    private static func sessionInfoName(_ line: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "session_info",
              let value = object["name"] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func messageText(_ message: [String: Any]) -> String? {
        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let blocks = message["content"] as? [[String: Any]] {
            let joined = blocks
                .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// Single line, short enough for a chip.
    private static func condense(_ text: String) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 48 { return oneLine }
        return String(oneLine.prefix(47)) + "…"
    }
}

/// pi's saved project-trust decisions: `<agentDir>/trust.json`.
///
/// The file is a flat object of canonical absolute paths to `true` / `false`, and
/// the *closest* ancestor entry wins, so trusting a folder also covers its
/// subfolders. Print, JSON and RPC modes cannot show pi's interactive trust
/// prompt, which is the whole reason the overlay needs `/trust`: without a saved
/// decision the project's `.pi` settings, MCP servers, extensions, skills, prompt
/// templates and system-prompt files are skipped.
///
/// pi writes the same file under a lockfile. A plain read-modify-write is used here
/// because the overlay is the only writer while it runs and keeps every other
/// entry intact; a concurrent write from another pi process could still drop this
/// decision, in which case `/trust` can simply be run again.
enum PiTrustStore {
    enum Failure: LocalizedError {
        case invalidStore(String)

        var errorDescription: String? {
            switch self {
            case .invalidStore(let path):
                return "\(path) is not a pi trust store"
            }
        }
    }

    /// `.pi` entries pi only loads for a trusted folder. A bare `.pi` directory is
    /// not one of them.
    private static let protectedResources = [
        "settings.json", "mcp.json", "extensions", "skills", "prompts", "themes",
        "SYSTEM.md", "APPEND_SYSTEM.md",
    ]

    static func url() -> URL {
        PiSessionStore.agentDirectory().appendingPathComponent("trust.json")
    }

    /// Key pi would use: `realpath(cwd)`, so `/tmp/x` and `/private/tmp/x` must not
    /// become two entries. Falls back to the given path, like pi does when the
    /// folder cannot be resolved.
    static func key(for directory: URL) -> String {
        PiPaths.canonical(directory.path)
    }

    /// Closest saved decision for `directory` or one of its parents.
    static func decision(for directory: URL) -> Bool? {
        guard let store = try? load() else { return nil }
        var current = key(for: directory)
        while true {
            if let value = store[current] as? Bool { return value }
            let parent = (current as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == current { return nil }
            current = parent
        }
    }

    static func set(_ trusted: Bool, for directory: URL) throws {
        var store = try load()
        store[key(for: directory)] = trusted
        try save(store)
    }

    /// Which protected resources pi will pick up once the folder is trusted. Used
    /// to answer "nothing to load here" instead of pretending `/trust` did work.
    static func projectResources(in directory: URL) -> [String] {
        let config = directory.appendingPathComponent(".pi")
        var found = protectedResources.compactMap { name -> String? in
            FileManager.default.fileExists(
                atPath: config.appendingPathComponent(name).path
            ) ? ".pi/\(name)" : nil
        }

        // Project skills may sit in `.agents/skills` of this folder or a parent.
        // The user-level ~/.agents/skills is a user resource, never a project one.
        let home = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path
        var current = key(for: directory)
        while true {
            let skills = current + "/.agents/skills"
            if skills != home + "/.agents/skills",
               FileManager.default.fileExists(atPath: skills) {
                found.append((current as NSString).abbreviatingWithTildeInPath + "/.agents/skills")
                break
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == current { break }
            current = parent
        }
        return found
    }

    private static func load() throws -> [String: Any] {
        let path = url()
        guard let data = try? Data(contentsOf: path), !data.isEmpty else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let store = object as? [String: Any] else {
            throw Failure.invalidStore(path.path)
        }
        return store
    }

    private static func save(_ store: [String: Any]) throws {
        let path = url()
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        // Parse-compatible with pi's own writer: sorted keys, pretty printed, plain
        // (`\/` is not escaped), trailing newline, and only boolean/null values.
        // Anything else is dropped, the way pi's writer drops it.
        let sanitized = store.filter { $0.value is Bool || $0.value is NSNull }
        let json = try JSONSerialization.data(
            withJSONObject: sanitized,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var text = String(decoding: json, as: UTF8.self)
        if !text.hasSuffix("\n") { text += "\n" }
        try text.write(to: path, atomically: true, encoding: .utf8)
    }
}

enum PiLaunchError: LocalizedError {
    case piNotFound
    case appleScript(String)
    case terminalLaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .piNotFound:
            return "Could not find the pi executable. Set PI_OVERLAY_PI or install pi on PATH."
        case .appleScript(let message):
            return "Terminal automation failed: \(message)"
        case .terminalLaunchFailed(let message):
            return "Could not open Terminal: \(message)"
        }
    }
}

final class PiLauncher {
    private static var cachedPi: String?

    static func resolvePiBinary() -> String? {
        if let cachedPi, FileManager.default.isExecutableFile(atPath: cachedPi) {
            return cachedPi
        }

        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["PI_OVERLAY_PI"], !env.isEmpty {
            let expanded = (env as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) {
                let absolute = URL(fileURLWithPath: expanded).standardizedFileURL.path
                cachedPi = absolute
                return absolute
            }
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/pi",
            "/usr/local/bin/pi",
            (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/pi"),
        ])

        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            cachedPi = candidate
            return candidate
        }

        // GUI apps inherit a minimal PATH, so ask the user's login shell.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v pi"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !output.isEmpty,
               FileManager.default.isExecutableFile(atPath: output) {
                cachedPi = output
                return output
            }
        } catch {
            debugLog("pi lookup failed: \(error)")
        }
        return nil
    }

    func launch(in directory: URL, completion: @escaping (Result<PiSession, Error>) -> Void) {
        guard let pi = Self.resolvePiBinary() else {
            completion(.failure(PiLaunchError.piNotFound))
            return
        }

        debugLog("self launch dir=\(directory.path) pi=\(pi)")
        let command = "cd \(Self.shellQuote(directory.path)) && exec \(Self.shellQuote(pi))"
        let source = """
        tell application "Terminal"
            activate
            set newTab to do script "\(Self.appleScriptQuote(command))"
            set wid to (id of front window) as string
            set tPath to tty of newTab
            return wid & "|" & tPath
        end tell
        """

        var errorDict: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&errorDict)
        if let errorDict {
            let message = (errorDict["NSAppleScriptErrorBriefString"] as? String)
                ?? errorDict.description
            debugLog("self launch applescript error: \(message)")
            launchViaCommandFile(in: directory, pi: pi, completion: completion)
            return
        }

        let raw = result?.stringValue ?? ""
        let parts = raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let windowId = parts.first.map(String.init) ?? ""
        var tty = parts.count > 1 ? String(parts[1]) : ""
        if tty.isEmpty {
            tty = Self.frontWindowTTY(attempts: 5)
        }

        completion(.success(PiSession(
            directory: directory,
            ttyPath: tty.isEmpty ? nil : tty,
            terminalWindowId: windowId.isEmpty ? nil : windowId
        )))
    }

    func close(_ session: PiSession) {
        let injector = AppleScriptInjector(
            ttyPath: session.ttyPath ?? "",
            windowId: session.terminalWindowId
        )
        if !injector.closeWindow() {
            debugLog("self close failed: \(injector.lastError)")
        }
    }

    // Fallback for when Terminal automation is denied: a temporary .command
    // file reports the TTY it was opened on, then execs pi in the directory.
    private func launchViaCommandFile(
        in directory: URL,
        pi: String,
        completion: @escaping (Result<PiSession, Error>) -> Void
    ) {
        do {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("pi-overlay-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

            let ttyFile = base.appendingPathComponent("tty")
            let scriptFile = base.appendingPathComponent("launch.command")
            let body = """
            #!/bin/sh
            tty > \(Self.shellQuote(ttyFile.path))
            cd \(Self.shellQuote(directory.path)) || exit 1
            exec \(Self.shellQuote(pi))
            """
            try body.write(to: scriptFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: scriptFile.path
            )

            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-a", "Terminal", scriptFile.path]
            try open.run()
            open.waitUntilExit()

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) {
                var tty: String?
                for _ in 0..<20 {
                    if let value = try? String(contentsOf: ttyFile, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !value.isEmpty {
                        tty = value
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                let session = PiSession(
                    directory: directory,
                    ttyPath: tty,
                    terminalWindowId: nil
                )
                try? FileManager.default.removeItem(at: base)
                DispatchQueue.main.async {
                    completion(.success(session))
                }
            }
        } catch {
            completion(.failure(PiLaunchError.terminalLaunchFailed(error.localizedDescription)))
        }
    }

    private static func frontWindowTTY(attempts: Int) -> String {
        let source = "tell application \"Terminal\" to get tty of selected tab of front window"
        for _ in 0..<attempts {
            var errorDict: NSDictionary?
            if let result = NSAppleScript(source: source)?.executeAndReturnError(&errorDict),
               errorDict == nil {
                let tty = result.stringValue ?? ""
                if !tty.isEmpty { return tty }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return ""
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptQuote(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}

// ---------------------------------------------------------------------------
// Login-shell environment (GUI-launched apps get a minimal PATH)
// ---------------------------------------------------------------------------

enum PiEnvironment {
    private static var cached: [String: String]?
    private static let lock = NSLock()

    static func loginShell() -> [String: String] {
        // Remote session listing and tab launches can ask concurrently from
        // background queues; only the first call needs to run the shell.
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }

        var environment = ProcessInfo.processInfo.environment
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "env -0"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        if (try? process.run()) != nil {
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            for entry in data.split(separator: 0) {
                guard let text = String(data: Data(entry), encoding: .utf8),
                      let equals = text.firstIndex(of: "=") else { continue }
                let key = String(text[..<equals])
                let value = String(text[text.index(after: equals)...])
                if !key.isEmpty {
                    environment[key] = value
                }
            }
        }

        cached = environment
        return environment
    }
}

// ---------------------------------------------------------------------------
// Remote hosts (RPC over SSH)
// ---------------------------------------------------------------------------

/// An SSH destination: either a `~/.ssh/config` alias or `user@host`, with an
/// optional port. The overlay never handles credentials itself; it runs the
/// system `ssh`, which uses the user's keys and config.
struct RemoteHost: Equatable, Hashable {
    let name: String
    let port: Int?

    var display: String { port.map { "\(name):\($0)" } ?? name }

    static func parse(_ raw: String) -> RemoteHost? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }

        // Bracketed IPv6: [::1] or [::1]:2222
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            guard !host.isEmpty else { return nil }
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.hasPrefix(":") {
                guard let port = Int(rest.dropFirst()) else { return nil }
                return RemoteHost(name: host, port: port)
            }
            return rest.isEmpty ? RemoteHost(name: host, port: nil) : nil
        }

        // user@host:2222 — only treat the suffix as a port when it is numeric
        // and there is no earlier colon (which would be a bare IPv6 address).
        if let colon = trimmed.lastIndex(of: ":"), !trimmed[..<colon].contains(":") {
            let portText = trimmed[trimmed.index(after: colon)...]
            if !portText.isEmpty,
               portText.allSatisfy(\.isNumber),
               let port = Int(portText) {
                return RemoteHost(name: String(trimmed[..<colon]), port: port)
            }
        }
        return RemoteHost(name: trimmed, port: nil)
    }
}

/// `profiles.conf` round-trip for a tab's location. Local tabs keep the plain
/// path they always had; remote tabs use `ssh://host[:port]/abs/path` so the
/// existing `path<TAB>session` column shape is unchanged.
enum TabLocationCodec {
    static func encode(host: RemoteHost?, path: String) -> String {
        guard let host else { return path }
        let authority = host.port.map { "\(host.name):\($0)" } ?? host.name
        var remotePath = path
        if remotePath.hasPrefix("~") {
            remotePath = "/" + remotePath
        } else if !remotePath.hasPrefix("/") {
            remotePath = "/" + remotePath
        }
        return "ssh://\(authority)\(remotePath)"
    }

    static func decode(_ raw: String) -> (host: RemoteHost?, path: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("ssh://") else {
            return (nil, (trimmed as NSString).expandingTildeInPath)
        }

        let rest = String(trimmed.dropFirst("ssh://".count))
        guard let slash = rest.firstIndex(of: "/") else { return (nil, rest) }
        let authority = String(rest[..<slash])
        var path = String(rest[slash...])
        // `ssh://host/~/code` means `~/code` on the remote side.
        if path.hasPrefix("/~") { path.removeFirst() }
        guard let host = RemoteHost.parse(authority) else { return (nil, path) }
        return (host, path)
    }
}

/// Runs short-lived commands on a remote host (`pi` lookup, directory
/// validation, session listing). The long-lived RPC stream has its own
/// transport in `RpcSession`; these helpers never touch that stdin.
enum RemotePi {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: String
        var ok: Bool { status == 0 }
    }

    static var sshBinary: String {
        let env = ProcessInfo.processInfo.environment["PI_OVERLAY_SSH"]
        if let env, !env.isEmpty { return (env as NSString).expandingTildeInPath }
        return "/usr/bin/ssh"
    }

    /// Login shell used for one-shot remote commands. It gives us the remote
    /// user's PATH (Homebrew, ~/.local/bin, nvm) and their exported variables;
    /// it never carries the local environment. May contain arguments
    /// (`bash -l`); each word is quoted separately.
    static var remoteShell: String {
        let env = ProcessInfo.processInfo.environment["PI_OVERLAY_REMOTE_SHELL"]
        if let env, !env.isEmpty { return env }
        return "sh"
    }

    static var remotePiOverride: String? {
        guard let value = ProcessInfo.processInfo.environment["PI_OVERLAY_REMOTE_PI"],
              !value.isEmpty else { return nil }
        return value
    }

    /// Shell prologue that expands a leading `~` in the variable `name`.
    /// The overlay single-quotes every remote path (so the shell cannot expand
    /// it), and `cd '~/code'` would otherwise look for a literal `~` directory.
    static func homeExpansion(for name: String) -> String {
        """
        case "$\(name)" in
          "~") \(name)="$HOME" ;;
          "~/"*) \(name)="$HOME/${\(name)#\\~/}" ;;
        esac
        """
    }

    /// Shared SSH options: no pty (so stdout stays raw JSONL), fail instead of
    /// prompting (a GUI app has no tty), keepalives, and connection reuse so
    /// several tabs to one host share a single TCP connection.
    static func sshArguments(host: RemoteHost, extra: [String] = []) -> [String] {
        var args = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
        ]
        if let port = host.port {
            args.append(contentsOf: ["-p", String(port)])
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_SSH_CONTROL"] != "0" {
            // Keep the path short: ControlPath must fit in a unix socket path
            // (104 bytes on macOS) including the 40-char `%C` hash.
            let controlPath = "/tmp/pi-overlay-ssh-%C"
            args.append(contentsOf: [
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(controlPath)",
                "-o", "ControlPersist=10m",
            ])
        }
        args.append(host.name)
        args.append(contentsOf: extra)
        return args
    }

    /// ssh joins its remote arguments with spaces before handing them to the
    /// server's shell, so the script has to be quoted *inside* one argument.
    /// Passing `[shell, "-lc", script]` as separate argv loses the quoting and
    /// runs only the first word of the script (`sh -lc cd …` → `cd` with no
    /// argument, i.e. the remote home).
    static func remoteCommand(_ script: String) -> String {
        let shellWords = remoteShell
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map { PiLauncher.shellQuote(String($0)) }
            .joined(separator: " ")
        return "\(shellWords) -lc \(PiLauncher.shellQuote(script))"
    }

    /// Runs `script` in the remote login shell and captures stdout/stderr.
    /// Uses temp files so a large listing cannot deadlock on a full pipe.
    /// Blocking: call from a background queue only.
    static func run(
        host: RemoteHost,
        script: String,
        timeout: TimeInterval = 25
    ) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshBinary)
        process.arguments = sshArguments(
            host: host,
            extra: [remoteCommand(script)]
        )
        // The ssh *client* needs the local env for HOME/PATH/SSH_AUTH_SOCK. The
        // remote pi's environment comes from the remote login shell instead.
        process.environment = PiEnvironment.loginShell()

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pi-overlay-remote-\(UUID().uuidString)", isDirectory: true)
        let outURL = base.appendingPathComponent("stdout")
        let errURL = base.appendingPathComponent("stderr")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let outHandle = try? FileHandle(forWritingTo: outURL)
        let errHandle = try? FileHandle(forWritingTo: errURL)
        process.standardOutput = outHandle ?? FileHandle.nullDevice
        process.standardError = errHandle ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        var status: Int32 = -1
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                debugLog("remote: ssh \(host.display) timed out after \(Int(timeout))s")
                process.terminate()
                process.waitUntilExit()
            } else {
                process.waitUntilExit()
                status = process.terminationStatus
            }
        } catch {
            debugLog("remote: ssh \(host.display) launch failed: \(error)")
        }

        try? outHandle?.close()
        try? errHandle?.close()
        let stdout = (try? Data(contentsOf: outURL)) ?? Data()
        let stderr = ((try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try? FileManager.default.removeItem(at: base)
        return Result(status: status, stdout: stdout, stderr: stderr)
    }

    /// Resolves the remote working directory (`cd` + `pwd -P`) and looks for
    /// `pi` before a tab is created, so a typo becomes an alert instead of a
    /// dead tab.
    static func prepare(
        host: RemoteHost,
        path: String
    ) -> (path: String, pi: String?, error: String) {
        let failure = PiLauncher.shellQuote("pi-overlay-native: cannot cd to \(path)")
        let script = """
        target=\(PiLauncher.shellQuote(path))
        \(homeExpansion(for: "target"))
        cd "$target" || { printf '%s\\n' \(failure) >&2; exit 9; }
        printf 'CWD\\t%s\\n' "$(pwd -P)"
        printf 'PI\\t%s\\n' "$(command -v pi 2>/dev/null || true)"
        """
        let result = run(host: host, script: script, timeout: 20)
        guard result.ok else {
            return (path, nil, result.stderr.isEmpty
                ? "ssh exited with status \(result.status)"
                : result.stderr)
        }
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        var resolved: String?
        var pi: String?
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            switch fields[0] {
            case "CWD": resolved = String(fields[1])
            case "PI": pi = String(fields[1])
            default: continue
            }
        }
        guard let resolved, !resolved.isEmpty else {
            return (path, nil, "no working directory reported")
        }
        return (resolved, pi, "")
    }

    /// Lists the immediate subdirectories of `path` for the folder browser.
    /// One ssh round trip; hidden folders are skipped (the path field can still
    /// be used to jump into one).
    static func listDirectories(
        host: RemoteHost,
        path: String
    ) -> (path: String, dirs: [String], error: String) {
        let failure = PiLauncher.shellQuote("pi-overlay-native: cannot cd to \(path)")
        let script = """
        target=\(PiLauncher.shellQuote(path))
        \(homeExpansion(for: "target"))
        cd "$target" 2>/dev/null || { printf '%s\\n' \(failure) >&2; exit 9; }
        printf 'CWD\\t%s\\n' "$(pwd -P)"
        for d in */; do
          [ -d "$d" ] || continue
          printf 'D\\t%s\\n' "${d%/}"
        done
        """
        let result = run(host: host, script: script, timeout: 20)
        guard result.ok else {
            return (path, [], result.stderr.isEmpty
                ? "ssh exited with status \(result.status)"
                : result.stderr)
        }
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        var resolved: String?
        var dirs: [String] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            switch fields[0] {
            case "CWD": resolved = String(fields[1])
            case "D": dirs.append(String(fields[1]))
            default: break
            }
        }
        guard let resolved, !resolved.isEmpty else {
            return (path, [], "no working directory reported")
        }
        return (resolved, dirs, "")
    }
}

/// Remote counterpart of `PiSessionStore.list`. One SSH round trip per refresh:
/// the remote script lists the project's session files (`ls -t`, newest first)
/// and returns the bounded head/tail bytes base64-encoded. Parsing stays local
/// and shared with the on-disk reader, so labels look identical.
enum RemotePiSessionStore {
    static func list(host: RemoteHost, path: String, limit: Int = 40) -> [PiSessionInfo] {
        let script = """
        target=\(PiLauncher.shellQuote(path))
        \(RemotePi.homeExpansion(for: "target"))
        cd "$target" 2>/dev/null || exit 0
        cwd=$(pwd -P)
        enc=$(printf '%s' "$cwd" | sed 's|^/||; s|[/\\\\:]|-|g')
        dir="${PI_CODING_AGENT_SESSION_DIR:-}"
        if [ -z "$dir" ]; then
          base="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
          dir="$base/sessions/--$enc--"
        fi
        [ -d "$dir" ] || exit 0
        b64() {
          if command -v base64 >/dev/null 2>&1; then base64 | tr -d '\\n\\r'; else openssl base64 -A 2>/dev/null; fi
        }
        n=0
        for f in $(ls -t "$dir"/*.jsonl 2>/dev/null); do
          n=$((n+1)); [ "$n" -gt \(limit) ] && break
          mt=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)
          size=$(wc -c < "$f" 2>/dev/null | tr -d ' ')
          head=$(head -c 65536 "$f" 2>/dev/null | b64)
          tail=$(tail -c 98304 "$f" 2>/dev/null | b64)
          # The newest name can sit between the head and the tail: a session renamed
          # in the middle of a long conversation has no session_info in either.
          last=$(grep -a '"type":"session_info"' "$f" 2>/dev/null | tail -n 1 | head -c 8192 | b64)
          printf 'F\\t%s\\t%s\\t%s\\t%s\\t%s\\t%s\\n' "$f" "$mt" "$size" "$head" "$tail" "$last"
        done
        """

        let result = RemotePi.run(host: host, script: script)
        guard result.ok else {
            if !result.stderr.isEmpty {
                debugLog("remote sessions \(host.display): \(result.stderr)")
            }
            return []
        }
        guard let text = String(data: result.stdout, encoding: .utf8) else { return [] }

        var infos: [PiSessionInfo] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 6, fields[0] == "F" else { continue }
            let filePath = String(fields[1])
            let modified = TimeInterval(fields[2]).map(Date.init(timeIntervalSince1970:))
                ?? Date.distantPast
            let head = Data(base64Encoded: String(fields[4])) ?? Data()
            let tail = Data(base64Encoded: String(fields[5])) ?? Data()
            let lastNameLine = fields.count >= 7
                ? Data(base64Encoded: String(fields[6]))
                : nil
            if head.isEmpty && tail.isEmpty { continue }
            let summary = PiSessionStore.summarize(
                head: head,
                tail: tail,
                latestNameLine: lastNameLine
            )
            infos.append(PiSessionInfo(
                path: filePath,
                name: summary.name,
                preview: summary.preview,
                modified: modified
            ))
        }
        let sorted = infos.sorted { $0.modified > $1.modified }
        if sorted.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            debugLog(
                "remote sessions \(host.display): no parseable records; "
                    + "first line: \(String(text.prefix(120)))"
            )
        } else {
            debugLog("remote sessions \(host.display):\(path) count=\(sorted.count)")
        }
        return sorted
    }
}

/// NSTableView that reports double-clicks from `mouseDown` rather than through
/// `doubleAction`. View-based cells can consume the second click, which made
/// `doubleAction` unreliable in the folder browser (the row was selected but
/// the action never fired).
final class FolderTableView: NSTableView {
    var onDoubleClickRow: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount >= 2 else { return }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return }
        onDoubleClickRow?(row)
    }
}

/// Sheet showing the folders inside one directory on a remote host. The path
/// field is editable, so browsing is a convenience rather than a restriction,
/// and `~` is resolved on the remote side by `RemotePi.listDirectories`.
final class RemoteFolderBrowser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let host: RemoteHost
    private let panel: NSPanel
    private let pathField: NSTextField
    private let tableView: FolderTableView
    private let statusLabel: NSTextField
    private let openButton: NSButton
    private var currentPath: String
    private var directories: [String] = []
    private var loadToken = 0
    private var finished = false

    var onChoose: ((String) -> Void)?
    var onCancel: (() -> Void)?

    init(host: RemoteHost, startPath: String) {
        self.host = host
        self.currentPath = startPath

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Open remote folder — \(host.display)"
        panel.isFloatingPanel = true
        panel.delegate = nil

        pathField = NSTextField(frame: NSRect(x: 16, y: 394, width: 420, height: 24))
        pathField.stringValue = startPath
        pathField.placeholderString = "/absolute/path or ~/code/project"
        pathField.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

        openButton = NSButton(title: "Open Folder", target: nil, action: nil)
        tableView = FolderTableView(frame: .zero)
        statusLabel = NSTextField(labelWithString: "")

        super.init()

        panel.setContentSize(NSSize(width: 540, height: 440))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 440))
        content.autoresizingMask = [.width, .height]

        let pathLabel = NSTextField(labelWithString: "Remote directory")
        pathLabel.frame = NSRect(x: 16, y: 420, width: 300, height: 16)
        pathLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        content.addSubview(pathLabel)

        pathField.target = self
        pathField.action = #selector(go)
        pathField.autoresizingMask = [.width]
        content.addSubview(pathField)

        let goButton = NSButton(title: "Go", target: self, action: #selector(go))
        goButton.bezelStyle = .rounded
        goButton.frame = NSRect(x: 444, y: 392, width: 80, height: 26)
        goButton.autoresizingMask = [.minXMargin]
        content.addSubview(goButton)

        let upButton = NSButton(title: "↑ Up", target: self, action: #selector(goUp))
        upButton.bezelStyle = .rounded
        upButton.frame = NSRect(x: 16, y: 360, width: 76, height: 26)
        content.addSubview(upButton)

        let enterButton = NSButton(title: "Enter", target: self, action: #selector(openSelected))
        enterButton.bezelStyle = .rounded
        enterButton.frame = NSRect(x: 98, y: 360, width: 76, height: 26)
        content.addSubview(enterButton)

        let hint = NSTextField(labelWithString: "Double-click a folder to open it")
        hint.frame = NSRect(x: 184, y: 364, width: 340, height: 16)
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.autoresizingMask = [.width]
        content.addSubview(hint)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 70, width: 508, height: 282))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.autoresizingMask = [.width, .height]

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("dir"))
        column.width = 480
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 20
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onDoubleClickRow = { [weak self] row in
            self?.open(row: row)
        }
        scroll.documentView = tableView
        content.addSubview(scroll)

        statusLabel.frame = NSRect(x: 16, y: 46, width: 508, height: 16)
        statusLabel.font = NSFont.systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.autoresizingMask = [.width]
        content.addSubview(statusLabel)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 348, y: 12, width: 82, height: 28)
        cancel.autoresizingMask = [.minXMargin]
        content.addSubview(cancel)

        openButton.target = self
        openButton.action = #selector(chooseCurrent)
        openButton.bezelStyle = .rounded
        openButton.keyEquivalent = "\r"
        openButton.frame = NSRect(x: 436, y: 12, width: 88, height: 28)
        openButton.autoresizingMask = [.minXMargin]
        content.addSubview(openButton)

        panel.contentView = content
        panel.delegate = self
        panel.initialFirstResponder = pathField
    }

    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        onCancel?()
    }

    func begin(for parent: NSWindow) {
        parent.beginSheet(panel)
        load(currentPath)
    }

    // MARK: - Loading

    @objc private func go() {
        load(pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @objc private func goUp() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        load(parent.isEmpty ? "/" : parent)
    }

    private func load(_ rawPath: String) {
        var path = rawPath
        if path.isEmpty { path = "/" }
        pathField.stringValue = path
        statusLabel.stringValue = "Connecting…"
        statusLabel.textColor = .secondaryLabelColor

        loadToken += 1
        let token = loadToken
        let host = self.host
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = RemotePi.listDirectories(host: host, path: path)
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                if !result.error.isEmpty {
                    debugLog("remote browser: \(host.display):\(path) failed: \(result.error)")
                    self.statusLabel.stringValue = result.error
                    self.statusLabel.textColor = .systemRed
                    return
                }
                debugLog("remote browser: \(host.display):\(result.path) dirs=\(result.dirs.count)")
                self.currentPath = result.path
                self.pathField.stringValue = result.path
                self.directories = result.dirs.sorted {
                    $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                }
                self.tableView.reloadData()
                self.tableView.deselectAll(nil)
                if self.directories.isEmpty {
                    self.statusLabel.stringValue = "No subfolders — \u{201c}Open Folder\u{201d} uses this one"
                } else {
                    self.statusLabel.stringValue = "\(self.directories.count) folder(s)"
                }
                self.statusLabel.textColor = .secondaryLabelColor
                self.panel.makeFirstResponder(self.pathField)
            }
        }
    }

    // MARK: - Actions

    @objc private func openSelected() {
        open(row: tableView.selectedRow)
    }

    private func open(row: Int) {
        guard row >= 0 else { return }
        if row == 0 {
            goUp()
        } else if directories.indices.contains(row - 1) {
            debugLog("remote browser: entering \(directories[row - 1])")
            load(currentPath + "/" + directories[row - 1])
        }
    }

    @objc private func chooseCurrent() {
        choose(currentPath)
    }

    private func choose(_ path: String) {
        guard !path.isEmpty else { return }
        finish()
        onChoose?(path)
    }

    @objc private func cancel() {
        finish()
        onCancel?()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        directories.count + 1
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self)
            as? NSTextField
            ?? {
                let field = NSTextField(labelWithString: "")
                field.identifier = identifier
                field.font = NSFont.systemFont(ofSize: 12)
                field.lineBreakMode = .byTruncatingMiddle
                field.refusesFirstResponder = true
                return field
            }()
        if row == 0 {
            cell.stringValue = ".."
            cell.textColor = .secondaryLabelColor
        } else {
            let name = directories[row - 1]
            cell.stringValue = "\u{1f4c1} \(name)"
            cell.textColor = .labelColor
        }
        return cell
    }
}

/// Sheet opened by `/session` for choosing a saved conversation without the
/// header row's Sessions dropdown (notably in compact view). Enter/double-click
/// switches, Esc cancels, and the current session is preselected and checked.
// ---------------------------------------------------------------------------
// RPC session (self mode)
// ---------------------------------------------------------------------------

final class RpcSession {
    let directory: URL
    /// Non-nil when pi runs on another machine and this session drives it
    /// through `ssh -T host pi --mode rpc`.
    let host: RemoteHost?
    private let process: Process
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let parseQueue: DispatchQueue
    private let stderrLock = NSLock()
    private var stderrBuffer = ""
    private var readBuffer = Data()
    private var nextRequestID = 0
    private var waitingForFirstEvent = false

    private(set) var isStreaming = false
    private(set) var isRunning = false

    var isRemote: Bool { host != nil }
    var processIdentifier: Int32 { process.processIdentifier }

    /// Header label: the pid shown is ssh's on the Mac for remote tabs; the
    /// remote pi pid is not visible to us and is not needed.
    var processLabel: String {
        isRemote ? "ssh \(processIdentifier)" : "pi \(processIdentifier)"
    }

    var onEvent: (([String: Any]) -> Void)?
    var onExit: ((Int32) -> Void)?

    static func launch(
        in directory: URL,
        host: RemoteHost? = nil,
        sessionFile: String? = nil
    ) throws -> RpcSession {
        if let host {
            return try RpcSession(
                directory: directory,
                host: host,
                piPath: nil,
                sessionFile: sessionFile
            )
        }
        guard let pi = PiLauncher.resolvePiBinary() else {
            throw PiLaunchError.piNotFound
        }
        return try RpcSession(
            directory: directory,
            host: nil,
            piPath: pi,
            sessionFile: sessionFile
        )
    }

    /// Remote bootstrap. Runs in the remote login shell so `pi` resolves with
    /// the user's normal PATH; it never receives the local environment.
    static func remoteLaunchScript(directory: URL, sessionFile: String?) -> String {
        let quotedPath = PiLauncher.shellQuote(directory.path)
        let failure = PiLauncher.shellQuote("pi-overlay-native: cannot cd to \(directory.path)")
        var script = "target=\(quotedPath)\n"
        script += RemotePi.homeExpansion(for: "target") + "\n"
        script += "cd \"$target\" || { printf '%s\\n' \(failure) >&2; exit 9; }\n"
        if let override = RemotePi.remotePiOverride {
            script += "p=\(PiLauncher.shellQuote(override))\n"
        } else {
            script += "p=pi\n"
            script += "if ! command -v pi >/dev/null 2>&1; then "
                + "for c in \"$HOME/.local/bin/pi\" \"$HOME/.bun/bin/pi\" \"$HOME/n/bin/pi\" "
                + "\"$HOME/node_modules/.bin/pi\" /opt/homebrew/bin/pi /usr/local/bin/pi; "
                + "do [ -x \"$c\" ] && { p=\"$c\"; break; }; done; fi\n"
            script += "if [ \"$p\" = pi ] && ! command -v pi >/dev/null 2>&1; then "
                + "printf '%s\\n' 'pi-overlay-native: pi not found on the remote host "
                + "(set PI_OVERLAY_REMOTE_PI to its path)' >&2; exit 127; fi\n"
        }
        script += "exec \"$p\" --mode rpc"
        if let sessionFile {
            script += " --session \(PiLauncher.shellQuote(sessionFile))"
        }
        return script
    }

    private init(
        directory: URL,
        host: RemoteHost?,
        piPath: String?,
        sessionFile: String?
    ) throws {
        self.directory = directory
        self.host = host
        self.parseQueue = DispatchQueue(label: "pi-overlay.rpc.\(UUID().uuidString)")

        process = Process()
        if let host {
            process.executableURL = URL(fileURLWithPath: RemotePi.sshBinary)
            let script = Self.remoteLaunchScript(directory: directory, sessionFile: sessionFile)
            process.arguments = RemotePi.sshArguments(
                host: host,
                extra: [RemotePi.remoteCommand(script)]
            )
        } else {
            process.executableURL = URL(fileURLWithPath: piPath ?? "")
            var arguments = ["--mode", "rpc"]
            if let sessionFile {
                arguments.append(contentsOf: ["--session", sessionFile])
            }
            process.arguments = arguments
            process.currentDirectoryURL = directory
        }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // The local env matters for a local pi (Finder-launched apps get a
        // minimal PATH) and for the ssh client (HOME/SSH_AUTH_SOCK). A remote
        // pi gets its environment from the remote login shell instead.
        process.environment = PiEnvironment.loginShell()

        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunning = false
                self.isStreaming = false
                self.waitingForFirstEvent = false
                self.onExit?(status)
            }
        }

        try process.run()
        isRunning = true

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.parseQueue.async { [weak self] in
                self?.consume(data)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            debugLog("rpc stderr: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
            self?.appendStderr(text)
        }

        if let host {
            debugLog("rpc launched dir=\(directory.path) host=\(host.display) ssh=\(RemotePi.sshBinary)")
        } else {
            debugLog("rpc launched dir=\(directory.path) pi=\(piPath ?? "")")
        }
    }

    @discardableResult
    func prompt(_ message: String, images: [[String: Any]] = []) -> Bool {
        var record: [String: Any] = [
            "id": nextID(),
            "type": "prompt",
            "message": message,
        ]
        if !images.isEmpty {
            record["images"] = images
        }
        if isStreaming || waitingForFirstEvent {
            record["streamingBehavior"] = "followUp"
        }
        waitingForFirstEvent = true
        if !send(record) {
            waitingForFirstEvent = false
            return false
        }
        return true
    }

    func abort() {
        _ = send(["id": nextID(), "type": "abort"])
    }

    func requestState() {
        _ = send(["type": "get_state"])
    }

    /// Token totals and the current context-window estimate for the footer.
    func requestSessionStats() {
        _ = send(["type": "get_session_stats"])
    }

    /// Manual compaction. `customInstructions` focuses the summary, same as
    /// `/compact [instructions]` in the TUI.
    func requestCompact(customInstructions: String?) {
        var command: [String: Any] = ["type": "compact"]
        if let customInstructions { command["customInstructions"] = customInstructions }
        _ = send(command)
    }

    func requestLastAssistantText() {
        _ = send(["type": "get_last_assistant_text"])
    }

    /// Full entry history; used to build the previous prompt/answer list for
    /// the active branch (including turns before compaction).
    func requestEntries() {
        _ = send(["type": "get_entries"])
    }

    func switchToSession(path: String) {
        _ = send(["id": nextID(), "type": "switch_session", "sessionPath": path])
    }

    /// Starts a fresh conversation in the same pi process (`/new`).
    @discardableResult
    func newSession() -> Bool {
        send(["id": nextID(), "type": "new_session"])
    }

    func requestModels() {
        _ = send(["type": "get_available_models"])
    }

    /// Discoverable commands (extension commands, prompt templates, skills).
    /// The palette currently keeps only `skill:*` and `mcp`.
    func requestCommands() {
        _ = send(["type": "get_commands"])
    }

    func setSessionName(_ name: String) {
        _ = send(["type": "set_session_name", "name": name])
    }

    func setModel(provider: String, modelId: String) {
        _ = send([
            "type": "set_model",
            "provider": provider,
            "modelId": modelId,
        ])
    }

    func requestThinkingLevels() {
        _ = send(["type": "get_available_thinking_levels"])
    }

    func setThinkingLevel(_ level: String) {
        _ = send(["type": "set_thinking_level", "level": level])
    }

    @discardableResult
    func send(_ record: [String: Any]) -> Bool {
        guard isRunning,
              let data = try? JSONSerialization.data(withJSONObject: record),
              var line = String(data: data, encoding: .utf8) else { return false }
        line += "\n"
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))
            return true
        } catch {
            debugLog("rpc write failed: \(error)")
            return false
        }
    }

    func respondExtensionUI(id: String, value: String) {
        _ = send(["type": "extension_ui_response", "id": id, "value": value])
    }

    func respondExtensionUI(id: String, confirmed: Bool) {
        _ = send(["type": "extension_ui_response", "id": id, "confirmed": confirmed])
    }

    func cancelExtensionUI(id: String) {
        _ = send(["type": "extension_ui_response", "id": id, "cancelled": true])
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
        }
    }

    private func appendStderr(_ text: String) {
        stderrLock.lock()
        defer { stderrLock.unlock() }
        stderrBuffer += text
        if stderrBuffer.count > 8000 {
            stderrBuffer = String(stderrBuffer.suffix(8000))
        }
    }

    func recentStderr(maxLength: Int = 2000) -> String {
        stderrLock.lock()
        defer { stderrLock.unlock() }
        return String(stderrBuffer.suffix(maxLength))
    }

    private func nextID() -> String {
        nextRequestID += 1
        return "overlay-\(nextRequestID)"
    }

    private func consume(_ data: Data) {
        readBuffer.append(data)
        while let newline = readBuffer.firstIndex(of: 0x0A) {
            var line = readBuffer[..<newline]
            readBuffer.removeSubrange(0...newline)
            if line.last == 0x0D { line = line.dropLast() }
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)),
                  let record = object as? [String: Any] else { continue }
            DispatchQueue.main.async { [weak self] in
                self?.processRecord(record)
            }
        }
    }

    private func processRecord(_ record: [String: Any]) {
        switch record["type"] as? String {
        case "agent_start":
            isStreaming = true
            waitingForFirstEvent = false
        case "agent_settled":
            isStreaming = false
            waitingForFirstEvent = false
        case "response":
            if record["command"] as? String == "prompt" {
                let data = record["data"] as? [String: Any]
                let disposition = data?["disposition"] as? String
                if record["success"] as? Bool == false || disposition == "handled" {
                    waitingForFirstEvent = false
                }
            }
        default:
            break
        }
        onEvent?(record)
    }

    static func messageText(from message: [String: Any]) -> String {
        if let text = message["content"] as? String { return text }
        guard let blocks = message["content"] as? [[String: Any]] else { return "" }
        return blocks.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined()
    }

    /// Visible thinking/reasoning blocks in an assistant message.
    static func messageThinking(from message: [String: Any]) -> String {
        guard let blocks = message["content"] as? [[String: Any]] else { return "" }
        return blocks.compactMap { block -> String? in
            guard block["type"] as? String == "thinking" else { return nil }
            return block["thinking"] as? String
        }
        .joined(separator: "\n\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// ---------------------------------------------------------------------------
// Controller / UI
// ---------------------------------------------------------------------------

/// One user prompt and the assistant text that followed it.
struct SessionQuery {
    let id: String
    let prompt: String
    var answer: String
    /// Visible thinking/reasoning that produced this answer.
    var thinking: String = ""
}

final class ModelRef: NSObject {
    let provider: String
    let modelId: String
    let name: String

    init(provider: String, modelId: String, name: String) {
        self.provider = provider
        self.modelId = modelId
        self.name = name
    }
}

private final class StatusTabRef: NSObject {
    let profile: String
    let tabID: UUID

    init(profile: String, tabID: UUID) {
        self.profile = profile
        self.tabID = tabID
    }
}

/// One pi `--mode rpc` session inside a tab: its child process, its conversation and
/// the numbers the footer shows. A tab starts with one; with Parallel Sessions on,
/// every session the tab shows gets its own slot, so switching sessions in the
/// Sessions dropdown never drops a running turn.
final class RpcSessionSlot {
    var session: RpcSession?
    var isLaunching = false
    var status: KeyTapeView.AgentStatus = .idle
    var exitStatus: Int32?
    var currentModel: [String: Any]?
    var models: [[String: Any]]?
    var sessionFile: String?
    var sessionName: String?
    /// Name just set through /name; protects it from a stale get_state reply.
    var pendingSessionName: String?
    /// Set while /reload is restarting the RPC child.
    var reloadPending = false
    /// Pending `get_available_models` polls after a model refresh restart. pi's
    /// catalog fetch is fire-and-forget, so the first reply can still be stale.
    var modelRefreshRetries = 0
    /// Set while a compaction is running. Compaction makes its own model call that
    /// can take far longer than a flash, so the status holds until `compaction_end`.
    var isCompacting = false
    /// The last compaction's before/after counts, drawn in the footer.
    var compactedBefore: Int?
    var compactedAfter: Int?
    var assistantText = ""
    var streamingText = ""
    /// The tool running right now, if any. Cleared by its `tool_execution_end`.
    var activeTool: ToolActivity?
    /// Set when this session is investigating a channel message on its own; the
    /// reply is offered for confirmation when the turn settles.
    var autoInvestigation: AutoInvestigation?
    /// The turn's transcript: reasoning and tool calls in the order they happened.
    /// Retained after the turn ends and reset when the next prompt starts.
    var turnSegments: [TurnSegment] = []
    /// Thinking/reasoning for the current turn and the live stream.
    var thinkingText = ""
    var streamingThinking = ""
    var latestAnswerText = ""
    /// Last provider/command error, so a settled run with no text can still leave a
    /// visible message in the response panel.
    var lastError: String?
    var responseText = ""
    var responseExpanded = false
    var responseUserCollapsed = false
    var queries: [SessionQuery] = []
    /// Discoverable commands for this session; filtered to skills + mcp.
    var commands: [PiCommand] = []
    var selectedQueryID: String?
    var rawText = ""
    var tape: [String] = []
    /// Reasoning effort plus the levels the current model supports.
    var thinkingLevel: String?
    var thinkingLevels: [String] = []
    /// Footer numbers: context estimate, the model's context window, output rate.
    var contextTokens: Int?
    var contextWindow: Int?
    var tokensPerSecond: Double?
    /// Wall clock when the assistant response started, for the live rate.
    var responseStartedAt: Date?
    /// When the prompt was handed to pi, and when the first *thinking* and the first
    /// *answer* token came back.
    var promptSentAt: Date?
    var firstThinkingAt: Date?
    var firstTextAt: Date?
    var timeToFirstThinking: TimeInterval?
    var timeToFirstText: TimeInterval?
    /// Output streamed so far this turn, for the live rate estimate.
    var streamedChars = 0
    var estimatedTokensPerSecond: Double?
    /// `true` once this slot has been bound to a session file or a live child.
    var hasSession: Bool { session != nil || sessionFile != nil }
}

/// A tab is a folder plus one or more sessions (slots). `activeSlot` is the session on
/// screen; the tab's forwarding properties below read and write that slot, so the rest
/// of the controller works on a tab without knowing about slots.
final class RpcTab {
    let id = UUID()
    /// Per-tab parallel sessions: choosing a session or starting a new one keeps its
    /// own pi process in this tab instead of sending `switch_session` to one child.
    var parallelSessions = false
    var directory: URL?
    /// Set when this tab's pi runs on another machine over SSH. `directory`
    /// then holds the absolute remote working directory.
    var remoteHost: RemoteHost?
    /// One slot per session; `activeSlot` is always one of them.
    var slots: [RpcSessionSlot] = []
    var activeSlot = RpcSessionSlot()
    /// Show the thinking section in the response panel for this tab.
    var showThinking = false

    var session: RpcSession? { get { activeSlot.session } set { activeSlot.session = newValue } }
    var isLaunching: Bool { get { activeSlot.isLaunching } set { activeSlot.isLaunching = newValue } }
    var status: KeyTapeView.AgentStatus { get { activeSlot.status } set { activeSlot.status = newValue } }
    var exitStatus: Int32? { get { activeSlot.exitStatus } set { activeSlot.exitStatus = newValue } }
    var currentModel: [String: Any]? { get { activeSlot.currentModel } set { activeSlot.currentModel = newValue } }
    var models: [[String: Any]]? { get { activeSlot.models } set { activeSlot.models = newValue } }
    var sessionFile: String? { get { activeSlot.sessionFile } set { activeSlot.sessionFile = newValue } }
    var sessionName: String? { get { activeSlot.sessionName } set { activeSlot.sessionName = newValue } }
    var pendingSessionName: String? { get { activeSlot.pendingSessionName } set { activeSlot.pendingSessionName = newValue } }
    var reloadPending: Bool { get { activeSlot.reloadPending } set { activeSlot.reloadPending = newValue } }
    var modelRefreshRetries: Int { get { activeSlot.modelRefreshRetries } set { activeSlot.modelRefreshRetries = newValue } }
    var isCompacting: Bool { get { activeSlot.isCompacting } set { activeSlot.isCompacting = newValue } }
    var compactedBefore: Int? { get { activeSlot.compactedBefore } set { activeSlot.compactedBefore = newValue } }
    var compactedAfter: Int? { get { activeSlot.compactedAfter } set { activeSlot.compactedAfter = newValue } }
    var assistantText: String { get { activeSlot.assistantText } set { activeSlot.assistantText = newValue } }
    var streamingText: String { get { activeSlot.streamingText } set { activeSlot.streamingText = newValue } }
    var activeTool: ToolActivity? { get { activeSlot.activeTool } set { activeSlot.activeTool = newValue } }
    var autoInvestigation: AutoInvestigation? { get { activeSlot.autoInvestigation } set { activeSlot.autoInvestigation = newValue } }
    var turnSegments: [TurnSegment] { get { activeSlot.turnSegments } set { activeSlot.turnSegments = newValue } }
    var thinkingText: String { get { activeSlot.thinkingText } set { activeSlot.thinkingText = newValue } }
    var streamingThinking: String { get { activeSlot.streamingThinking } set { activeSlot.streamingThinking = newValue } }
    var latestAnswerText: String { get { activeSlot.latestAnswerText } set { activeSlot.latestAnswerText = newValue } }
    var lastError: String? { get { activeSlot.lastError } set { activeSlot.lastError = newValue } }
    var responseText: String { get { activeSlot.responseText } set { activeSlot.responseText = newValue } }
    var responseExpanded: Bool { get { activeSlot.responseExpanded } set { activeSlot.responseExpanded = newValue } }
    var responseUserCollapsed: Bool { get { activeSlot.responseUserCollapsed } set { activeSlot.responseUserCollapsed = newValue } }
    var queries: [SessionQuery] { get { activeSlot.queries } set { activeSlot.queries = newValue } }
    var commands: [PiCommand] { get { activeSlot.commands } set { activeSlot.commands = newValue } }
    var selectedQueryID: String? { get { activeSlot.selectedQueryID } set { activeSlot.selectedQueryID = newValue } }
    var rawText: String { get { activeSlot.rawText } set { activeSlot.rawText = newValue } }
    var tape: [String] { get { activeSlot.tape } set { activeSlot.tape = newValue } }
    var thinkingLevel: String? { get { activeSlot.thinkingLevel } set { activeSlot.thinkingLevel = newValue } }
    var thinkingLevels: [String] { get { activeSlot.thinkingLevels } set { activeSlot.thinkingLevels = newValue } }
    var contextTokens: Int? { get { activeSlot.contextTokens } set { activeSlot.contextTokens = newValue } }
    var contextWindow: Int? { get { activeSlot.contextWindow } set { activeSlot.contextWindow = newValue } }
    var tokensPerSecond: Double? { get { activeSlot.tokensPerSecond } set { activeSlot.tokensPerSecond = newValue } }
    var responseStartedAt: Date? { get { activeSlot.responseStartedAt } set { activeSlot.responseStartedAt = newValue } }
    var promptSentAt: Date? { get { activeSlot.promptSentAt } set { activeSlot.promptSentAt = newValue } }
    var firstThinkingAt: Date? { get { activeSlot.firstThinkingAt } set { activeSlot.firstThinkingAt = newValue } }
    var firstTextAt: Date? { get { activeSlot.firstTextAt } set { activeSlot.firstTextAt = newValue } }
    var timeToFirstThinking: TimeInterval? { get { activeSlot.timeToFirstThinking } set { activeSlot.timeToFirstThinking = newValue } }
    var timeToFirstText: TimeInterval? { get { activeSlot.timeToFirstText } set { activeSlot.timeToFirstText = newValue } }
    var streamedChars: Int { get { activeSlot.streamedChars } set { activeSlot.streamedChars = newValue } }
    var estimatedTokensPerSecond: Double? { get { activeSlot.estimatedTokensPerSecond } set { activeSlot.estimatedTokensPerSecond = newValue } }

    var isRemote: Bool { remoteHost != nil }

    /// Identity used for dedupe, recents and profiles.conf.
    var locationKey: String {
        TabLocationCodec.encode(host: remoteHost, path: directory?.path ?? "")
    }

    /// Short label for the tab strip and status menu.
    var displayName: String {
        let base = directory?.lastPathComponent ?? "New Tab"
        guard remoteHost != nil else { return base }
        return "\u{2601} \(base)"
    }

    var fullLocation: String {
        guard let remoteHost else { return directory?.path ?? "" }
        return "\(remoteHost.display):\(directory?.path ?? "")"
    }

    let webView: WKWebView

    init() {
        let slot = RpcSessionSlot()
        activeSlot = slot
        slots = [slot]
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    }

    /// The slot owning `session`, if this tab started it.
    func slot(for session: RpcSession) -> RpcSessionSlot? {
        slots.first { $0.session === session }
    }

    /// True when a session other than the one on screen is running a turn.
    var backgroundSlotProcessing: Bool {
        slots.contains { $0 !== activeSlot && $0.status == .processing }
    }

    /// Stops every child this tab owns, including background sessions.
    func stopAllSessions() {
        for slot in slots {
            slot.session?.stop()
            slot.session = nil
        }
    }
}

/// Sheet contents for **New IM Profile…**. It asks for a CLI path and the
/// account that CLI is signed in as. Lark is the only provider for now; when
/// more arrive, the provider popup gains items and the scanner below switches
/// on it.
final class ImProfileEditor: NSObject, NSTextFieldDelegate, NSComboBoxDelegate {
    let accessoryView: NSView
    let initialFirstResponder: NSTextField

    /// Called whenever the Create button's enabled state should change.
    var onValidationChanged: ((Bool) -> Void)?

    weak var alertWindow: NSWindow?

    private let providerPopup: NSPopUpButton
    private let cliField: NSTextField
    private let browseButton: NSButton
    private let userCombo: NSComboBox
    private let eventField: NSTextField
    private let watchGroupsButton: NSButton
    private let nameField: NSTextField
    private let hintLabel: NSTextField

    private let larkProfiles: [LarkUserProfile]
    private let configPaths: [String]
    private let existingNames: Set<String>
    private var nameWasEdited = false
    private var eventWasEdited = false
    private var suggestedName = ""

    init(existingNames: Set<String>) {
        self.existingNames = Set(existingNames.map { $0.lowercased() })
        let scan = LarkProfileScanner.configuredProfiles()
        larkProfiles = scan.profiles
        configPaths = scan.configPaths

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 292))
        accessoryView = view

        providerPopup = NSPopUpButton(frame: NSRect(x: 124, y: 250, width: 356, height: 26))
        providerPopup.addItem(withTitle: "Lark")
        providerPopup.toolTip = "Chat platform the CLI talks to"

        cliField = NSTextField(frame: NSRect(x: 124, y: 216, width: 248, height: 26))
        cliField.stringValue = LarkProfileScanner.resolveCLI()
        cliField.placeholderString = "lark-cli"
        cliField.toolTip = "Path to the chat CLI executable"

        browseButton = NSButton(frame: NSRect(x: 382, y: 216, width: 98, height: 26))
        browseButton.title = "Browse…"
        browseButton.bezelStyle = .rounded
        browseButton.toolTip = "Choose the CLI executable"

        userCombo = NSComboBox(frame: NSRect(x: 124, y: 182, width: 356, height: 26))
        userCombo.isEditable = true
        userCombo.completes = true
        userCombo.numberOfVisibleItems = 6
        userCombo.hasVerticalScroller = true
        userCombo.placeholderString = "Lark user name or open id"
        userCombo.toolTip = "Account the CLI should act as"
        userCombo.addItems(withObjectValues: larkProfiles.map { $0.displayName })
        if !larkProfiles.isEmpty {
            userCombo.selectItem(at: 0)
        }
        userCombo.stringValue = larkProfiles.first?.displayName ?? ""

        // The event command is stored in profiles.conf, so it stays the same
        // source across launches. Pre-filling it with the provider default keeps
        // it editable instead of magic.
        eventField = NSTextField(frame: NSRect(x: 124, y: 148, width: 356, height: 26))
        eventField.placeholderString = "Event command (runs when the profile opens)"
        eventField.toolTip =
            "Shell command whose stdout is newline-delimited JSON events. "
            + "It runs once when the profile is first selected and keeps streaming."

        // A second subscription, not a second command: `lark-cli event consume`
        // takes one EventKey, so chat membership gets its own child.
        watchGroupsButton = NSButton(
            checkboxWithTitle: "New group chats become tabs",
            target: nil,
            action: nil
        )
        watchGroupsButton.frame = NSRect(x: 124, y: 120, width: 356, height: 20)
        watchGroupsButton.font = Theme.font(12)
        watchGroupsButton.state = .on
        watchGroupsButton.toolTip =
            "Also subscribe to im.chat.member.bot.added_v1; a group the bot joins "
            + "gets a folder and a tab in this profile"

        nameField = NSTextField(frame: NSRect(x: 124, y: 82, width: 356, height: 26))
        nameField.placeholderString = "Profile name"
        nameField.toolTip = "Label shown in the profile menu"
        initialFirstResponder = nameField

        hintLabel = NSTextField(wrappingLabelWithString: "")
        hintLabel.frame = NSRect(x: 0, y: 8, width: 480, height: 58)
        hintLabel.font = Theme.font(11)
        hintLabel.textColor = Theme.textSecondary
        hintLabel.maximumNumberOfLines = 3

        super.init()

        suggestedName = suggestedProfileName()
        nameField.stringValue = suggestedName
        eventField.stringValue = suggestedEventCommand()

        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)
        browseButton.target = self
        browseButton.action = #selector(browseCLI)
        userCombo.delegate = self
        eventField.delegate = self
        nameField.delegate = self

        view.addSubview(label("Provider", y: 255))
        view.addSubview(providerPopup)
        view.addSubview(label("CLI path", y: 221))
        view.addSubview(cliField)
        view.addSubview(browseButton)
        view.addSubview(label("User profile", y: 187))
        view.addSubview(userCombo)
        view.addSubview(label("Event command", y: 153))
        view.addSubview(eventField)
        view.addSubview(label("Chat watch", y: 123))
        view.addSubview(watchGroupsButton)
        view.addSubview(label("Profile name", y: 87))
        view.addSubview(nameField)
        view.addSubview(hintLabel)

        refreshHint()
    }

    /// Enables the alert's Create button only when the form can be saved.
    var isValidProfile: Bool {
        validatedProfile(showErrors: false) != nil
    }

    /// Builds the profile from the current values. On failure the hint label
    /// explains what is missing and nil is returned.
    func validatedProfile() -> OverlayProfile? {
        validatedProfile(showErrors: true)
    }

    private func validatedProfile(showErrors: Bool) -> OverlayProfile? {
        let cli = cliField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cli.isEmpty else {
            if showErrors { showHint("CLI path is required.", error: true) }
            return nil
        }

        let rawUser = userCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawUser.isEmpty else {
            if showErrors { showHint("Choose a configured user or type a user name.", error: true) }
            return nil
        }

        let rawName = nameField.stringValue
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawName.isEmpty else {
            if showErrors { showHint("Profile name is required.", error: true) }
            return nil
        }
        let name = String(rawName.prefix(40))
        guard !existingNames.contains(name.lowercased()) else {
            if showErrors {
                showHint("A profile named “\(name)” already exists.", error: true)
            }
            return nil
        }

        let index = userCombo.indexOfSelectedItem
        let selected = index >= 0 && index < larkProfiles.count
            && larkProfiles[index].displayName == rawUser
            ? larkProfiles[index]
            : nil

        return OverlayProfile(
            name: name,
            tabs: [],
            im: ImAccount(
                provider: (providerPopup.titleOfSelectedItem ?? "Lark").lowercased(),
                cliPath: (cli as NSString).expandingTildeInPath,
                userID: selected?.userID ?? "",
                userLabel: selected?.userLabel ?? rawUser,
                appID: selected?.appID ?? "",
                appName: selected?.appName ?? "",
                eventCommand: eventField.stringValue
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                watchKeys: watchGroupsButton.state == .on
                    ? ImAccount.groupWatchKey
                    : "none"
            )
        )
    }

    private func label(_ text: String, y: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: 0, y: y, width: 116, height: 18)
        label.alignment = .right
        label.font = Theme.font(12, .medium)
        label.textColor = Theme.textSecondary
        return label
    }

    private func suggestedProfileName() -> String {
        let index = userCombo.indexOfSelectedItem
        if index >= 0 && index < larkProfiles.count,
           larkProfiles[index].displayName == userCombo.stringValue {
            return larkProfiles[index].profileName
        }
        let user = userCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? "Lark profile" : "Lark · \(user)"
    }

    private func suggestedEventCommand() -> String {
        let index = userCombo.indexOfSelectedItem
        let selected = index >= 0 && index < larkProfiles.count
            && larkProfiles[index].displayName == userCombo.stringValue
            ? larkProfiles[index]
            : nil
        let account = ImAccount(
            provider: (providerPopup.titleOfSelectedItem ?? "Lark").lowercased(),
            cliPath: cliField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            userLabel: userCombo.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines),
            appName: selected?.appName ?? ""
        )
        return account.resolvedEventCommand
    }

    /// Keeps the pre-filled command in step with the CLI/app pickers until the
    /// user types their own; after that the field is theirs.
    private func refreshEventDefault() {
        guard !eventWasEdited else { return }
        eventField.stringValue = suggestedEventCommand()
    }

    private func refreshHint() {
        let source: String
        if larkProfiles.isEmpty {
            let whereText = configPaths.isEmpty
                ? "No Lark CLI config found in ~/.lark-cli/config.json."
                : "No signed-in Lark users in \(configPaths.joined(separator: ", "))."
            source = "\(whereText) Type a user name or open id below, or run `lark-cli` to sign in."
        } else {
            let path = configPaths.first ?? "~/.lark-cli/config.json"
            source = "\(larkProfiles.count) configured Lark user(s) found in \(path). Pick one or type another identifier."
        }

        // A disabled Create button needs a reason. Show duplicate/empty name
        // errors instead of the generic source hint.
        let rawName = nameField.stringValue
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if rawName.isEmpty {
            showHint("Profile name is required.", error: true)
        } else if existingNames.contains(String(rawName.prefix(40)).lowercased()) {
            showHint("A profile named “\(String(rawName.prefix(40)))” already exists.", error: true)
        } else {
            showHint(source, error: false)
        }
        onValidationChanged?(isValidProfile)
    }

    private func showHint(_ text: String, error: Bool) {
        hintLabel.stringValue = text
        hintLabel.textColor = error ? Theme.bad : Theme.textSecondary
    }

    @objc private func providerChanged() {
        refreshEventDefault()
        refreshHint()
    }

    @objc private func browseCLI() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use CLI"
        panel.message = "Choose the chat CLI executable."
        let current = (cliField.stringValue as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.cliField.stringValue = url.path
            self.nameWasEdited = self.nameField.stringValue != self.suggestedName
            self.refreshEventDefault()
            self.refreshHint()
            self.alertWindow?.makeKey()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = alertWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        let field = obj.object as? NSTextField
        if field === nameField {
            nameWasEdited = true
        } else if field === eventField {
            eventWasEdited = true
        } else if field === cliField {
            refreshEventDefault()
        } else if (obj.object as? NSComboBox) === userCombo, !nameWasEdited {
            suggestedName = suggestedProfileName()
            nameField.stringValue = suggestedName
        }
        refreshHint()
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        if !nameWasEdited {
            suggestedName = suggestedProfileName()
            nameField.stringValue = suggestedName
        }
        refreshEventDefault()
        refreshHint()
    }
}

final class OverlayController: NSObject, NSWindowDelegate, WKNavigationDelegate {
    let window: OverlayWindow
    let keyTape: KeyTapeView
    let statusLabel: NSTextField
    let targetLabel: NSTextField
    let terminalTitleLabel: NSTextField
    let directoryPopup: NSPopUpButton
    let modelPopup: NSPopUpButton
    let thinkingPopup: ThemedPopUpButton
    let modelRefreshButton: IconButton
    let pidLabel: NSTextField
    let tabBar: NSView
    let profilePopup: NSPopUpButton
    let tabScrollView: NSScrollView
    let tabContentView: NSView
    let newTabButton: IconButton
    let voiceButton: NSButton
    let imageButton: IconButton
    let attachButton: IconButton
    let sendButton: PillButton
    let attachmentChip: PillButton
    let closeButton: IconButton
    let minimizeButton: IconButton
    let maximizeButton: IconButton
    let hideButton: IconButton
    let compactButton: IconButton
    let compactRestoreButton: IconButton
    let compactHideButton: IconButton
    let compactPidLabel: NSTextField
    let compactContextLabel: PillCaption
    let compactBackdrop: NSVisualEffectView
    let panelButton: IconButton
    let settingsButton: IconButton
    let terminalButton: IconButton
    let topDivider: NSView
    let tabSeparator: NSView
    let sessionIcon: NSImageView
    let sessionPopup: NSPopUpButton
    let newSessionButton: IconButton
    /// IM profiles only: pulls the channel's threads and creates their sessions.
    let syncThreadsButton: IconButton
    /// IM profiles only: investigate incoming channel messages on their own and offer
    /// the drafted reply for confirmation.
    let autoInvestigateButton: IconButton
    /// Per-tab: parallel sessions (one pi per session, each in its own tab).
    let parallelSessionsButton: IconButton
    let sessionLabel: NSTextField
    let headerDivider: NSView
    let responseButton: NSButton
    let responseDivider: NSView
    let responseCopyButton: IconButton
    let responseDownloadButton: IconButton
    let responseExpandButton: IconButton
    let responseWebView: WKWebView
    let queryPopup: NSPopUpButton
    let thinkingButton: IconButton
    let commandPalette: CommandPaletteView
    let commandPalettePanel: CommandPalettePanel
    let inlinePicker: InlinePickerView
    let inlinePickerPanel: CommandPalettePanel
    let footerView: FooterView

    private var responseExpanded = false
    /// Last response-panel visibility seen in `layoutViews`, so a hide/show logs once.
    private var responsePanelShown: Bool?
    private var responseUserCollapsed = false
    private var responseText = ""
    private var sessionQueries: [SessionQuery] = []
    private var selectedQueryID: String?
    /// Latest assistant text in modes without per-tab state (tty/extension).
    private var latestResponseText = ""
    /// Images picked with the photo button, sent with the next prompt (RPC
    /// mode only). Cleared after a send or when switching tabs.
    private var pendingImages: [[String: Any]] = []
    private var pendingImageNames: [String] = []
    /// Captures `notify` records produced by the MCP command.
    private var mcpCaptureToken = 0
    private var mcpCaptureLines: [String] = []
    private var mcpCaptureUntil: Date?
    /// Local key monitor for copying selected text from the response WebView.
    private var responseCopyMonitor: Any?

    /// Footer numbers for modes without per-tab state (tty/extension), which
    /// come from the extension's `usage` event.
    private var eventContextTokens: Int?
    private var eventContextWindow: Int?
    private var eventTokensPerSecond: Double?
    private var eventEstimatedTokensPerSecond: Double?
    /// tty-mode reasoning level and its levels: the model's `thinkingLevelMap` is
    /// only readable from inside pi, so these arrive on the extension's event.
    private var eventThinkingLevel: String?
    private var eventThinkingLevels: [String] = []
    /// tty mode's cwd and model reference, also sent on the extension's `usage`
    /// event so the compact-view footer can show them without the header row.
    private var eventCWD: String?
    private var eventModel: String?
    /// Redraw the footer only when a displayed number actually changes, so a
    /// streamed turn does not repaint it on every token.
    private var footerSignature = ""

    private let speech = SpeechInput()
    private var voiceBase = ""
    private var voicePartial = ""

    let mode: Mode
    let directoryStore: DirectoryStore
    private let cliDirectory: String?
    private let tabStore = TabStore()
    private let profileStore = ProfileStore()
    private var profiles: [OverlayProfile] = []
    private var activeProfileName = ProfileStore.defaultName

    /// Entries whose directory is currently missing (unmounted volume, deleted
    /// project). Kept so the next write does not lose them.
    private var missingTabPaths: [String] = []
    let launcher = PiLauncher()
    private(set) var activeDirectory: URL
    private var terminalSessions: [String: PiSession] = [:]
    private var rpcTabs: [RpcTab] = []
    private var activeRpcTabID: UUID?
    private var activeRpcTab: RpcTab? { rpcTabs.first { $0.id == activeRpcTabID } }

    /// Tabs of profiles that are not currently visible. Keeping them (and their
    /// RPC children) alive lets a running turn finish after a profile switch.
    private struct ProfileRuntime {
        /// `var` because a chat tab can be created while the profile is parked.
        var tabs: [RpcTab]
        let activeTabID: UUID?
        let missingPaths: [String]
    }
    private var profileRuntime: [String: ProfileRuntime] = [:]
    /// One chat-event streamer per IM profile, keyed by profile name. Started the
    /// first time the profile is selected and then kept, so a parked profile
    /// keeps receiving messages while another one is on screen.
    private var imStreamers: [String: ImEventStreamer] = [:]
    /// Chat messages waiting for their profile to be active with an empty prompt
    /// box. Never auto-sent: an inbound message must not put words in pi's mouth
    /// without the user pressing Send.
    private var imInbox: [String: [String]] = [:]
    /// Which folder each chat owns and which session each thread got. Persisted, so
    /// a message event (which carries only `chat_id`) still resolves to a folder
    /// after a restart.
    private let imChats = ImChatStore()
    /// Display preferences outside profiles (e.g. the response style).
    private let uiStore = UiStore()
    /// The active tab's setting: parallel sessions are enabled per tab and saved with it
    /// in profiles.conf (`parallel` flag column), not globally.
    private var parallelSessionsEnabled: Bool {
        activeRpcTab?.parallelSessions ?? false
    }

    @objc private func toggleParallelSessions() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        tab.parallelSessions.toggle()
        debugLog("parallel sessions=\(tab.parallelSessions ? "on" : "off") tab=\(tabTitle(tab))")
        flashStatus(
            tab.parallelSessions ? "PARALLEL SESSIONS ON (THIS TAB)" : "PARALLEL SESSIONS OFF",
            tone: tab.parallelSessions ? .ok : .warn
        )
        saveOpenTabs()
        applyParallelSessionsButton()
        rebuildTabBar()
        updateStatusItem()
    }

    /// Env wins over the stored setting, so a style can be tried without saving it.
    private var responseStyle: ResponseStyle {
        if let raw = ProcessInfo.processInfo.environment["PI_OVERLAY_RESPONSE_STYLE"]?.lowercased(),
           let style = ResponseStyle(rawValue: raw) {
            return style
        }
        if let raw = uiStore.value("response_style")?.lowercased(),
           let style = ResponseStyle(rawValue: raw) {
            return style
        }
        return .classic
    }
    /// Retry bookkeeping for a subscription that died on its own (a 429 at subscribe, a
    /// dropped bus connection). Re-selecting the profile restarts dead children, but
    /// nothing did that while the profile simply stayed open, so the 429 that killed
    /// `bot_added` at startup left it dead for hours.
    /// Profiles whose channel event stream the user stopped from the footer. Kept in
    /// memory only, so starting the overlay again resumes streaming: the button is a
    /// "pause for now" control, not a saved setting.
    private var imStreamPaused: Set<String> = []
    private var imStreamRetries: [String: Int] = [:]
    private var imStreamRetryScheduled: Set<String> = []
    private static let imStreamRetryDelays: [TimeInterval] = [15, 45, 120]
    /// One thread sync at a time: each one is a handful of rate-limited API calls.
    private var syncInFlight = false
    /// Threads whose session is being created right now, so a burst of replies to a
    /// new thread makes one session and one root lookup.
    private var imThreadJobs: Set<String> = []
    private var pendingSessions: Set<String> = []
    private var dialogQueue: [(tabID: UUID, session: RpcSession, request: [String: Any])] = []
    private var dialogVisible = false
    /// Kept while the remote folder sheet is up.
    private var remoteBrowser: RemoteFolderBrowser?
    /// Rows behind the inline `/model` or `/session` picker, plus the id → action
    /// map used when a row is accepted.
    private var inlinePickerBaseRows: [InlinePickerRow] = []
    private var inlinePickerActions: [String: InlinePickerAction] = [:]
    /// Kept while the New IM Profile sheet is up; its controls are the sheet's
    /// target/action pairs, so it has to outlive beginSheetModal()'s return.
    private var imProfileEditor: ImProfileEditor?

    private var isSelfMode: Bool { mode == .selfHost || mode == .selfTerminal }

    /// Whether the visible profile carries a chat account, which is what the
    /// thread-sync button needs.
    private var activeProfileIsIm: Bool {
        FeatureFlags.im && profiles.first(where: { $0.name == activeProfileName })?.isIm == true
    }

    private func hasSession(for key: String) -> Bool {
        if mode == .selfHost {
            if rpcTabs.contains(where: { $0.locationKey == key && $0.session != nil }) {
                return true
            }
            return profileRuntime.values.contains { runtime in
                runtime.tabs.contains { $0.locationKey == key && $0.session != nil }
            }
        }
        return terminalSessions[key] != nil
    }

    /// Finds a tab in the visible profile or in any parked (background) one.
    private func rpcTab(withID id: UUID) -> RpcTab? {
        if let tab = rpcTabs.first(where: { $0.id == id }) { return tab }
        for runtime in profileRuntime.values {
            if let tab = runtime.tabs.first(where: { $0.id == id }) { return tab }
        }
        return nil
    }

    var ttyPath: String?
    var injector: TtyInjector?
    var appleInjector: AppleScriptInjector?
    var terminalInjector: AppleScriptInjector?

    private var isMinimized = false
    /// Compact view: the folder/model row and the sessions row are hidden, their
    /// info moves to the footer and /session, /model, /parallel and /new replace
    /// the controls. Toggled from the menu-bar icon's menu and saved in ui.conf.
    private var isCompactView = false
    // Maximize bookkeeping: the frame to return to, and the exact rect we
    // maximized to so a later user drag can clear the state.
    private var isMaximized = false
    private var preMaximizeFrame: NSRect?
    private var maximizedRect: NSRect?
    /// Compact capsule mode: only the textbox (and a small restore button) is
    /// visible; the window background is transparent.
    private var isCompact = false
    private var compactRestoreFrame: NSRect?
    /// Preview runs resize the window to render a PNG and must not write the
    /// frame autosave, so the user's real window frame is kept.
    private let isPreviewMode: Bool
    private var expandedHeight: CGFloat = 0
    private var sessionInfos: [PiSessionInfo] = []
    private var sessionLoadToken = 0
    /// Width of the rendered tab strip, used to keep the + next to the tabs.
    private var tabContentWidth: CGFloat = 0
    private var statusItem: NSStatusItem?

    /// Height of the window when collapsed. RPC mode keeps only the tab strip;
    /// the other modes keep their single header row, which carries the button.
    private var collapsedHeight: CGFloat { mode == .selfHost ? Theme.tabStripHeight : 44 }

    private var baseMinSize: NSSize {
        NSSize(width: 720, height: (mode == .selfHost ? 320 : 210) + Theme.footerHeight)
    }

    /// Window height the overlay opens at: the default for a fresh launch and
    /// for a saved frame that filled the screen. A saved frame always wins.
    /// Clamped to the screen's visible height.
    private static let defaultWindowHeight: CGFloat = 695

    var tape: [String] = []
    /// The pending prompt. Mirrors the text box: assigning it replaces the box
    /// contents (voice transcripts, tab switches, clearing after a send).
    var rawText: String = "" {
        didSet {
            if rawText != oldValue { keyTape.setText(rawText) }
        }
    }
    var sentBytes = 0
    var ttyFD: Int32 = -1

    init(mode: Mode, ttyPath: String?, directory: String?) {
        let store = DirectoryStore()
        let initialDirectory = store.resolveInitialDirectory(cliDirectory: directory)
        let selfMode = (mode == .selfHost || mode == .selfTerminal)

        self.mode = mode
        self.directoryStore = store
        self.cliDirectory = directory
        self.activeDirectory = initialDirectory
        self.ttyPath = ttyPath
        self.injector = ttyPath.map { TtyInjector(path: $0) }
        self.appleInjector = ttyPath.map { AppleScriptInjector(ttyPath: $0) }
        self.terminalInjector = ttyPath.map { AppleScriptInjector(ttyPath: $0) }
        self.isPreviewMode = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW"] != nil

        let visible = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(
            width: min(900, max(720, visible.width - 40)),
            height: min(
                Self.defaultWindowHeight,
                max(mode == .selfHost ? 320 : 210, visible.height - 40)
            )
        )
        let initialTabExtra: CGFloat = mode == .selfHost ? Theme.tabStripHeight : 0
        // Open centred on the visible frame. `visibleFrame` already excludes the
        // menu bar and Dock, and the `max` keeps a 12 pt gap at the bottom on
        // screens too short for a centred window.
        let origin = NSPoint(
            x: max(20, visible.midX - size.width / 2),
            y: max(visible.minY + 12, visible.midY - size.height / 2)
        )

        window = OverlayWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.appearance = NSAppearance(named: .aqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 720, height: (mode == .selfHost ? 320 : 210) + Theme.footerHeight)
        window.title = selfMode
            ? "pi · \(initialDirectory.lastPathComponent)"
            : "pi-overlay-native · \(ttyPath ?? "dry")"

        // Remember the size/position the user drags out. A preview run resizes the
        // window to render a PNG, so it must not persist that geometry over the
        // user's real frame.
        if !isPreviewMode {
            window.setFrameAutosaveName("PiOverlayWindow")
        }
        // One-time migration: earlier builds pinned the window 12 pt above the
        // bottom of the screen. A saved frame that is still exactly that anchor
        // means the user never moved the window, so re-centre it rather than
        // keeping the old position forever; a dragged frame is left alone.
        if !isPreviewMode, let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            var frame = window.frame
            if abs(frame.minY - (visible.minY + 12)) <= 1,
               abs(frame.midX - visible.midX) <= 1,
               frame.height < visible.height - 1 {
                frame.origin.y = visible.midY - frame.height / 2
                window.setFrame(frame, display: false)
            }
        }
        debugLog("window frame=\(NSStringFromRect(window.frame)) screen=\(NSStringFromRect((window.screen ?? NSScreen.main)?.visibleFrame ?? .zero))")
        if window.frame.width < window.minSize.width || window.frame.height < window.minSize.height {
            var restored = window.frame
            restored.size.width = max(restored.width, window.minSize.width)
            restored.size.height = max(restored.height, window.minSize.height)
            window.setFrame(restored, display: false)
        }

        // If a previous run quit while the window filled the screen, start from
        // the default centred frame instead of a screen-sized overlay.
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if window.frame.width >= visible.width - 1,
               window.frame.height >= visible.height - 1 {
                let width = min(900, max(window.minSize.width, visible.width - 40))
                let height = min(
                    Self.defaultWindowHeight,
                    max(window.minSize.height, visible.height - 40)
                )
                window.setFrame(
                    NSRect(
                        x: visible.midX - width / 2,
                        y: max(visible.minY + 12, visible.midY - height / 2),
                        width: width,
                        height: height
                    ),
                    display: false
                )
            }
        }

        // container
        let container = OverlayContainerView(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        container.wantsLayer = true
        container.layer?.backgroundColor = Theme.card.cgColor
        container.layer?.cornerRadius = 18
        container.layer?.masksToBounds = true
        container.layer?.borderColor = Theme.border.cgColor
        container.layer?.borderWidth = 1
        window.contentView = container

        // Translucent material behind the compact capsule. With a transparent
        // window this samples the desktop, so the textbox reads as glass
        // instead of a solid black bar.
        compactBackdrop = NSVisualEffectView(frame: .zero)
        compactBackdrop.material = .hudWindow
        compactBackdrop.blendingMode = .behindWindow
        compactBackdrop.state = .active
        compactBackdrop.wantsLayer = true
        compactBackdrop.layer?.masksToBounds = true
        compactBackdrop.isHidden = true
        container.addSubview(compactBackdrop, positioned: .below, relativeTo: nil)

        // status label
        statusLabel = StatusPillLabel(labelWithString: "READY")
        statusLabel.font = Theme.font(12, .semibold)
        statusLabel.textColor = .systemGreen
        statusLabel.frame = NSRect(x: 16, y: size.height - initialTabExtra - 26, width: 250, height: 20)
        container.addSubview(statusLabel)

        targetLabel = NSTextField(labelWithString: ttyPath.map { "TTY \($0)" }
            ?? (selfMode ? "STARTING PI…" : "DRY RUN"))
        targetLabel.font = Theme.mono(10, .regular)
        targetLabel.textColor = NSColor.systemGray
        targetLabel.frame = NSRect(x: 138, y: size.height - initialTabExtra - 25, width: 180, height: 18)
        container.addSubview(targetLabel)

        let termTitle = selfMode
            ? (initialDirectory.path as NSString).abbreviatingWithTildeInPath
            : (terminalInjector?.terminalWindowName() ?? "")
        terminalTitleLabel = NSTextField(labelWithString: termTitle)
        terminalTitleLabel.font = NSFont.systemFont(ofSize: 9)
        terminalTitleLabel.textColor = NSColor.systemGray
        terminalTitleLabel.lineBreakMode = .byTruncatingTail
        terminalTitleLabel.frame = NSRect(x: 326, y: size.height - initialTabExtra - 24, width: 240, height: 16)
        container.addSubview(terminalTitleLabel)

        // Directory dropdown (self mode only)
        let directoryButton = ThemedPopUpButton(
            frame: NSRect(x: 138, y: size.height - initialTabExtra - 28, width: 300, height: 24),
            pullsDown: true
        )
        directoryButton.symbolName = "folder.fill"
        directoryButton.symbolTint = NSColor(calibratedRed: 0.20, green: 0.47, blue: 0.93, alpha: 1)
        directoryButton.titleFont = Theme.font(12, .semibold)
        directoryPopup = directoryButton
        directoryPopup.controlSize = .regular
        directoryPopup.title = "📁 \(initialDirectory.lastPathComponent)"
        directoryPopup.toolTip = initialDirectory.path
        directoryPopup.isHidden = !selfMode
        container.addSubview(directoryPopup)

        // pi RPC child PID (self/RPC mode only)
        let chip = ChipLabel(labelWithString: "")
        chip.symbolName = "cpu"
        pidLabel = chip
        pidLabel.font = Theme.mono(10, .medium)
        pidLabel.textColor = Theme.textSecondary
        pidLabel.alignment = .left
        pidLabel.lineBreakMode = .byTruncatingHead
        pidLabel.isSelectable = true
        pidLabel.isHidden = mode != .selfHost
        container.addSubview(pidLabel)

        // Model dropdown (RPC self mode only)
        let modelButton = ThemedPopUpButton(
            frame: NSRect(x: 446, y: size.height - initialTabExtra - 28, width: 184, height: 24),
            pullsDown: false
        )
        modelButton.symbolName = "square.stack.3d.up.fill"
        modelButton.symbolTint = NSColor(calibratedRed: 0.35, green: 0.40, blue: 0.85, alpha: 1)
        modelButton.titleFont = Theme.font(12, .medium)
        modelPopup = modelButton
        modelPopup.controlSize = .regular
        modelPopup.addItem(withTitle: "Model…")
        modelPopup.isEnabled = false
        modelPopup.isHidden = mode != .selfHost
        modelPopup.toolTip = "Model for this pi RPC session"
        container.addSubview(modelPopup)

        // Reasoning-effort dropdown. Pi owns the level list; the overlay only
        // mirrors it, so there is nothing to persist here.
        let thinkingChoice = ThemedPopUpButton(
            frame: NSRect(x: 446, y: size.height - initialTabExtra - 28, width: Theme.thinkingPopupWidth, height: 24),
            pullsDown: false
        )
        thinkingChoice.symbolName = "brain"
        thinkingChoice.symbolTint = Theme.thinkingTint
        thinkingChoice.titleFont = Theme.font(12, .medium)
        thinkingPopup = thinkingChoice
        thinkingPopup.controlSize = .regular
        thinkingPopup.addItem(withTitle: "Reasoning…")
        thinkingPopup.isEnabled = false
        thinkingPopup.isHidden = !(mode == .selfHost || mode == .tty)
        thinkingPopup.toolTip = "Reasoning effort for this model"
        container.addSubview(thinkingPopup)

        modelRefreshButton = IconButton(
            symbol: "arrow.clockwise",
            size: 13,
            tint: Theme.textSecondary,
            tooltip: "Refresh the model list (restarts pi, resumes this session)"
        )
        modelRefreshButton.isHidden = mode != .selfHost
        container.addSubview(modelRefreshButton)

        // Saved sessions for this directory (RPC self mode only)
        sessionLabel = NSTextField(labelWithString: "Sessions")
        sessionLabel.font = Theme.font(12, .semibold)
        sessionLabel.textColor = Theme.text
        sessionLabel.alignment = .left
        sessionLabel.isHidden = mode != .selfHost
        container.addSubview(sessionLabel)

        let sessionsButton = ThemedPopUpButton(frame: .zero, pullsDown: false)
        sessionsButton.titleFont = Theme.font(12, .medium)
        sessionPopup = sessionsButton
        sessionPopup.controlSize = .regular
        sessionPopup.addItem(withTitle: "Sessions")
        sessionPopup.isEnabled = false
        sessionPopup.toolTip = "Saved pi sessions for this folder"
        sessionPopup.isHidden = mode != .selfHost
        container.addSubview(sessionPopup)

        // Start a fresh session (same as pi's /new) next to the sessions list.
        newSessionButton = IconButton(
            symbol: "plus",
            size: 15,
            tint: Theme.textSecondary,
            tooltip: "New session (like /new)"
        )
        newSessionButton.layer?.cornerRadius = Theme.fieldRadius
        newSessionButton.layer?.borderWidth = 1
        newSessionButton.layer?.borderColor = Theme.border.cgColor
        newSessionButton.baseFill = Theme.field
        newSessionButton.isHidden = mode != .selfHost
        newSessionButton.isEnabled = false
        container.addSubview(newSessionButton)

        // Sync threads: a chat's history can hold threads that started while the
        // overlay was not watching, so they need a catch-up path next to the live
        // event stream. IM profiles only — a workspace profile has no channel.
        syncThreadsButton = IconButton(
            symbol: "arrow.trianglehead.2.clockwise.rotate.90",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Sync threads from the channel into sessions"
        )
        syncThreadsButton.layer?.cornerRadius = Theme.fieldRadius
        syncThreadsButton.layer?.borderWidth = 1
        syncThreadsButton.layer?.borderColor = Theme.border.cgColor
        syncThreadsButton.baseFill = Theme.field
        syncThreadsButton.isHidden = true
        container.addSubview(syncThreadsButton)

        autoInvestigateButton = IconButton(
            symbol: "wand.and.stars",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Auto investigate new channel messages (the reply is confirmed before sending)"
        )
        autoInvestigateButton.layer?.cornerRadius = Theme.fieldRadius
        autoInvestigateButton.layer?.borderWidth = 1
        autoInvestigateButton.layer?.borderColor = Theme.border.cgColor
        autoInvestigateButton.baseFill = Theme.field
        autoInvestigateButton.isHidden = true
        container.addSubview(autoInvestigateButton)

        parallelSessionsButton = IconButton(
            symbol: "square.split.2x1",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Parallel sessions for this tab: each session gets its own pi in its own tab"
        )
        parallelSessionsButton.layer?.cornerRadius = Theme.fieldRadius
        parallelSessionsButton.layer?.borderWidth = 1
        parallelSessionsButton.layer?.borderColor = Theme.border.cgColor
        parallelSessionsButton.baseFill = Theme.field
        parallelSessionsButton.isHidden = mode != .selfHost
        container.addSubview(parallelSessionsButton)

        // Tab strip (RPC self mode only)
        tabBar = NSView(frame: .zero)
        tabBar.wantsLayer = true
        tabBar.layer?.backgroundColor = Theme.tabStrip.cgColor
        tabBar.isHidden = mode != .selfHost
        container.addSubview(tabBar)

        tabSeparator = NSView(frame: .zero)
        tabSeparator.wantsLayer = true
        tabSeparator.layer?.backgroundColor = Theme.border.cgColor
        tabBar.addSubview(tabSeparator)

        // Profile switcher: profiles are the parent of tabs and appear first in
        // the tab strip. The menu is rebuilt whenever the profile list changes.
        let profileButton = ThemedPopUpButton(
            frame: NSRect(x: 4, y: 1, width: 140, height: 24),
            pullsDown: true
        )
        profileButton.symbolName = "person.fill"
        profileButton.symbolTint = NSColor(calibratedRed: 0.20, green: 0.47, blue: 0.93, alpha: 1)
        profileButton.titleFont = Theme.font(12, .semibold)
        profilePopup = profileButton
        profilePopup.controlSize = .regular
        profilePopup.title = ProfileStore.defaultName
        profilePopup.toolTip = "Profile — its tabs are shown to the right"
        profilePopup.isHidden = mode != .selfHost
        tabBar.addSubview(profilePopup)

        tabScrollView = NSScrollView(frame: .zero)
        tabScrollView.hasHorizontalScroller = false
        tabScrollView.hasVerticalScroller = false
        tabScrollView.drawsBackground = false
        tabScrollView.borderType = .noBorder
        tabScrollView.autohidesScrollers = true
        tabBar.addSubview(tabScrollView)

        tabContentView = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 34))
        tabScrollView.documentView = tabContentView

        newTabButton = IconButton(
            symbol: "plus",
            size: 16,
            tint: Theme.textSecondary,
            tooltip: "New tab (Ctrl+T)"
        )
        newTabButton.isHidden = mode != .selfHost
        tabBar.addSubview(newTabButton)

        // Top-right icon cluster. In self mode these live in the tab strip so
        // they stay reachable when the overlay is collapsed.
        terminalButton = IconButton(
            symbol: "terminal",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Diagnostics — debug log, profiles.conf, agent directory"
        )
        panelButton = IconButton(
            symbol: "sidebar.right",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Toggle the Response panel"
        )
        settingsButton = IconButton(
            symbol: "gearshape",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Settings — session, model and reasoning"
        )
        settingsButton.setAccessibilityLabel("Settings")
        hideButton = IconButton(
            symbol: "eye.slash",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Hide the overlay — reopen it from the menu-bar icon"
        )
        hideButton.setAccessibilityLabel("Hide overlay")
        compactButton = IconButton(
            symbol: "sidebar.right",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Compact textbox mode — hide everything but the prompt",
            rotation: -90
        )
        compactButton.setAccessibilityLabel("Compact textbox mode")
        compactRestoreButton = IconButton(
            symbol: "arrow.up.left.and.arrow.down.right",
            size: 12,
            tint: NSColor.white,
            tooltip: "Restore the full overlay"
        )
        compactRestoreButton.hoverFill = NSColor.black.withAlphaComponent(0.85)
        compactRestoreButton.baseFill = NSColor.black.withAlphaComponent(0.55)
        compactRestoreButton.layer?.cornerRadius = 13
        compactRestoreButton.isHidden = true
        container.addSubview(compactRestoreButton)
        compactHideButton = IconButton(
            symbol: "eye.slash",
            size: 12,
            tint: NSColor.white,
            tooltip: "Hide the overlay — reopen it from the menu-bar icon"
        )
        compactHideButton.hoverFill = NSColor.black.withAlphaComponent(0.85)
        compactHideButton.baseFill = NSColor.black.withAlphaComponent(0.55)
        compactHideButton.layer?.cornerRadius = 13
        compactHideButton.isHidden = true
        container.addSubview(compactHideButton)
        compactContextLabel = PillCaption(labelWithString: "")
        compactContextLabel.symbolName = "person.fill"
        compactContextLabel.isHidden = true
        container.addSubview(compactContextLabel)
        compactPidLabel = NSTextField(labelWithString: "")
        compactPidLabel.font = Theme.mono(11, .medium)
        compactPidLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1)
        compactPidLabel.alignment = .right
        compactPidLabel.lineBreakMode = .byTruncatingHead
        compactPidLabel.isHidden = true
        minimizeButton = IconButton(
            symbol: "chevron.down",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Minimize to the tab strip (Cmd+M)"
        )
        maximizeButton = IconButton(
            symbol: "arrow.up.left.and.arrow.down.right",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Maximize the window"
        )
        closeButton = IconButton(
            symbol: "xmark",
            size: 14,
            tint: Theme.textSecondary,
            tooltip: "Close overlay"
        )
        for button in [terminalButton, panelButton, settingsButton, hideButton, compactButton, minimizeButton, maximizeButton, closeButton] {
            container.addSubview(button)
        }

        // Speak / image / attach buttons live inside the input card; the light
        // styling is applied by updatePromptChrome() once the controller is set up.
        voiceButton = NSButton(title: "", target: nil, action: nil)
        voiceButton.isBordered = false
        voiceButton.wantsLayer = true
        voiceButton.layer?.cornerRadius = 10
        voiceButton.layer?.borderWidth = 1
        voiceButton.layer?.borderColor = Theme.inputBorder.cgColor
        voiceButton.layer?.backgroundColor = Theme.inputRaised.cgColor
        voiceButton.imagePosition = .imageOnly
        voiceButton.imageScaling = .scaleProportionallyDown
        voiceButton.frame = NSRect(x: 0, y: 0, width: 34, height: 34)
        voiceButton.toolTip = "Speak (Option+V)"

        imageButton = IconButton(
            symbol: "photo",
            size: 15,
            tint: Theme.inputText,
            tooltip: "Attach an image to the next prompt"
        )
        imageButton.hoverFill = Theme.inputRaised
        attachButton = IconButton(
            symbol: "paperclip",
            size: 15,
            tint: Theme.inputText,
            tooltip: "Insert a file path into the prompt"
        )
        attachButton.hoverFill = Theme.inputRaised

        sendButton = PillButton(title: "⌘ ↵   Send", target: nil, action: nil)
        sendButton.fillColor = Theme.inputRaised
        sendButton.textColor = Theme.inputText
        sendButton.font = Theme.font(12, .semibold)
        sendButton.toolTip = "Send the prompt (Return)"

        attachmentChip = PillButton(title: "", target: nil, action: nil)
        attachmentChip.fillColor = Theme.inputRaised
        attachmentChip.textColor = Theme.inputMuted
        attachmentChip.font = Theme.font(10, .medium)
        attachmentChip.toolTip = "Clear attached images"
        attachmentChip.isHidden = true

        // key tape
        keyTape = KeyTapeView(frame: NSRect(x: 10, y: 10, width: size.width - 20, height: 120))
        keyTape.wantsLayer = true
        keyTape.layer?.cornerRadius = Theme.inputRadius
        keyTape.layer?.masksToBounds = true
        keyTape.addSubview(voiceButton)
        keyTape.addSubview(imageButton)
        keyTape.addSubview(attachButton)
        keyTape.addSubview(sendButton)
        keyTape.addSubview(attachmentChip)
        keyTape.addSubview(compactPidLabel)
        container.addSubview(keyTape)

        // Collapsible final-response panel under the key tape.
        responseButton = NSButton(title: "▸  Response", target: nil, action: nil)
        responseButton.isBordered = false
        responseButton.font = Theme.font(12, .semibold)
        responseButton.contentTintColor = Theme.text
        responseButton.alignment = .left
        responseButton.isHidden = true
        container.addSubview(responseButton)

        responseDivider = NSView(frame: .zero)
        responseDivider.wantsLayer = true
        responseDivider.layer?.backgroundColor = Theme.border.cgColor
        responseDivider.isHidden = true
        container.addSubview(responseDivider)

        // Prompt history: pick a previous question to see the answer that
        // followed it. Sits between the textbox and the response panel.
        let historyButton = ThemedPopUpButton(frame: .zero, pullsDown: false)
        historyButton.titleFont = Theme.font(12, .regular)
        queryPopup = historyButton
        queryPopup.controlSize = .regular
        queryPopup.addItem(withTitle: "Latest answer")
        queryPopup.isHidden = true
        queryPopup.isEnabled = false
        queryPopup.toolTip = "Show the answer for a previous prompt in this session"
        container.addSubview(queryPopup)

        thinkingButton = IconButton(
            symbol: "lightbulb",
            size: 14,
            tint: Theme.textTertiary,
            tooltip: "Show thinking (reasoning)"
        )
        thinkingButton.isHidden = mode != .selfHost
        container.addSubview(thinkingButton)

        responseCopyButton = IconButton(
            symbol: "doc.on.doc",
            size: 13,
            tint: Theme.textSecondary,
            tooltip: "Copy the response"
        )
        responseDownloadButton = IconButton(
            symbol: "arrow.down.to.line",
            size: 13,
            tint: Theme.textSecondary,
            tooltip: "Save the response as Markdown"
        )
        responseExpandButton = IconButton(
            symbol: "arrow.up.left.and.arrow.down.right",
            size: 13,
            tint: Theme.textSecondary,
            tooltip: "Expand or collapse the response panel"
        )
        for button in [responseCopyButton, responseDownloadButton, responseExpandButton] {
            button.isHidden = true
            container.addSubview(button)
        }

        sessionIcon = NSImageView(frame: .zero)
        sessionIcon.image = Theme.symbol("bubble.left", size: 15, color: Theme.textSecondary)
        sessionIcon.imageScaling = .scaleProportionallyDown
        sessionIcon.isHidden = mode != .selfHost
        container.addSubview(sessionIcon)

        headerDivider = NSView(frame: .zero)
        headerDivider.wantsLayer = true
        headerDivider.layer?.backgroundColor = Theme.border.cgColor
        headerDivider.isHidden = mode != .selfHost
        container.addSubview(headerDivider)

        topDivider = NSView(frame: .zero)
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = Theme.border.cgColor
        container.addSubview(topDivider)

        commandPalette = CommandPaletteView(frame: .zero)
        commandPalettePanel = CommandPalettePanel()
        commandPalettePanel.contentView = commandPalette
        inlinePicker = InlinePickerView(frame: .zero)
        inlinePickerPanel = CommandPalettePanel()
        inlinePickerPanel.contentView = inlinePicker

        responseWebView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        responseWebView.wantsLayer = true
        responseWebView.layer?.cornerRadius = Theme.responseRadius
        responseWebView.layer?.borderWidth = 1
        responseWebView.layer?.borderColor = Theme.border.cgColor
        responseWebView.layer?.masksToBounds = true
        responseWebView.isHidden = true
        container.addSubview(responseWebView)

        // Context usage + token rate, along the bottom edge under the panel.
        footerView = FooterView(frame: .zero)
        footerView.toolTip = "Context usage and output token rate"
        container.addSubview(footerView)

        super.init()

        isCompactView = !isPreviewMode && uiStore.value("compact_view") == "1"
        footerView.onImToggle = { [weak self] in self?.toggleImEventStream() }
        window.delegate = self
        keyTape.controller = self
        commandPalette.onAccept = { [weak self] command in
            self?.acceptCommand(command)
        }
        inlinePicker.onAccept = { [weak self] row in
            self?.acceptInlinePickerRow(row)
        }
        responseCopyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard let self else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isCopyChord = (mods.contains(.control) || mods.contains(.command))
                && !mods.contains(.shift)
                && !mods.contains(.option)
                && event.charactersIgnoringModifiers?.lowercased() == "c"
            guard isCopyChord,
                  let webView = self.responseWebViewIfFocused() else {
                return event
            }
            self.copySelectionFromResponse(webView)
            return nil
        }
        keyTape.onStatusChange = { [weak self] _ in self?.updateSendButton() }
        // native caret; no manual blink timer needed.
        voiceButton.target = self
        voiceButton.action = #selector(toggleVoice)
        voiceButton.sendAction(on: [.leftMouseDown])
        updatePromptChrome()
        imageButton.target = self
        imageButton.action = #selector(attachImage)
        attachButton.target = self
        attachButton.action = #selector(attachFiles)
        sendButton.target = self
        sendButton.action = #selector(sendFromButton)
        attachmentChip.target = self
        attachmentChip.action = #selector(clearAttachments)
        terminalButton.target = self
        terminalButton.action = #selector(showDiagnosticsMenu(_:))
        compactButton.target = self
        compactButton.action = #selector(toggleCompact)
        compactRestoreButton.target = self
        compactRestoreButton.action = #selector(toggleCompact)
        compactHideButton.target = self
        compactHideButton.action = #selector(hideOverlay)
        panelButton.target = self
        panelButton.action = #selector(toggleResponse)
        settingsButton.target = self
        settingsButton.action = #selector(showSettingsMenu(_:))
        responseCopyButton.target = self
        responseCopyButton.action = #selector(copyResponse)
        responseDownloadButton.target = self
        responseDownloadButton.action = #selector(downloadResponse)
        responseExpandButton.target = self
        responseExpandButton.action = #selector(toggleResponse)
        closeButton.target = self
        closeButton.action = #selector(closeApp)
        closeButton.sendAction(on: [.leftMouseDown])
        minimizeButton.target = self
        minimizeButton.action = #selector(toggleMinimize)
        minimizeButton.sendAction(on: [.leftMouseDown])
        maximizeButton.target = self
        maximizeButton.action = #selector(toggleMaximize)
        maximizeButton.sendAction(on: [.leftMouseDown])
        updateMinimizeButton()
        updateMaximizeButton()
        hideButton.target = self
        hideButton.action = #selector(hideOverlay)
        hideButton.sendAction(on: [.leftMouseDown])
        responseButton.target = self
        responseButton.action = #selector(toggleResponse)
        responseButton.sendAction(on: [.leftMouseDown])
        queryPopup.target = self
        queryPopup.action = #selector(querySelected(_:))
        modelRefreshButton.target = self
        modelRefreshButton.action = #selector(refreshModels)
        thinkingPopup.target = self
        thinkingPopup.action = #selector(thinkingLevelSelected(_:))
        thinkingButton.target = self
        thinkingButton.action = #selector(toggleThinking)
        newTabButton.target = self
        newTabButton.action = #selector(openNewTab)
        newSessionButton.target = self
        newSessionButton.action = #selector(newSession)
        newSessionButton.sendAction(on: [.leftMouseDown])

        syncThreadsButton.target = self
        syncThreadsButton.action = #selector(syncChatThreads)
        syncThreadsButton.sendAction(on: [.leftMouseDown])

        autoInvestigateButton.target = self
        autoInvestigateButton.action = #selector(toggleAutoInvestigate)
        autoInvestigateButton.sendAction(on: [.leftMouseDown])

        parallelSessionsButton.target = self
        parallelSessionsButton.action = #selector(toggleParallelSessions)
        parallelSessionsButton.sendAction(on: [.leftMouseDown])
        responseWebView.navigationDelegate = self
        responseWebView.loadHTMLString(Self.markdownHTML(style: responseStyle), baseURL: nil)

        if isSelfMode {
            rebuildDirectoryMenu()
        }

        layoutViews()
        startIPCReader()
        window.makeKeyAndOrderFront(nil)
        keyTape.focusTextView()

        // tty mode is a prompt for a terminal that already runs pi, so the header
        // row and the response panel have nothing to show. Open as the capsule;
        // ⤢ restores the full window.
        if mode == .tty {
            enterCompact()
        }
    }

    /// Default status when no transient message is showing. Input is always
    /// enabled while the overlay has focus, so there is no capture state.
    private func showIdleStatus() {
        switch mode {
        case .selfHost:
            guard let tab = activeRpcTab else {
                statusLabel.stringValue = "READY"
                statusLabel.textColor = .systemGreen
                updateFooter()
                return
            }
            if tab.isLaunching {
                statusLabel.stringValue = tab.isRemote ? "CONNECTING…" : "STARTING PI"
                statusLabel.textColor = .systemOrange
            } else if tab.directory == nil {
                statusLabel.stringValue = "SELECT PROJECT"
                statusLabel.textColor = .systemOrange
            } else if let tool = tab.activeTool {
                // A tool call is a held status too: pi streams nothing until the
                // command returns. The seconds tick here, where updating is free.
                let seconds = max(0, Int(Date().timeIntervalSince(tool.startedAt)))
                statusLabel.stringValue = "RUNNING \(tool.name.uppercased()) · \(seconds)s"
                statusLabel.textColor = .systemOrange
            } else if tab.session == nil, tab.exitStatus != nil {
                statusLabel.stringValue = tab.isRemote ? "SSH/PI EXITED" : "PI EXITED"
                statusLabel.textColor = .systemRed
            } else if tab.session == nil {
                statusLabel.stringValue = "NO PI SESSION"
                statusLabel.textColor = .systemOrange
            } else if tab.isCompacting {
                // Held status: the summary is a model call, not a flash.
                statusLabel.stringValue = "COMPACTING"
                statusLabel.textColor = .systemOrange
            } else {
                statusLabel.stringValue = "READY"
                statusLabel.textColor = .systemGreen
            }
        case .selfTerminal:
            if terminalSessions[activeDirectory.path] == nil {
                statusLabel.stringValue = "NO PI SESSION"
                statusLabel.textColor = .systemOrange
            } else {
                statusLabel.stringValue = "READY"
                statusLabel.textColor = .systemGreen
            }
        case .tty:
            if ttyPath == nil {
                statusLabel.stringValue = "NO PI SESSION"
                statusLabel.textColor = .systemOrange
            } else {
                statusLabel.stringValue = "READY"
                statusLabel.textColor = .systemGreen
            }
        default:
            statusLabel.stringValue = "READY"
            statusLabel.textColor = .systemGreen
        }
        // Compact view mirrors this message in the footer where the status pill is hidden.
        updateFooter()
    }

    /// Opens the terminal injector and starts a session when one is configured.
    /// Typing never needs to be enabled: the key view only receives keys while
    /// the overlay window is focused.
    func prepareInput() {
        if mode == .tty, let inj = injector {
            if !inj.openIfNeeded() {
                statusLabel.stringValue = "TTY OPEN ERROR"
                statusLabel.textColor = .systemRed
            } else {
                statusLabel.stringValue = "READY"
                statusLabel.textColor = .systemGreen
            }
        } else if mode == .selfHost {
            // Blank tabs wait for a directory pick; sessions are started above.
            if let tab = activeRpcTab, tab.session == nil, let directory = tab.directory {
                startRpcSession(in: tab, directory: directory, resumeLatest: true)
            }
        } else if mode == .selfTerminal, terminalSessions[activeDirectory.path] == nil {
            switchSession(to: activeDirectory)
        }

        keyTape.needsDisplay = true
    }

    /// Icon tint for controls sitting on the prompt card: secondary grey on
    /// the white card, light grey on the dark compact capsule.
    private var promptIconTint: NSColor {
        isCompact ? Theme.inputText : Theme.textSecondary
    }

    /// Restyles the controls inside the prompt card to match the card itself.
    /// Called once at setup and whenever the capsule mode toggles.
    private func updatePromptChrome() {
        let light = !isCompact
        voiceButton.layer?.borderColor = (light ? Theme.border : Theme.inputBorder).cgColor
        voiceButton.layer?.backgroundColor = (light ? Theme.fieldAlt : Theme.inputRaised).cgColor
        imageButton.hoverFill = light ? Theme.fieldAlt : Theme.inputRaised
        attachButton.hoverFill = light ? Theme.fieldAlt : Theme.inputRaised
        attachmentChip.fillColor = light ? Theme.fieldAlt : Theme.inputRaised
        attachmentChip.textColor = light ? Theme.textSecondary : Theme.inputMuted
        updateVoiceButton(listening: speech.isListening)
        let iconTint = promptIconTint
        imageButton.setSymbol(
            pendingImages.isEmpty ? "photo" : "photo.fill",
            size: 15,
            tint: pendingImages.isEmpty ? iconTint : Theme.accent
        )
        attachButton.setSymbol("paperclip", size: 15, tint: iconTint)
        updateSendButton()
    }

    private func updateVoiceButton(listening: Bool) {
        let tint = listening ? NSColor.systemRed : promptIconTint
        voiceButton.image = Theme.symbol(
            listening ? "waveform" : "mic.fill",
            size: 15,
            color: tint
        )
        voiceButton.contentTintColor = tint
        voiceButton.toolTip = listening
            ? "Stop listening (Option+V)"
            : "Speak (Option+V)"
        voiceButton.setAccessibilityLabel("Speak")
    }

    // MARK: - Self mode sessions

    func startInitialSelfSession() {
        guard isSelfMode else { return }

        if mode == .selfHost, rpcTabs.isEmpty {
            loadProfiles()

            // The profile opened at launch counts as selected, so its chat stream
            // starts now rather than on the first manual switch away and back.
            ensureImStreamer(for: activeProfileName, reason: "launch")

            // An explicit --dir beats the saved tabs.
            let explicitDirectory = cliDirectory != nil ? activeDirectory : nil
            if restoreOpenTabs() {
                if let explicitDirectory { switchSession(to: explicitDirectory) }
                return
            }
            let tab = makeBlankTab()
            rpcTabs.append(tab)
            activateRpcTab(tab)
        }
        switchSession(to: activeDirectory)
    }

    // MARK: - Profiles

    /// Loads profiles.conf, importing the legacy tabs.conf into a "default"
    /// profile on first run.
    private func loadProfiles() {
        guard mode == .selfHost else { return }

        let loaded = profileStore.load()
        if loaded.profiles.isEmpty {
            if !FileManager.default.fileExists(atPath: profileStore.url.path) {
                // First run with profiles: bring the legacy tab list into a
                // profile named "default".
                let legacy = tabStore.load()
                let tabs = legacy.map {
                    ProfileTab(path: $0.path, active: $0.active, session: $0.session)
                }
                profiles = [OverlayProfile(name: ProfileStore.defaultName, tabs: tabs)]
                activeProfileName = ProfileStore.defaultName
                debugLog("profiles.conf: imported \(tabs.count) tab(s) from tabs.conf")
            } else {
                profiles = [OverlayProfile(name: ProfileStore.defaultName, tabs: [])]
                activeProfileName = ProfileStore.defaultName
            }
        } else {
            profiles = loaded.profiles
            activeProfileName = loaded.active
        }

        if profiles.isEmpty {
            profiles = [OverlayProfile(name: ProfileStore.defaultName, tabs: [])]
        }
        if !profiles.contains(where: { $0.name == activeProfileName }) {
            activeProfileName = profiles[0].name
        }

        let legacyImStore = importLegacyImProfiles()
        if profileStore.save(active: activeProfileName, profiles: profiles) {
            // Only retire the old file after the merged profiles.conf is on disk.
            legacyImStore?.archive()
        }
        rebuildProfileMenu()
        debugLog(
            "profiles loaded active=\(activeProfileName) count=\(profiles.count) "
                + "tabs=\((profiles.first(where: { $0.name == activeProfileName })?.tabs.count ?? 0)) "
                + "im=\(profiles.filter { $0.isIm }.count)"
        )
    }

    /// The first IM build stored chat accounts in `im-profiles.conf`, separately
    /// from tab profiles. Fold them into `profiles.conf` once; they become
    /// ordinary profiles (with no tabs yet) that also know their CLI/account.
    private func importLegacyImProfiles() -> LegacyImProfileStore? {
        let legacyStore = LegacyImProfileStore()
        guard legacyStore.exists() else { return nil }

        let legacy = legacyStore.load()
        guard !legacy.isEmpty else {
            debugLog("legacy im-profiles.conf has no valid profiles")
            return nil
        }

        var imported = 0
        for old in legacy {
            let account = ImAccount(
                provider: old.provider,
                cliPath: old.cliPath,
                userID: old.userID,
                userLabel: old.userLabel,
                appID: old.appID,
                appName: old.appName
            )
            if let index = profiles.firstIndex(where: { $0.name == old.name }) {
                if profiles[index].im == nil {
                    profiles[index].im = account
                    imported += 1
                }
            } else {
                profiles.append(OverlayProfile(name: old.name, tabs: [], im: account))
                imported += 1
            }
        }

        debugLog("legacy im-profiles.conf imported \(imported) profile(s)")
        return legacyStore
    }

    /// Rebuilds the tab strip from the active profile. Only the active tab gets
    /// a live pi child at launch; the rest start when they are first selected.
    @discardableResult
    private func restoreOpenTabs() -> Bool {
        guard let profile = profiles.first(where: { $0.name == activeProfileName }) else {
            return false
        }

        var seen = Set<String>()
        var restored: [(tab: RpcTab, active: Bool)] = []

        for entry in profile.tabs {
            let location = TabLocationCodec.decode(entry.path)
            let url: URL
            if let host = location.host {
                // Remote folders are not checked locally. Tabs are stored with
                // the absolute path returned by the connect flow; skip a
                // hand-edited `~` entry rather than mis-resolving it locally.
                guard location.path.hasPrefix("/") else {
                    debugLog("profiles.conf: skipping remote entry without absolute path \(entry.path)")
                    missingTabPaths.append(entry.path)
                    continue
                }
                url = URL(fileURLWithPath: location.path)
                debugLog("profiles.conf: restoring remote \(host.display):\(location.path)")
            } else {
                guard let normalized = directoryStore.normalize(location.path) else {
                    debugLog("profiles.conf: skipping missing directory \(entry.path)")
                    missingTabPaths.append(entry.path)
                    continue
                }
                url = normalized
            }
            let key = TabLocationCodec.encode(host: location.host, path: url.path)
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            let tab = makeBlankTab()
            tab.remoteHost = location.host
            tab.directory = url
            tab.sessionFile = entry.session
            tab.parallelSessions = entry.parallelSessions
            rpcTabs.append(tab)
            restored.append((tab, entry.active))
        }

        guard let first = restored.first else { return false }
        let active = restored.first(where: { $0.active })?.tab ?? first.tab
        if let directory = active.directory { activeDirectory = directory }
        debugLog(
            "profile restored name=\(activeProfileName) tabs=\(restored.count) "
                + "from \(profileStore.url.path)"
        )
        activateRpcTab(active)
        return true
    }

    /// Mirrors the active profile's tab strip into profiles.conf.
    private func saveOpenTabs() {
        guard mode == .selfHost else { return }
        // `renderPreview` replaces `profiles` and `rpcTabs` with seeded fakes and
        // then calls `rebuildTabBar()`, which lands here. Writing that state would
        // overwrite the user's real profiles.conf with the preview fixtures.
        guard !isPreviewMode else { return }
        guard let index = profiles.firstIndex(where: { $0.name == activeProfileName }) else {
            return
        }

        var tabs: [ProfileTab] = rpcTabs.compactMap { tab in
            guard tab.directory != nil else { return nil }
            return ProfileTab(
                path: tab.locationKey,
                active: tab.id == activeRpcTabID,
                session: tab.sessionFile,
                parallelSessions: tab.parallelSessions
            )
        }
        let live = Set(tabs.map { $0.path })
        for path in missingTabPaths where !live.contains(path) {
            tabs.append(ProfileTab(path: path, active: false, session: nil))
        }

        profiles[index].tabs = tabs
        profileStore.save(active: activeProfileName, profiles: profiles)
    }

    private func rebuildProfileMenu() {
        guard mode == .selfHost else { return }

        let menu = NSMenu()
        // For a pull-down button the first item supplies the visible title.
        let header = NSMenuItem(
            title: "👤 \(activeProfileName)",
            action: nil,
            keyEquivalent: ""
        )
        header.toolTip = "Profile — its tabs are shown to the right"
        menu.addItem(header)
        menu.addItem(.separator())

        // Local workspaces and chat accounts are different kinds of profile, so the
        // menu lists them in two sections instead of one mixed run of names.
        if FeatureFlags.im {
            addProfileSection(
                title: "Local profiles",
                profiles: profiles.filter { !$0.isIm },
                to: menu
            )
            addProfileSection(
                title: "Chat profiles",
                profiles: profiles.filter { $0.isIm },
                to: menu
            )
        } else {
            // Without the feature there is no chat/local distinction to make.
            addProfileSection(title: "Profiles", profiles: profiles, to: menu)
        }

        menu.addItem(.separator())

        // Chat messages are only ever counted, so they need a deliberate way out
        // of the queue. Neither item touches the prompt box or the running turn.
        let unread = imUnreadCount(activeProfileName)
        if unread > 0 {
            let copy = NSMenuItem(
                title: "Copy Newest Chat Message",
                action: #selector(copyNewestChatMessage),
                keyEquivalent: ""
            )
            copy.target = self
            copy.toolTip = "Put the newest unread chat message on the clipboard"
            menu.addItem(copy)

            let clear = NSMenuItem(
                title: "Clear Chat Messages (\(unread))",
                action: #selector(clearChatMessages),
                keyEquivalent: ""
            )
            clear.target = self
            clear.toolTip = "Drop the queued chat messages for this profile"
            menu.addItem(clear)
            menu.addItem(.separator())
        }

        let new = NSMenuItem(
            title: "New Profile…",
            action: #selector(newProfile),
            keyEquivalent: ""
        )
        new.target = self
        menu.addItem(new)

        if FeatureFlags.im {
            let newIm = NSMenuItem(
                title: "New IM Profile…",
                action: #selector(newImProfile),
                keyEquivalent: ""
            )
            newIm.target = self
            newIm.toolTip = "Configure a chat CLI and the account it should use"
            menu.addItem(newIm)
        }

        let rename = NSMenuItem(
            title: "Rename Profile…",
            action: #selector(renameProfile),
            keyEquivalent: ""
        )
        rename.target = self
        menu.addItem(rename)

        let delete = NSMenuItem(
            title: "Delete Profile…",
            action: #selector(deleteProfile),
            keyEquivalent: ""
        )
        delete.target = self
        delete.isEnabled = profiles.count > 1
        menu.addItem(delete)

        profilePopup.menu = menu
        // The button carries the chat marker; the menu itself is split into
        // sections, so the items do not need one.
        profilePopup.title = activeProfileIsIm ? "💬 \(activeProfileName)" : activeProfileName
        applyAutoInvestigateButton()
        var tooltip = "Profile: \(activeProfileName) — its tabs are shown to the right"
        if FeatureFlags.im, let im = profiles.first(where: { $0.name == activeProfileName })?.im {
            tooltip += "\n\(im.providerDisplayName) · \(im.cliPath)"
            tooltip += "\nAccount: \(im.accountDescription)"
            tooltip += "\n\(imStreamStatusLine(for: activeProfileName, account: im))"
            let unread = imUnreadCount(activeProfileName)
            if unread > 0 {
                tooltip += "\n\(unread) unread message(s)"
                if let newest = imInbox[activeProfileName]?.last {
                    let line = newest
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    tooltip += "\nNewest: “\(line.prefix(60))”"
                }
            }
        }
        profilePopup.toolTip = tooltip
        updateStatusItem()
    }

    /// One section of the profile menu: a disabled heading plus its profiles. An
    /// empty section adds nothing, so a workspace-only setup has no "Chat" heading.
    private func addProfileSection(
        title: String,
        profiles section: [OverlayProfile],
        to menu: NSMenu
    ) {
        guard !section.isEmpty else { return }
        menu.addItem(profileSectionHeader(title))

        for profile in section {
            let unread = imUnreadCount(profile.name)
            let item = NSMenuItem(
                title: unread > 0 ? "\(profile.name) (\(unread))" : profile.name,
                action: #selector(profileMenuItemSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = profile.name
            item.state = profile.name == activeProfileName ? .on : .off

            if FeatureFlags.im, let im = profile.im {
                var lines = [
                    "\(im.providerDisplayName) · \(im.cliPath)",
                    "Account: \(im.accountDescription)",
                    imStreamStatusLine(for: profile.name, account: im),
                ]
                if unread > 0 {
                    lines.append("\(unread) unread message(s)")
                    if let newest = imInbox[profile.name]?.last {
                        let line = newest
                            .replacingOccurrences(of: "\n", with: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        lines.append("Newest: “\(line.prefix(60))”")
                    }
                }
                lines.append("\(profile.tabs.count) tab(s)")
                item.toolTip = lines.joined(separator: "\n")
            } else {
                item.toolTip = "\(profile.tabs.count) tab(s)"
            }
            menu.addItem(item)
        }
    }

    /// Small, non-selectable heading. Attributed so it reads as a label rather than
    /// an item the user is expected to click.
    private func profileSectionHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: title.uppercased(),
            attributes: [
                .font: Theme.font(10, .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        item.isEnabled = false
        return item
    }

    @objc private func profileMenuItemSelected(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        switchProfile(to: name)
    }

    /// Swaps the whole tab strip for another profile. The outgoing profile's
    /// tabs are parked in memory (not stopped), so a running turn keeps going
    /// and switching back shows its result.
    private func switchProfile(
        to name: String,
        savingCurrent: Bool = true,
        discardingCurrent: Bool = false
    ) {
        guard mode == .selfHost,
              name != activeProfileName,
              profiles.contains(where: { $0.name == name }) else { return }

        if savingCurrent { saveOpenTabs() }

        let oldName = activeProfileName
        let oldTabs = rpcTabs

        if discardingCurrent {
            for tab in oldTabs {
                tab.stopAllSessions()
                tab.webView.navigationDelegate = nil
                tab.webView.removeFromSuperview()
            }
            profileRuntime.removeValue(forKey: oldName)
        } else {
            // Park the runtime; only the UI is detached.
            saveActiveTabState()
            for tab in oldTabs { tab.webView.isHidden = true }
            profileRuntime[oldName] = ProfileRuntime(
                tabs: oldTabs,
                activeTabID: activeRpcTabID,
                missingPaths: missingTabPaths
            )
        }

        rpcTabs = []
        activeRpcTabID = nil
        missingTabPaths = []

        injector?.closeAll()
        injector = nil
        appleInjector = nil
        terminalInjector = nil
        ttyPath = nil
        responseText = ""
        responseExpanded = false
        responseUserCollapsed = false
        latestResponseText = ""
        sessionQueries = []
        selectedQueryID = nil
        rawText = ""
        tape = []
        keyTape.agentStatus = .idle
        rebuildQueryMenu()
        updateResponseButton()
        renderMarkdown()

        activeProfileName = name
        rebuildProfileMenu()

        if let runtime = profileRuntime.removeValue(forKey: name) {
            rpcTabs = runtime.tabs
            missingTabPaths = runtime.missingPaths
            let active = runtime.tabs.first(where: { $0.id == runtime.activeTabID })
                ?? runtime.tabs.first
            if let active {
                activateRpcTab(active)
            } else {
                let blank = makeBlankTab()
                rpcTabs.append(blank)
                activateRpcTab(blank)
            }
        } else if !restoreOpenTabs() {
            let blank = makeBlankTab()
            rpcTabs.append(blank)
            activateRpcTab(blank)
        }

        rebuildTabBar()
        saveOpenTabs()
        layoutViews()
        focusOverlay()
        // First selection starts the streamer; later selections find it running.
        ensureImStreamer(for: activeProfileName, reason: "profile selected")
        debugLog("profile switched active=\(activeProfileName)")
    }

    private func askedProfileName(
        title: String,
        initial: String,
        completion: @escaping (String?) -> Void
    ) {
        if isMinimized { toggleMinimize() }

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Tabs opened in the overlay belong to this profile."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else {
                completion(nil)
                return
            }
            completion(field.stringValue)
        }
    }

    private func sanitizedProfileName(_ raw: String) -> String? {
        let name = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return String(name.prefix(40))
    }

    @objc private func newProfile() {
        askedProfileName(title: "New Profile", initial: "Profile \(profiles.count + 1)") { [weak self] raw in
            guard let self,
                  let name = raw.flatMap({ self.sanitizedProfileName($0) }) else { return }
            guard !self.profiles.contains(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) else {
                self.showAlert(
                    title: "Profile already exists",
                    message: "A profile named “\(name)” already exists."
                )
                return
            }

            self.saveOpenTabs()
            self.profiles.append(OverlayProfile(name: name, tabs: []))
            self.profileStore.save(active: self.activeProfileName, profiles: self.profiles)
            self.switchProfile(to: name)
        }
    }

    @objc private func newImProfile() {
        guard FeatureFlags.im else {
            flashStatus("IM PROFILES DISABLED", tone: .warn)
            return
        }
        if isMinimized { toggleMinimize() }

        let editor = ImProfileEditor(existingNames: Set(profiles.map { $0.name }))
        imProfileEditor = editor

        let alert = NSAlert()
        alert.messageText = "New IM Profile"
        alert.informativeText =
            "Choose the chat CLI and the account it should act as. "
            + "Lark accounts already signed in to lark-cli are listed."
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = editor.accessoryView
        alert.window.initialFirstResponder = editor.initialFirstResponder
        editor.alertWindow = alert.window
        editor.onValidationChanged = { [weak alert] valid in
            alert?.buttons.first?.isEnabled = valid
        }
        alert.buttons.first?.isEnabled = editor.isValidProfile

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer {
                self.imProfileEditor = nil
                self.focusOverlay()
            }
            guard response == .alertFirstButtonReturn else { return }
            guard let profile = editor.validatedProfile() else {
                self.showAlert(
                    title: "Could not create IM profile",
                    message: "Check the CLI path, user profile and profile name."
                )
                return
            }

            self.profiles.append(profile)
            self.profileStore.save(active: self.activeProfileName, profiles: self.profiles)
            self.switchProfile(to: profile.name)
            if let im = profile.im {
                debugLog(
                    "im profile created name=\(profile.name) cli=\(im.cliPath) "
                        + "user=\(im.userLabel) id=\(im.userID)"
                )
            }
        }
    }

    @objc private func renameProfile() {
        guard let index = profiles.firstIndex(where: { $0.name == activeProfileName }) else {
            return
        }
        let oldName = profiles[index].name
        askedProfileName(title: "Rename Profile", initial: oldName) { [weak self] raw in
            guard let self,
                  let name = raw.flatMap({ self.sanitizedProfileName($0) }),
                  name != oldName else { return }
            guard !self.profiles.contains(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) else {
                self.showAlert(
                    title: "Profile already exists",
                    message: "A profile named “\(name)” already exists."
                )
                return
            }

            self.profiles[index].name = name
            self.activeProfileName = name
            if let runtime = self.profileRuntime.removeValue(forKey: oldName) {
                self.profileRuntime[name] = runtime
            }
            self.profileStore.save(active: name, profiles: self.profiles)
            // The streamer hands the profile name to its child through the
            // environment, so a rename gets a fresh child instead of one that
            // still believes it belongs to the old profile.
            self.renameImStreamer(from: oldName, to: name)
            self.rebuildProfileMenu()
        }
    }

    @objc private func deleteProfile() {
        guard profiles.count > 1,
              let index = profiles.firstIndex(where: { $0.name == activeProfileName }) else {
            return
        }

        if isMinimized { toggleMinimize() }

        let alert = NSAlert()
        alert.messageText = "Delete profile “\(activeProfileName)”?"
        alert.informativeText =
            "Its tabs and pi processes will be stopped. Saved conversations stay on disk."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }

            let deleted = self.profiles[index].name
            self.profiles.remove(at: index)
            let next = self.profiles[min(index, self.profiles.count - 1)].name
            self.profileStore.save(active: next, profiles: self.profiles)
            self.stopImStreamer(named: deleted)
            self.switchProfile(to: next, savingCurrent: false, discardingCurrent: true)
        }
    }

    private func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - IM event stream

    /// Starts the profile's event streamer the first time that profile is
    /// selected. A running streamer is reused and a dead one replaced.
    ///
    /// `lark-cli event consume` holds a subscription on the local event-bus
    /// daemon, so a second copy of the same command would deliver every message
    /// twice; that is why this never starts what is already running (and why the
    /// start is not tied to the profile becoming visible again).
    private func ensureImStreamer(for name: String, reason: String) {
        guard FeatureFlags.im else { return }
        guard mode == .selfHost, !isPreviewMode else { return }
        guard let account = profiles.first(where: { $0.name == name })?.im else { return }
        // No default for this provider and nothing configured: say so in the log
        // and leave the tooltip at "no event command configured" instead of
        // reporting a launch failure.
        guard !account.resolvedEventCommands.isEmpty else {
            let why = account.isEventStreamDisabled ? "disabled" : "no event command"
            debugLog("im stream skipped profile=\(name) reason=\(why)")
            return
        }
        guard !imStreamPaused.contains(name) else {
            debugLog("im stream skipped profile=\(name) reason=paused from the footer")
            return
        }

        // The mention detector needs the bot's own open id; resolve it in the
        // background the first time this profile's stream starts.
        learnImBotIdentity(profile: name, account: account)
        // Chats first seen through a message share the profile folder until their name
        // is known; give them their own folder and tab.
        repairImChatFolders(profile: name, account: account)

        if let existing = imStreamers[name] {
            // Any child still up is reused as-is; only missing ones are launched.
            // Re-selecting the profile is therefore also the retry for a single
            // dead subscription while its sibling kept running.
            let before = existing.pids
            existing.start()
            if existing.pids != before {
                debugLog(
                    "im stream resumed profile=\(name) reason=\(reason) "
                        + "pids=\(existing.pids)"
                )
                rebuildProfileMenu()
                updateStatusItem()
            }
            return
        }

        let streamer = ImEventStreamer(profileName: name, account: account)
        streamer.onEvent = { [weak self] event in
            // A working subscription resets the backoff.
            self?.imStreamRetries[name] = 0
            self?.handleImEvent(event, profile: name)
        }
        streamer.onExit = { [weak self] command, status in
            guard let self else { return }
            debugLog(
                "im stream ended profile=\(name) status=\(status) command=\(command)"
            )
            self.rebuildProfileMenu()
            self.updateStatusItem()
            if name == self.activeProfileName, !self.imStreamPaused.contains(name) {
                self.flashStatus(status == 0 ? "IM STREAM CLOSED" : "IM STREAM EXITED", tone: .warn)
            }
            self.updateFooter()
            self.scheduleImStreamRetry(profile: name, streamer: streamer)
        }
        // Store before starting: `start()` can fail, and the tooltip should be
        // able to say why instead of claiming the profile has no stream. The next
        // selection replaces this entry and retries.
        imStreamers[name] = streamer
        imStreamRetries[name] = 0
        let started = streamer.start()
        debugLog(
            "im stream \(started ? "started" : "failed") profile=\(name) "
                + "reason=\(reason) pids=\(streamer.pids) commands=\(streamer.commands)"
        )
        if !started, name == activeProfileName {
            flashStatus("IM STREAM FAILED", tone: .warn)
        }
        rebuildProfileMenu()
        updateStatusItem()
    }

    /// Retries a subscription that died on its own, with backoff and a cap.
    ///
    /// `lark-cli event consume` exits when its subscribe call fails — a 429 on the token
    /// endpoint is enough — and the child then stays dead until something restarts it.
    /// Only a child that stopped while the profile is still live is retried; an explicit
    /// stop (delete profile, quit, rename) takes the streamer out of `imStreamers`, so
    /// this returns immediately.
    private func scheduleImStreamRetry(profile: String, streamer: ImEventStreamer) {
        guard imStreamers[profile] === streamer else { return }
        guard !imStreamPaused.contains(profile) else { return }
        let attempts = imStreamRetries[profile, default: 0]
        guard attempts < Self.imStreamRetryDelays.count else {
            debugLog("im stream retry give-up profile=\(profile) attempts=\(attempts)")
            return
        }
        guard imStreamRetryScheduled.insert(profile).inserted else { return }
        let delay = Self.imStreamRetryDelays[min(attempts, Self.imStreamRetryDelays.count - 1)]
        imStreamRetries[profile] = attempts + 1
        debugLog(
            "im stream retry scheduled profile=\(profile) attempt=\(attempts + 1) "
                + "delay=\(Int(delay))s"
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak streamer] in
            guard let self else { return }
            self.imStreamRetryScheduled.remove(profile)
            guard let streamer, self.imStreamers[profile] === streamer else { return }
            let before = streamer.pids
            streamer.start()
            if streamer.pids != before {
                // The counter is only reset by a working stream (`onEvent`) or a fresh
                // start, not by the launch itself: a child that dies at once would
                // otherwise keep retrying every 15 s forever.
                debugLog(
                    "im stream retried profile=\(profile) pids=\(streamer.pids) "
                        + "of \(streamer.commands.count)"
                )
                self.rebuildProfileMenu()
                self.updateStatusItem()
            }
        }
    }

    /// Stops and forgets a profile's streamer and its pending messages. Used when
    /// the profile is deleted or the app quits; switching profiles deliberately
    /// leaves the streamer running.
    private func stopImStreamer(named name: String) {
        imStreamers.removeValue(forKey: name)?.stop()
        imInbox.removeValue(forKey: name)
        imStreamRetries.removeValue(forKey: name)
        imStreamRetryScheduled.remove(name)
        imStreamPaused.remove(name)
    }

    /// Moves a stream to the profile's new name. The child keeps the environment
    /// it was launched with (the profile name there is informational), because
    /// stopping and starting it would briefly run two subscribers and deliver
    /// messages twice — the one thing the streamer must not do. A child that dies
    /// later restarts under the new name.
    private func renameImStreamer(from oldName: String, to name: String) {
        if let queued = imInbox.removeValue(forKey: oldName) { imInbox[name] = queued }
        if let streamer = imStreamers.removeValue(forKey: oldName) { imStreamers[name] = streamer }
    }

    /// Status line for the profile tooltip.
    private func imStreamStatusLine(for name: String, account: ImAccount) -> String {
        if let streamer = imStreamers[name] { return streamer.statusLine }
        if account.isEventStreamDisabled { return "Stream: disabled (event = none)" }
        if account.resolvedEventCommands.isEmpty {
            return "Stream: no event command configured"
        }
        let count = account.resolvedEventCommands.count
        return "Stream: \(count) subscriber(s), start when the profile is selected"
    }

    private func imUnreadCount(_ name: String) -> Int {
        imInbox[name]?.count ?? 0
    }

    /// Routes one streamed event. The streamer is generic — any command that
    /// prints NDJSON — so the record shape is duck-typed (see `ImEventPayload`).
    private func handleImEvent(_ event: [String: Any], profile: String) {
        let kind = ImEventPayload.kind(from: event)
        // Mentions are rare, so logging them is cheap and makes "the mention never
        // arrived" distinguishable from "it arrived and was not recognised".
        let mentionIDs = ImEventPayload.mentionIDs(from: event)
        if mentionIDs.isEmpty {
            debugLog("im event profile=\(profile) kind=\(kind)")
        } else {
            let botID = imBotID(profile: profile, account: profiles.first { $0.name == profile }?.im)
            debugLog(
                "im event profile=\(profile) kind=\(kind) mentions="
                    + mentionIDs.map { String($0.prefix(14)) }.joined(separator: ",")
                    + " bot=\(botID.isEmpty ? "-" : String(botID.prefix(14)))"
                    + " mine=\(botID.isEmpty ? false : mentionIDs.contains(botID))"
            )
        }

        // The watchdog part: a chat the bot was just added to becomes a tab, so a
        // new group is reachable without hand-editing profiles.conf.
        if ImEventPayload.isGroupAddition(kind) {
            addChatTab(from: event, profile: profile)
            return
        }

        // Sessions come from the conversation, not from who sent the message: a mention
        // of this bot from the account's own user is still a direct request, and an own
        // message in a channel is still a conversation. This used to run *after* the
        // self filter below, so every mention typed by the logged-in user was dropped
        // before a session could be created.
        openConversationSession(from: event, profile: profile)

        // The inbox is different: a bridge that echoes the account's own replies would
        // feed the assistant its own output, so self-sent text is not queued.
        let ownUserID = profiles.first(where: { $0.name == profile })?.im?.userID ?? ""
        let sender = ImEventPayload.senderID(from: event)
        if !ownUserID.isEmpty, sender == ownUserID {
            debugLog("im event profile=\(profile) kind=\(kind) skipped=self (inbox only)")
            updateStatusItem()
            return
        }

        let text = ImEventPayload.messageText(from: event)
        guard !text.isEmpty else {
            // A lifecycle event with no body (ready, member left, reaction): the
            // streamer already counted it, which is what proves the pipe is alive.
            updateStatusItem()
            updateFooter()
            return
        }

        enqueueImMessage(text, profile: profile)
        maybeAutoInvestigate(event: event, profile: profile, text: text)
        updateStatusItem()
        updateFooter()
    }

    /// Creates the tab for a chat the bot was added to.
    ///
    /// A tab is a working directory, so the group gets a folder of its own —
    /// `<root>/<group name>` — and pi starts there lazily when the tab is first
    /// selected. An existing folder for the same chat is reused rather than
    /// re-created, and the tab is added without stealing focus from whatever the
    /// user is doing.
    private func addChatTab(from event: [String: Any], profile: String) {
        guard mode == .selfHost, !isPreviewMode else { return }
        guard let info = ImEventPayload.chatAddition(from: event) else {
            debugLog("im chat added profile=\(profile) without chat_id, ignored")
            return
        }
        debugLog(
            "im chat added profile=\(profile) chat=\(info.chatID) name='\(info.name)'"
        )
        if info.name.isEmpty {
            // Not every `im.chat.member.bot.added_v1` record carries the chat's name. Ask
            // the chat list for it, then create the folder and the tab.
            resolveImChatName(chatID: info.chatID, profile: profile) { [weak self] name in
                self?.finishChatAddition(chatID: info.chatID, name: name, profile: profile)
            }
            return
        }
        finishChatAddition(chatID: info.chatID, name: info.name, profile: profile)
    }

    private func finishChatAddition(chatID: String, name: String, profile: String) {
        guard let folder = ensureChatFolder(chatID: chatID, name: name, profile: profile) else {
            return
        }
        debugLog(
            "im chat resolved profile=\(profile) chat=\(chatID) name='\(name)' "
                + "folder=\(folder.path)"
        )
        if profile == activeProfileName {
            flashStatus("NEW CHAT · \(folder.lastPathComponent)", tone: .ok)
        }
        updateStatusItem()
    }

    /// The chat's display name from Lark, for an event that did not carry one.
    private func resolveImChatName(
        chatID: String,
        profile: String,
        completion: @escaping (String) -> Void
    ) {
        guard let account = profiles.first(where: { $0.name == profile })?.im else {
            completion("")
            return
        }
        let command = imCommand(
            account,
            "im chats get --chat-id \(PiLauncher.shellQuote(chatID)) --format json"
        )
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = ImCLI.run(command, timeout: 20)
            var name = ""
            if result.status == 0,
               let json = self?.imJSON(result.stdout),
               let data = json["data"] as? [String: Any],
               let value = data["name"] as? String {
                name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                debugLog(
                    "im chat name lookup failed profile=\(profile) chat=\(chatID) "
                        + "status=\(result.status)"
                )
            }
            DispatchQueue.main.async { completion(name) }
        }
    }

    /// Gives every chat that is sharing the profile's own folder (first seen through a
    /// message, before its name was known) its own folder and tab. One `+chat-list` call
    /// when the stream starts, cached in im-chats.json, so it runs once per chat.
    private func repairImChatFolders(profile: String, account: ImAccount) {
        let rootMapped = imChats.chatIDs(profile: profile).filter { chatID in
            guard let folder = imChats.chatFolder(profile: profile, chatID: chatID),
                  let index = profiles.firstIndex(where: { $0.name == profile }) else { return false }
            return folder.standardizedFileURL.path == imRootDirectory(for: profiles[index])
                .standardizedFileURL.path
        }
        guard !rootMapped.isEmpty else { return }

        let command = imCommand(account, "im +chat-list --format json --page-all")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = ImCLI.run(command, timeout: 30)
            guard result.status == 0,
                  let json = self.imJSON(result.stdout),
                  let data = json["data"] as? [String: Any],
                  let chats = (data["chats"] ?? data["items"]) as? [[String: Any]] else {
                debugLog("im chat repair skipped profile=\(profile) status=\(result.status)")
                return
            }
            var names: [String: String] = [:]
            for chat in chats {
                if let id = chat["chat_id"] as? String,
                   let name = chat["name"] as? String,
                   !name.isEmpty {
                    names[id] = name
                }
            }
            DispatchQueue.main.async {
                var repaired = 0
                for chatID in rootMapped {
                    guard let name = names[chatID], !name.isEmpty else { continue }
                    if let folder = self.ensureChatFolder(chatID: chatID, name: name, profile: profile) {
                        repaired += 1
                        debugLog(
                            "im chat repaired profile=\(profile) chat=\(chatID) "
                                + "name='\(name)' folder=\(folder.path)"
                        )
                    }
                }
                if repaired > 0 {
                    if profile == self.activeProfileName {
                        self.flashStatus("CHAT FOLDERS REPAIRED", tone: .ok)
                    }
                    self.rebuildProfileMenu()
                    self.updateStatusItem()
                }
            }
        }
    }

    /// Resolves the folder a chat owns, creating it and its tab the first time the
    /// chat is seen, and remembers the mapping so a later message event (which
    /// carries only `chat_id`) can find it again.
    @discardableResult
    private func ensureChatFolder(chatID: String, name: String, profile: String) -> URL? {
        guard mode == .selfHost, !isPreviewMode else { return nil }
        guard let index = profiles.firstIndex(where: { $0.name == profile }) else { return nil }

        let root = imRootDirectory(for: profiles[index])
        let isRoot: (URL) -> Bool = {
            $0.standardizedFileURL.path == root.standardizedFileURL.path
        }

        // Known chat: the folder was created when the bot was added, possibly in an
        // earlier run of the overlay.
        if let known = imChats.chatFolder(profile: profile, chatID: chatID),
           FileManager.default.fileExists(atPath: known.path) {
            // A chat first seen through a message has no name and is mapped to the
            // profile's own folder. Once a name arrives it gets a folder of its own
            // instead of staying mixed into the root — otherwise adding a bot to such a
            // chat just reported "tab exists" at the root and no tab appeared.
            if name.isEmpty || name == chatID || !isRoot(known) {
                addChatTabIfMissing(known, profile: profile, index: index)
                return known
            }
            debugLog(
                "im chat folder upgraded profile=\(profile) chat=\(chatID) "
                    + "from=\(known.path) name=\(name)"
            )
        }

        // Without a name (a message event has only `chat_id`) the chat shares the
        // profile's own folder rather than getting a folder full of chat ids.
        let usableName = name == chatID ? "" : name
        let url = usableName.isEmpty
            ? root
            : root.appendingPathComponent(
                ImEventPayload.directoryName(for: usableName, chatID: chatID)
            )

        if url.path != root.path {
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                debugLog("im chat mkdir failed path=\(url.path): \(error.localizedDescription)")
                return nil
            }
        }
        imChats.setChatFolder(url, profile: profile, chatID: chatID)
        addChatTabIfMissing(url, profile: profile, index: index)
        return url
    }

    /// Adds the tab for a chat folder unless the profile already has it. One tab per
    /// folder: bot-added can arrive again (bot re-added), and the folder may already
    /// be open.
    private func addChatTabIfMissing(_ url: URL, profile: String, index: Int) {
        // Same encoding `RpcTab.locationKey` uses, so the dedupe compares alike.
        let key = TabLocationCodec.encode(host: nil, path: url.path)
        let liveKeys = Set(
            (profile == activeProfileName ? rpcTabs : (profileRuntime[profile]?.tabs ?? []))
                .map { $0.locationKey }
        )
        if liveKeys.contains(key) || profiles[index].tabs.contains(where: { $0.path == key }) {
            debugLog("im chat tab exists profile=\(profile) path=\(url.path)")
            return
        }

        let tab = makeBlankTab()
        tab.directory = url

        if profile == activeProfileName {
            rpcTabs.append(tab)
            rebuildTabBar()
            layoutViews()
            saveOpenTabs()
        } else {
            // Parked profile: keep the tab in its runtime so it is there when the
            // user switches back, and persist the path right away so a restart
            // between now and then does not lose the group.
            if var runtime = profileRuntime[profile] {
                runtime.tabs.append(tab)
                profileRuntime[profile] = runtime
            }
            profiles[index].tabs.append(ProfileTab(path: key, active: false, session: nil))
            profileStore.save(active: activeProfileName, profiles: profiles)
        }

        debugLog(
            "im chat tab added profile=\(profile) path=\(url.path) "
                + "active=\(profile == activeProfileName)"
        )
    }

    /// A message opens an empty session for its conversation: its own, or the one of
    /// the message it answers. Nothing is sent to pi — the session stays empty until
    /// the user opens it and writes.
    ///
    /// `sessionUnit` decides what a conversation is: with `messages` (the default) a
    /// standalone card is a conversation of its own, so a monitoring channel gets one
    /// session per alert; with `threads` only messages in a thread qualify.
    private func openConversationSession(from event: [String: Any], profile: String) {
        guard mode == .selfHost, !isPreviewMode else { return }
        guard let index = profiles.firstIndex(where: { $0.name == profile }) else { return }
        let account = profiles[index].im
        let mentioned = imMentionsBot(event: event, profile: profile, account: account)
        guard let conversation = ImEventPayload.conversation(
            from: event,
            unit: account?.sessionUnit ?? .messages,
            mentioned: mentioned
        ) else {
            if !ImEventPayload.mentionIDs(from: event).isEmpty {
                debugLog("im mention without conversation profile=\(profile) ignored")
            }
            return
        }

        // Both identities are checked: a thread's session may have been created from
        // its root message, and a root's session from a reply.
        let keys = [conversation.threadID, conversation.key]
        if let known = imChats.conversationSession(
            profile: profile,
            chatID: conversation.chatID,
            keys: keys
        ) {
            // A session file that was deleted is recreated; the mapping alone is not
            // proof that the conversation still has one.
            if FileManager.default.fileExists(atPath: known) {
                debugLog(
                    "im session exists profile=\(profile) mentioned=\(mentioned) path=\(known)"
                )
                // A mention is a request for attention: the conversation already has a
                // session, so show it instead of silently doing nothing.
                if mentioned {
                    focusMentionedSession(
                        path: known,
                        profile: profile,
                        chatID: conversation.chatID
                    )
                }
                return
            }
            debugLog("im session missing, recreating profile=\(profile) path=\(known)")
        }

        // One job per conversation: a burst of replies must not race into several
        // sessions or root lookups.
        guard imThreadJobs.insert(conversation.key).inserted else { return }

        guard let folder = ensureChatFolder(
            chatID: conversation.chatID,
            name: conversation.chatName,
            profile: profile
        ) else {
            imThreadJobs.remove(conversation.key)
            return
        }

        let replyTitle = ImEventPayload.sessionTitle(
            from: conversation.text,
            mentions: conversation.mentions,
            threadID: conversation.key
        )

        func finish(_ title: String, link: String = "") {
            defer { imThreadJobs.remove(conversation.key) }
            // The Lark ids travel with the session: in the overlay's store and inside
            // the session file itself (as a custom entry).
            var meta: [String: String] = [
                "chat_id": conversation.chatID,
                "message_id": conversation.messageID,
                "title": title,
            ]
            if !conversation.threadID.isEmpty { meta["thread_id"] = conversation.threadID }
            if !conversation.rootID.isEmpty { meta["root_id"] = conversation.rootID }
            if !link.isEmpty { meta["message_link"] = link }
            if mentioned { meta["via"] = "mention" }

            guard let session = PiSessionStore.createEmptySession(
                in: folder,
                name: title,
                metadata: meta
            ) else {
                debugLog(
                    "im session create failed profile=\(profile) folder=\(folder.path)"
                )
                return
            }
            imChats.setConversationSession(
                session.path,
                profile: profile,
                chatID: conversation.chatID,
                keys: keys,
                meta: meta
            )
            debugLog(
                "im session created profile=\(profile) chat=\(conversation.chatID) "
                    + "thread=\(conversation.threadID) message=\(conversation.messageID) "
                    + "root=\(conversation.rootID) "
                    + "key=\(conversation.key) mentioned=\(mentioned) "
                    + "name=\(title) path=\(session.path)"
            )
            // The new file belongs in the Sessions row right away when that folder
            // is the visible tab's folder.
            if profile == activeProfileName, activeRpcTab?.directory?.path == folder.path {
                refreshSessionRow()
            }
            if profile == activeProfileName {
                flashStatus("NEW SESSION · \(String(title.prefix(22)))", tone: .ok)
            }
            updateStatusItem()
        }

        // A reply points at the message the conversation is about; that root is worth
        // reading so the session is named after the subject instead of "ack".
        let rootID = conversation.rootID
        guard !rootID.isEmpty, let account else {
            finish(replyTitle)
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let root = self?.threadRoot(account: account, rootID: rootID)
            DispatchQueue.main.async {
                finish(root?.title ?? replyTitle, link: root?.link ?? "")
            }
        }
    }

    /// Brings an already-existing session to the front when a mention lands on it.
    ///
    /// Only for the profile that is on screen, and never mid-turn: activating a tab or
    /// switching its session restarts pi, which would abort whatever was running.
    private func focusMentionedSession(path: String, profile: String, chatID: String) {
        guard profile == activeProfileName else { return }
        guard let folder = imChats.chatFolder(profile: profile, chatID: chatID) else { return }
        let key = TabLocationCodec.encode(host: nil, path: folder.path)
        guard let tab = rpcTabs.first(where: { $0.locationKey == key }) else { return }

        let busy = tab.isCompacting
            || tab.status == .processing
            || (tab.session?.isStreaming ?? false)
        if busy {
            debugLog("im mention busy, not switching tab=\(tabTitle(tab))")
            flashStatus("MENTION · BUSY", tone: .warn)
            return
        }

        if tab.id != activeRpcTabID {
            activateRpcTab(tab)
        }
        if tab.sessionFile != path {
            if let session = tab.session, session.isRunning {
                // In-process switch: pi loads the session without a restart.
                session.switchToSession(path: path)
            } else if let directory = tab.directory {
                tab.sessionFile = path
                startRpcSession(in: tab, directory: directory)
            }
        }
        let name = (path as NSString).lastPathComponent
        debugLog("im mention focus profile=\(profile) path=\(path)")
        flashStatus("MENTION · \(String(name.prefix(22)))", tone: .ok)
        updateStatusItem()
    }

    /// The prompt sent to the chat's session when a message arrives with auto
    /// investigation on. It asks for an investigation *and* for the one line that may
    /// be posted, so the confirmation sheet has something short to send instead of the
    /// whole analysis.
    static func autoInvestigatePrompt(chat: String, message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.count <= 4000 ? trimmed : String(trimmed.prefix(4000)) + "…"
        return """
        A new message arrived in the Lark chat "\(chat)".

        \(body)

        Investigate it: work out what it means, what is wrong and what should be done.
        Use the repository and your tools. Do not send anything to Lark — I will review
        your reply first.

        Finish with a single line starting with REPLY: containing a short, ready-to-post
        answer for the channel (plain text, at most three sentences).
        """
    }

    /// The line to post: the last `REPLY:` line of the answer, or the whole answer when
    /// the model did not produce one.
    static func channelReply(from answer: String, limit: Int = 1500) -> String {
        var reply = ""
        for line in answer.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lowered = trimmed.lowercased()
            guard lowered.hasPrefix("reply:") || lowered.hasPrefix("**reply:**") else { continue }
            var text = trimmed
            if lowered.hasPrefix("**reply:**") {
                text = String(trimmed.dropFirst("**reply:**".count))
            } else {
                text = String(trimmed.dropFirst("reply:".count))
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("**"), text.hasSuffix("**"), text.count > 4 {
                text = String(text.dropFirst(2).dropLast(2))
            }
            if !text.isEmpty { reply = text }
        }
        if reply.isEmpty {
            reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return reply.count <= limit ? reply : String(reply.prefix(limit - 1)) + "…"
    }

    /// Whether the event @mentions this profile's bot, using the cached bot id (or the
    /// `bot =` override). An unknown identity simply means "not a mention" — the
    /// learner fills it in.
    private func imMentionsBot(event: [String: Any], profile: String, account: ImAccount?) -> Bool {
        let botID = imBotID(profile: profile, account: account)
        guard !botID.isEmpty else { return false }
        return ImEventPayload.mentionIDs(from: event).contains(botID)
    }

    private func imBotID(profile: String, account: ImAccount?) -> String {
        if let explicit = account?.botID.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return explicit
        }
        return imChats.bot(profile: profile)?.id ?? ""
    }

    /// Resolves the bot's own open id once per profile: `+chat-members-list
    /// --member-types bot` reports `app_id` beside each bot's `member_id`, so the app id
    /// in the profile identifies us. Cached in im-chats.json, so a mention costs no API
    /// call after the first run.
    private func learnImBotIdentity(profile: String, account: ImAccount) {
        guard account.botID.trimmingCharacters(in: .whitespaces).isEmpty,
              imChats.bot(profile: profile) == nil else { return }
        guard let chatID = imChats.chatIDs(profile: profile).first else {
            debugLog("im bot identity skipped profile=\(profile) reason=no known chat")
            return
        }
        let command = imCommand(
            account,
            "im +chat-members-list --chat-id \(PiLauncher.shellQuote(chatID)) "
                + "--member-types bot --page-all --format json"
        )
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = ImCLI.run(command, timeout: 30)
            guard result.status == 0,
                  let json = self.imJSON(result.stdout),
                  let data = json["data"] as? [String: Any],
                  let bots = data["bots"] as? [[String: Any]] else {
                debugLog(
                    "im bot identity lookup failed profile=\(profile) status=\(result.status): "
                        + "\(result.stderr.prefix(120))"
                )
                return
            }
            let appID = account.appID.trimmingCharacters(in: .whitespaces)
            let match = bots.first { bot in
                guard let botApp = bot["app_id"] as? String else { return false }
                return appID.isEmpty ? true : botApp == appID
            }
            guard let match, let id = match["member_id"] as? String, !id.isEmpty else {
                debugLog(
                    "im bot identity not found profile=\(profile) app=\(appID) "
                        + "candidates=\(bots.compactMap { ($0["app_id"] as? String) ?? "" })"
                )
                return
            }
            let name = (match["name"] as? String) ?? ""
            DispatchQueue.main.async {
                self.imChats.setBot(profile: profile, id: id, name: name)
                debugLog(
                    "im bot identity learned profile=\(profile) app=\(appID) "
                        + "bot=\(id) name=\(name)"
                )
                self.rebuildProfileMenu()
                self.updateStatusItem()
            }
        }
    }

    /// Text and app link of the message a conversation was started on, for its
    /// session name and for the stored metadata.
    private func threadRoot(account: ImAccount, rootID: String) -> (title: String, link: String)? {
        let command = imCommand(
            account,
            "im +messages-mget --message-ids \(PiLauncher.shellQuote(rootID)) --format json"
        )
        let result = ImCLI.run(command, timeout: 8)
        guard result.status == 0,
              let json = imJSON(result.stdout),
              let data = json["data"] as? [String: Any],
              let messages = (data["messages"] ?? data["items"]) as? [[String: Any]],
              let root = messages.first else {
            debugLog(
                "im thread root lookup failed root=\(rootID) status=\(result.status): "
                    + "\(result.stderr.prefix(120))"
            )
            return nil
        }
        let text = (root["content"] as? String) ?? ""
        let title = ImEventPayload.sessionTitle(
            from: text,
            mentions: ImEventPayload.mentionNames(from: root),
            threadID: rootID
        )
        guard !title.isEmpty else { return nil }
        return (title, (root["message_app_link"] as? String) ?? "")
    }

    // MARK: Event stream control (footer, IM profiles)

    /// Start/Stop button in the footer: pauses or resumes this profile's channel event
    /// stream. Paused is kept in memory, so the streams are on again after a restart.
    private func toggleImEventStream() {
        guard mode == .selfHost, activeProfileIsIm, FeatureFlags.im else { return }
        let name = activeProfileName
        guard let account = profiles.first(where: { $0.name == name })?.im,
              !account.resolvedEventCommands.isEmpty else {
            flashStatus("NO EVENT STREAM CONFIGURED", tone: .warn)
            return
        }

        if imStreamPaused.contains(name) {
            imStreamPaused.remove(name)
            imStreamRetries.removeValue(forKey: name)
            debugLog("im stream started from the footer profile=\(name)")
            ensureImStreamer(for: name, reason: "footer start")
            flashStatus("LARK EVENTS STARTED", tone: .ok)
        } else if let streamer = imStreamers[name], streamer.isRunning {
            imStreamPaused.insert(name)
            streamer.stop()
            debugLog("im stream stopped from the footer profile=\(name)")
            flashStatus("LARK EVENTS STOPPED", tone: .warn)
        } else {
            // Nothing running (it exited, or never started): this is the start button.
            imStreamPaused.remove(name)
            imStreamRetries.removeValue(forKey: name)
            debugLog("im stream started from the footer profile=\(name)")
            ensureImStreamer(for: name, reason: "footer start")
            flashStatus("LARK EVENTS STARTED", tone: .ok)
        }
        footerSignature = ""
        updateFooter()
        rebuildProfileMenu()
        updateStatusItem()
    }

    // MARK: Auto investigate (IM profiles)

    /// Investigates a received message in its chat's tab when the profile has auto
    /// investigate on. The reply is never posted here: it is offered for confirmation
    /// when the turn settles.
    private func maybeAutoInvestigate(event: [String: Any], profile: String, text: String) {
        guard mode == .selfHost, !isPreviewMode else { return }
        guard let index = profiles.firstIndex(where: { $0.name == profile }),
              let account = profiles[index].im,
              account.autoInvestigate else { return }
        guard !isPreviewMode, let conversation = ImEventPayload.conversation(
            from: event,
            unit: account.sessionUnit,
            mentioned: imMentionsBot(event: event, profile: profile, account: account)
        ) else { return }

        // Never investigate ourselves: our own reply comes back as an event and would
        // loop forever. Alerts and other bots are fine — that is the point.
        let botID = imBotID(profile: profile, account: account)
        if !botID.isEmpty, ImEventPayload.senderID(from: event) == botID {
            debugLog("im auto investigate skipped profile=\(profile) reason=own message")
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let folder = ensureChatFolder(
            chatID: conversation.chatID,
            name: conversation.chatName,
            profile: profile
        ) else { return }

        let key = TabLocationCodec.encode(host: nil, path: folder.path)
        let tab: RpcTab?
        if profile == activeProfileName {
            tab = rpcTabs.first(where: { $0.locationKey == key })
        } else {
            tab = profileRuntime[profile]?.tabs.first(where: { $0.locationKey == key })
        }
        guard let tab else {
            debugLog("im auto investigate skipped profile=\(profile) reason=no tab")
            return
        }

        // A tab that was never opened has no pi child yet; start one so the message can
        // be investigated without the user having to select it first.
        if tab.session == nil {
            startRpcSession(in: tab, directory: folder)
        }
        guard let session = tab.session, session.isRunning else {
            debugLog("im auto investigate skipped profile=\(profile) reason=no session")
            return
        }

        let chatName = folder.lastPathComponent
        let prompt = Self.autoInvestigatePrompt(chat: chatName, message: text)
        guard session.prompt(prompt) else {
            debugLog("im auto investigate failed profile=\(profile) reason=prompt write")
            return
        }
        tab.status = .processing
        tab.promptSentAt = Date()
        tab.firstThinkingAt = nil
        tab.firstTextAt = nil
        tab.timeToFirstThinking = nil
        tab.timeToFirstText = nil
        tab.autoInvestigation = AutoInvestigation(
            chatID: conversation.chatID,
            messageID: conversation.messageID,
            inThread: !conversation.threadID.isEmpty,
            chatName: chatName,
            startedAt: Date()
        )
        startActivityTicker()
        debugLog(
            "im auto investigate profile=\(profile) chat=\(conversation.chatID) "
                + "message=\(conversation.messageID) chars=\(text.count) "
                + "tab=\(tabTitle(tab))"
        )
        if profile == activeProfileName {
            flashStatus("INVESTIGATING", tone: .ok)
            rebuildTabBar()
        }
        updateStatusItem()
    }

    /// Offers the drafted reply for confirmation. Nothing is posted until the user
    /// presses Send, and the text is editable first.
    private func presentAutoInvestigateReply(_ tab: RpcTab, pending: AutoInvestigation, answer: String) {
        let reply = Self.channelReply(from: answer)
        debugLog(
            "im auto investigate ready tab=\(tabTitle(tab)) chat=\(pending.chatID) "
                + "chars=\(reply.count) reply=\(reply.prefix(160))"
        )
        guard !reply.isEmpty else {
            flashStatus("INVESTIGATION EMPTY", tone: .warn)
            return
        }
        guard window.isVisible else {
            // Hidden window: leave the draft in the response panel, the user can read it
            // there and send it from the profile menu later.
            debugLog("im auto investigate reply kept (window hidden)")
            return
        }
        if isMinimized { toggleMinimize() }

        let alert = NSAlert()
        alert.messageText = "Send this reply to \(pending.chatName)?"
        alert.informativeText =
            "The investigation finished. Edit the message if needed, then send it to the "
            + "Lark channel — nothing has been posted yet."
        alert.addButton(withTitle: "Send to Lark")
        alert.addButton(withTitle: "Discard")

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 150))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 150))
        editor.string = reply
        editor.font = Theme.font(12)
        editor.isRichText = false
        editor.isEditable = true
        scroll.documentView = editor
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = editor

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else {
                debugLog("im auto investigate reply discarded")
                return
            }
            let text = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            self.sendChannelReply(text, pending: pending)
        }
    }

    /// Posts the confirmed reply on the channel, in the thread when the message came from
    /// one. Runs the CLI off the main queue.
    private func sendChannelReply(_ text: String, pending: AutoInvestigation) {
        guard let account = profiles.first(where: { $0.name == activeProfileName })?.im else {
            flashStatus("NO IM ACCOUNT", tone: .bad)
            return
        }
        var arguments = "im +messages-reply --message-id "
            + PiLauncher.shellQuote(pending.messageID)
            + " --text " + PiLauncher.shellQuote(text)
        if pending.inThread { arguments += " --reply-in-thread" }
        let command = imCommand(account, arguments)
        flashStatus("SENDING REPLY…", tone: .ok)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = ImCLI.run(command, timeout: 40)
            debugLog(
                "im auto investigate send chat=\(pending.chatID) status=\(result.status) "
                    + "chars=\(text.count)"
            )
            DispatchQueue.main.async {
                if result.status == 0 {
                    self.flashStatus("REPLY SENT", tone: .ok)
                } else {
                    self.flashStatus("SEND FAILED", tone: .bad)
                    self.showAlert(
                        title: "Could not send the reply",
                        message: result.stderr.isEmpty ? "lark-cli exited \(result.status)" : result.stderr
                    )
                }
            }
        }
    }


    /// Flips the profile's auto-investigate flag. Persisted in profiles.conf next to the
    /// rest of the IM keys, so it survives a restart.
    @objc private func toggleAutoInvestigate() {
        guard let index = profiles.firstIndex(where: { $0.name == activeProfileName }),
              var account = profiles[index].im else { return }
        account.autoInvestigate.toggle()
        profiles[index].im = account
        profileStore.save(active: activeProfileName, profiles: profiles)
        debugLog(
            "im auto investigate \(account.autoInvestigate ? "on" : "off") "
                + "profile=\(activeProfileName)"
        )
        flashStatus(
            account.autoInvestigate ? "AUTO INVESTIGATE ON" : "AUTO INVESTIGATE OFF",
            tone: account.autoInvestigate ? .ok : .warn
        )
        applyAutoInvestigateButton()
        rebuildProfileMenu()
    }

    private func applyParallelSessionsButton() {
        let on = activeRpcTab?.parallelSessions == true
        parallelSessionsButton.setSymbol(
            "square.split.2x1",
            size: 14,
            tint: on ? Theme.accent : Theme.textSecondary
        )
        parallelSessionsButton.baseFill = on ? Theme.accentSoft : Theme.field
        parallelSessionsButton.toolTip = on
            ? "Parallel sessions are on for this tab: sessions open in their own tabs with their own pi, so switching never stops a running turn"
            : "Parallel sessions for this tab: each session gets its own pi in its own tab"
        parallelSessionsButton.needsDisplay = true
    }

    private func applyAutoInvestigateButton() {
        let on = profiles.first(where: { $0.name == activeProfileName })?.im?.autoInvestigate == true
        autoInvestigateButton.setSymbol(
            "wand.and.stars",
            size: 14,
            tint: on ? Theme.accent : Theme.textSecondary
        )
        autoInvestigateButton.baseFill = on ? Theme.accentSoft : Theme.field
        autoInvestigateButton.toolTip = on
            ? "Auto investigate is on — every new channel message is investigated, and the reply is confirmed before it is sent"
            : "Auto investigate new channel messages (the reply is confirmed before sending)"
        autoInvestigateButton.needsDisplay = true
    }

    // MARK: Thread sync (IM profiles)

    private enum ThreadSyncOutcome {
        /// Threads were read from `chatID`; `created` sessions were added.
        /// `more` means the channel has older messages the window did not reach.
        case synced(chatID: String, created: Int, skipped: Int, messages: Int, more: Bool)
        /// The folder is not bound to a channel yet: offer the bot's chats.
        case needsChannel(chats: [(id: String, name: String)])
        case failed(String)
    }

    /// IM profiles only: pull the channel's threads and give every thread that has
    /// no session yet an empty one — the catch-up path for threads that started
    /// while the overlay was not running (or before the event stream existed).
    @objc private func syncChatThreads() {
        guard mode == .selfHost, FeatureFlags.im else { return }
        guard let account = profiles.first(where: { $0.name == activeProfileName })?.im else {
            flashStatus("NOT AN IM PROFILE", tone: .warn)
            return
        }
        guard account.provider.lowercased() == "lark" else {
            flashStatus("SYNC NEEDS LARK", tone: .warn)
            return
        }
        guard let tab = activeRpcTab, let directory = tab.directory else {
            flashStatus("NO FOLDER", tone: .bad)
            return
        }
        guard tab.remoteHost == nil else {
            flashStatus("REMOTE FOLDER — NOT SUPPORTED", tone: .warn)
            return
        }
        guard !syncInFlight else { return }

        syncInFlight = true
        syncThreadsButton.isEnabled = false
        flashStatus("SYNCING THREADS…", tone: .ok)
        let profile = activeProfileName
        let folder = directory

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = self.readThreads(profile: profile, account: account, folder: folder)
            DispatchQueue.main.async {
                self.syncInFlight = false
                self.syncThreadsButton.isEnabled = true
                self.applyThreadSync(
                    outcome,
                    profile: profile,
                    account: account,
                    folder: folder
                )
            }
        }
    }

    /// Runs on a background queue: resolve the channel, then read its messages and
    /// collect the threads that are missing a session.
    private func readThreads(
        profile: String,
        account: ImAccount,
        folder: URL
    ) -> ThreadSyncOutcome {
        // The folder is normally already bound (bot added, or a thread arrived).
        if let chatID = imChats.chatID(profile: profile, folder: folder) {
            return fetchThreads(profile: profile, account: account, folder: folder, chatID: chatID)
        }

        guard case .success(let chats) = fetchChats(account: account) else {
            return .failed("could not list the bot's chats")
        }
        // A folder created from a chat's name matches it without asking.
        let wanted = folder.lastPathComponent.lowercased()
        let matches = chats.filter { chat in
            ImEventPayload.directoryName(for: chat.name, chatID: chat.id)
                .lowercased() == wanted
        }
        if matches.count == 1 {
            imChats.setChatFolder(folder, profile: profile, chatID: matches[0].id)
            return fetchThreads(
                profile: profile,
                account: account,
                folder: folder,
                chatID: matches[0].id
            )
        }
        return .needsChannel(chats: chats)
    }

    /// `chats` the bot is a member of, with a retry for the CLI's rate limiting.
    private func fetchChats(account: ImAccount) -> Result<[(id: String, name: String)], Error> {
        let command = imCommand(account, "im +chat-list --format json")
        for attempt in 0..<3 {
            let result = ImCLI.run(command)
            if result.status == 0,
               let json = imJSON(result.stdout),
               let data = json["data"] as? [String: Any],
               let raw = (data["chats"] ?? data["items"]) as? [[String: Any]] {
                let chats = raw.compactMap { entry -> (id: String, name: String)? in
                    guard let id = entry["chat_id"] as? String,
                          let name = entry["name"] as? String,
                          !name.isEmpty else { return nil }
                    return (id, name)
                }
                debugLog("im sync chats count=\(chats.count)")
                return .success(chats)
            }
            guard result.isRateLimited, attempt < 2 else {
                debugLog("im sync chat-list failed status=\(result.status): \(result.stderr.prefix(200))")
                return .failure(SyncError.message(result.stderr))
            }
            debugLog("im sync chat-list rate limited, retrying")
            Thread.sleep(forTimeInterval: attempt == 0 ? 2 : 5)
        }
        return .failure(SyncError.message("rate limited"))
    }

    /// Messages scanned per press. A channel can hold years of history (the oldest
    /// message in a busy one was from 2024), so one press looks at a bounded window
    /// and takes only `syncThreadsPerPress` threads from it; the cursor below moves
    /// on once that window is used up.
    private static let syncPagesPerPress = 3

    /// One page window of a channel's history.
    private struct ThreadWindow {
        let messages: [[String: Any]]
        let complete: Bool
        let nextToken: String
        let pages: Int
    }

    /// Reads one window of `chatID`, optionally continuing from a cursor. A deep
    /// window is many API calls, so the timeout is generous and 429s are retried.
    private func fetchMessageWindow(
        profile: String,
        account: ImAccount,
        chatID: String,
        cursor: String?
    ) -> ThreadWindow? {
        var command = imCommand(
            account,
            "im +chat-messages-list --chat-id \(PiLauncher.shellQuote(chatID)) "
                + "--order desc --format json --page-all --page-size 50 "
                + "--page-limit \(Self.syncPagesPerPress) --page-delay 120"
        )
        if let cursor, !cursor.isEmpty {
            command += " --page-token \(PiLauncher.shellQuote(cursor))"
        }

        for attempt in 0..<3 {
            // 60s covers a slow 150-message read.
            let result = ImCLI.run(command, timeout: 60)
            if result.status == 0,
               let json = imJSON(result.stdout),
               let data = json["data"] as? [String: Any],
               let items = data["messages"] as? [[String: Any]] {
                var complete = true
                var nextToken = ""
                var pages = 0
                if let meta = json["meta"] as? [String: Any],
                   let pagination = meta["pagination"] as? [String: Any] {
                    complete = pagination["complete"] as? Bool ?? true
                    nextToken = pagination["next_token"] as? String ?? ""
                    pages = pagination["pages"] as? Int ?? 0
                }
                return ThreadWindow(
                    messages: items,
                    complete: complete,
                    nextToken: nextToken,
                    pages: pages
                )
            }
            if result.isRateLimited, attempt < 2 {
                debugLog("im sync messages rate limited, retrying")
                Thread.sleep(forTimeInterval: attempt == 0 ? 2 : 5)
                continue
            }
            debugLog("im sync messages failed status=\(result.status): \(result.stderr.prefix(200))")
            return nil
        }
        return nil
    }

    private func fetchThreads(
        profile: String,
        account: ImAccount,
        folder: URL,
        chatID: String
    ) -> ThreadSyncOutcome {
        let limit = account.syncThreadsPerPress
        let unit = account.sessionUnit
        var seen = Set<String>()
        var pending: [
            (
                keys: [String], title: String, messageID: String, threadID: String,
                link: String, mentioned: Bool
            )
        ] = []
        var skipped = 0
        var messagesScanned = 0
        var pages = 0

        let botID = imBotID(profile: profile, account: account)

        /// Collects the conversations of one window, newest first, skipping the ones
        /// that already have a session file. The message list holds top-level
        /// messages, so in `messages` mode each of them is a conversation of its own;
        /// in `threads` mode only the ones carrying a `thread_id` or mentioning the
        /// bot count.
        func collect(_ messages: [[String: Any]]) {
            for message in messages {
                let mentioned = !botID.isEmpty
                    && ImEventPayload.mentionIDs(from: message).contains(botID)
                guard let conversation = ImEventPayload.conversation(
                    from: message,
                    unit: unit,
                    fallbackChatID: chatID,
                    mentioned: mentioned
                ) else { continue }
                let keys = [conversation.threadID, conversation.key]
                let identity = unit == .threads ? conversation.threadID : conversation.key
                guard seen.insert(identity).inserted else { continue }
                if let existing = imChats.conversationSession(
                    profile: profile,
                    chatID: chatID,
                    keys: keys
                ), FileManager.default.fileExists(atPath: existing) {
                    skipped += 1
                    continue
                }
                // The message list carries the same rendered `content` and
                // `mentions` the live event does, so titles are cleaned the same way.
                pending.append((
                    keys,
                    ImEventPayload.sessionTitle(
                        from: conversation.text,
                        mentions: conversation.mentions,
                        threadID: conversation.key
                    ),
                    conversation.messageID,
                    conversation.threadID,
                    (message["message_app_link"] as? String) ?? "",
                    mentioned
                ))
            }
        }

        // The newest window is *always* read. Starting from the stored cursor meant a
        // press after an earlier "go deeper" read walked further into the past and
        // never saw the threads created since — new threads simply stopped appearing.
        guard let newest = fetchMessageWindow(
            profile: profile,
            account: account,
            chatID: chatID,
            cursor: nil
        ) else {
            return .failed("could not read the channel")
        }
        messagesScanned += newest.messages.count
        pages += newest.pages
        collect(newest.messages)

        // Older messages are only worth another request when this press's budget was
        // not filled from the newest window, and only if an earlier press left a
        // cursor pointing at them.
        var complete = newest.complete
        var cursorToStore = newest.complete ? "" : newest.nextToken
        if pending.count <= limit,
           let cursor = imChats.chatCursor(profile: profile, chatID: chatID),
           !cursor.isEmpty,
           let older = fetchMessageWindow(
               profile: profile,
               account: account,
               chatID: chatID,
               cursor: cursor
           ) {
            messagesScanned += older.messages.count
            pages += older.pages
            collect(older.messages)
            complete = older.complete
            cursorToStore = older.complete ? "" : older.nextToken
        }

        // Newest first: `pending` follows the channel order, so a small budget always
        // takes the most recent threads.
        let taking = Array(pending.prefix(limit))
        // `written` holds one entry per identity (a conversation is keyed by both its
        // thread id and its root/message id), so the created count is tracked apart.
        var written: [(threadID: String, path: String)] = []
        var created = 0
        var metas: [(path: String, meta: [String: String])] = []
        for conversation in taking {
            var meta: [String: String] = ["chat_id": chatID, "title": conversation.title]
            if !conversation.messageID.isEmpty { meta["message_id"] = conversation.messageID }
            if !conversation.threadID.isEmpty { meta["thread_id"] = conversation.threadID }
            if !conversation.link.isEmpty { meta["message_link"] = conversation.link }
            if conversation.mentioned { meta["via"] = "mention" }
            guard let session = PiSessionStore.createEmptySession(
                in: folder,
                name: conversation.title,
                metadata: meta
            ) else { continue }
            // Stored under every identity it answers to (thread id and root/message
            // id), so a later reply finds it whichever key it knows.
            created += 1
            for key in conversation.keys where !key.isEmpty {
                written.append((key, session.path))
            }
            metas.append((session.path, meta))
        }
        imChats.setThreadSessions(written, profile: profile, chatID: chatID)
        imChats.setSessionMetas(metas)

        // When this window still has unseen threads beyond the budget, keep whatever
        // cursor exists: there is still work in the newer pages. Otherwise this press
        // consumed the window, so advance the cursor (or clear it at the end).
        let filled = pending.count > taking.count
        let more = filled || !complete
        if !filled {
            imChats.setChatCursor(cursorToStore, profile: profile, chatID: chatID)
        }

        debugLog(
            "im sync profile=\(profile) chat=\(chatID) folder=\(folder.path) "
                + "pages=\(pages) messages=\(messagesScanned) threads=\(pending.count) "
                + "limit=\(limit) created=\(created) skipped=\(skipped) "
                + "complete=\(complete) more=\(more)"
        )
        return .synced(
            chatID: chatID,
            created: created,
            skipped: skipped,
            messages: messagesScanned,
            more: more
        )
    }

    /// Main queue: report the result, or ask which channel this folder belongs to.
    private func applyThreadSync(
        _ outcome: ThreadSyncOutcome,
        profile: String,
        account: ImAccount,
        folder: URL
    ) {
        switch outcome {
        case .synced(_, let created, let skipped, let messages, let more):
            // Say when the window stopped short: "only the last N threads" is what
            // a truncated read looks like from the outside.
            let suffix = more ? " · OLDER REMAIN" : ""
            if created > 0 {
                flashStatus("SYNCED \(created) SESSION\(created == 1 ? "" : "S")\(suffix)", tone: .ok)
            } else if more {
                flashStatus("NEXT ⟳ GOES DEEPER", tone: .ok)
            } else if skipped > 0 {
                flashStatus("NO NEW SESSIONS\(messages == 0 ? "" : " · \(skipped) SEEN")", tone: .ok)
            } else {
                flashStatus("NO CONVERSATIONS IN CHANNEL", tone: .ok)
            }
            if profile == activeProfileName, activeRpcTab?.directory?.path == folder.path {
                refreshSessionRow()
            }
            updateStatusItem()

        case .needsChannel(let chats):
            guard profile == activeProfileName else { return }
            if chats.isEmpty {
                flashStatus("NO CHANNELS", tone: .warn)
                return
            }
            flashStatus("PICK THE CHANNEL", tone: .ok)
            let menu = NSMenu()
            let header = NSMenuItem(title: "Channel for this folder", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
            for chat in chats {
                let item = NSMenuItem(
                    title: chat.name,
                    action: #selector(channelPicked(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ChannelChoice(
                    chatID: chat.id,
                    name: chat.name,
                    profile: profile,
                    folder: folder
                )
                item.toolTip = chat.id
                menu.addItem(item)
            }
            menu.popUp(
                positioning: nil,
                at: NSPoint(
                    x: syncThreadsButton.bounds.midX,
                    y: syncThreadsButton.bounds.minY
                ),
                in: syncThreadsButton
            )

        case .failed(let message):
            debugLog("im sync failed profile=\(profile): \(message)")
            flashStatus("SYNC FAILED", tone: .bad)
        }
    }

    private final class ChannelChoice: NSObject {
        let chatID: String
        let name: String
        let profile: String
        let folder: URL

        init(chatID: String, name: String, profile: String, folder: URL) {
            self.chatID = chatID
            self.name = name
            self.profile = profile
            self.folder = folder
        }
    }

    /// Binds a folder to the channel the user picked, then syncs it.
    @objc private func channelPicked(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ChannelChoice else { return }
        imChats.setChatFolder(choice.folder, profile: choice.profile, chatID: choice.chatID)
        debugLog(
            "im sync channel bound profile=\(choice.profile) chat=\(choice.chatID) "
                + "name=\(choice.name) folder=\(choice.folder.path)"
        )
        // Reuse the button's own path so the retry, retry-on-429 and reporting
        // logic stays in one place.
        syncChatThreads()
    }

    private enum SyncError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }

    /// `<cli> <args> --as bot --profile <app>`, the identity every IM event key uses.
    private func imCommand(_ account: ImAccount, _ arguments: String) -> String {
        let cli = account.cliPath.isEmpty ? "lark-cli" : account.cliPath
        var parts = [PiLauncher.shellQuote(cli), arguments, "--as bot"]
        if !account.appName.isEmpty {
            parts.append("--profile \(PiLauncher.shellQuote(account.appName))")
        }
        return parts.joined(separator: " ")
    }

    private func imJSON(_ text: String) -> [String: Any]? {
        // lark-cli prints warnings on stdout before the JSON document.
        guard let start = text.firstIndex(of: "{") else { return nil }
        guard let data = String(text[start...]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Folder that a new chat's tab is created in: the profile's `root`, else the
    /// folder of its first tab, so groups land in the same workspace as the rest
    /// of the profile instead of somewhere unrelated.
    private func imRootDirectory(for profile: OverlayProfile) -> URL {
        if let root = profile.im?.rootPath
            .trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            return URL(fileURLWithPath: (root as NSString).expandingTildeInPath)
        }

        let tabs = profile.name == activeProfileName
            ? rpcTabs
            : (profileRuntime[profile.name]?.tabs ?? [])
        if let directory = tabs.compactMap({ $0.directory }).first {
            return directory
        }
        for entry in profile.tabs {
            let location = TabLocationCodec.decode(entry.path)
            // A remote tab's path is on the other machine; never create folders for it.
            if location.host == nil, !location.path.isEmpty {
                return URL(fileURLWithPath: location.path)
            }
        }

        let provider = profile.im?.providerDisplayName ?? "IM"
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("\(provider) chats")
    }

    /// Queues an incoming chat message and counts it as unread.
    ///
    /// The prompt box is deliberately left alone: a chat message must never look
    /// like something the user typed. The queue is only a badge (✉ n) plus the
    /// newest line in the tooltip, and the profile menu's **Copy newest chat
    /// message** is the only way a message reaches the box — pasted by hand.
    private func enqueueImMessage(_ text: String, profile: String) {
        var queue = imInbox[profile] ?? []
        queue.append(text)
        // A busy group would otherwise grow the queue without bound while the
        // profile is parked. Keep the newest and say what was dropped.
        if queue.count > 20 {
            let dropped = queue.count - 20
            queue.removeFirst(dropped)
            debugLog("im inbox trimmed profile=\(profile) dropped=\(dropped)")
        }
        imInbox[profile] = queue
        debugLog("im message received profile=\(profile) unread=\(queue.count) chars=\(text.count)")
        if profile == activeProfileName {
            flashStatus("IM MESSAGE · \(queue.count)", tone: .ok)
        }
        rebuildProfileMenu()
        updateStatusItem()
    }

    /// Puts the newest unread chat message on the pasteboard without touching the
    /// prompt box or the running turn.
    @objc private func copyNewestChatMessage() {
        guard let newest = imInbox[activeProfileName]?.last else {
            flashStatus("NO CHAT MESSAGE", tone: .warn)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(newest, forType: .string)
        imInbox[activeProfileName]?.removeLast()
        if imInbox[activeProfileName]?.isEmpty == true {
            imInbox.removeValue(forKey: activeProfileName)
        }
        debugLog("im message copied profile=\(activeProfileName) chars=\(newest.count)")
        flashStatus("CHAT MESSAGE COPIED", tone: .ok)
        rebuildProfileMenu()
        updateStatusItem()
    }

    @objc private func clearChatMessages() {
        guard imInbox.removeValue(forKey: activeProfileName) != nil else { return }
        debugLog("im messages cleared profile=\(activeProfileName)")
        flashStatus("CHAT MESSAGES CLEARED", tone: .ok)
        rebuildProfileMenu()
        updateStatusItem()
    }

    // MARK: - Menu bar status item

    /// Installs the background menu-bar icon in every mode. It mirrors the
    /// processing/completed state of every tab in every profile, and its menu is
    /// how a hidden overlay comes back.
    func installStatusItem() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleProportionallyDown
        item.button?.toolTip = "pi-overlay-native"
        statusItem = item
        updateStatusItem()
    }

    /// Per-profile tab lists and the busy/finished counts, without building a menu.
    private func statusSnapshot() -> (
        rows: [(name: String, tabs: [RpcTab])], processing: Int, done: Int
    ) {
        var processing = 0
        var done = 0
        var rows: [(name: String, tabs: [RpcTab])] = []

        if mode == .selfHost {
            for profile in profiles {
                let tabs = profile.name == activeProfileName
                    ? rpcTabs
                    : (profileRuntime[profile.name]?.tabs ?? [])
                rows.append((profile.name, tabs))
                processing += tabs.filter { $0.status == .processing }.count
                done += tabs.filter { $0.status == .done }.count
            }
        } else {
            if keyTape.agentStatus == .processing { processing = 1 }
            else if keyTape.agentStatus == .done { done = 1 }
        }
        return (rows, processing, done)
    }

    private func updateStatusItem() {
        guard statusItem != nil else { return }
        let snapshot = statusSnapshot()
        refreshStatusClock()
        statusItem?.menu = statusMenu(
            rows: snapshot.rows,
            processing: snapshot.processing,
            done: snapshot.done
        )
    }

    /// The menu-bar button alone: the icon and its tooltip. Cheap enough to call once a
    /// second while a turn is running (the menu is not rebuilt).
    ///
    /// No text in the bar: the first-token time belongs in the window footer, and a
    /// ticking number beside the π reads as clutter up there. The tooltip and the
    /// per-tab rows in the menu still report it.
    private func refreshStatusClock() {
        guard let button = statusItem?.button else { return }
        let snapshot = statusSnapshot()
        button.image = statusImage(processing: snapshot.processing, done: snapshot.done)
        button.title = ""
        button.imagePosition = .imageOnly
        button.toolTip = statusTooltip(processing: snapshot.processing, done: snapshot.done)
    }

    /// Menu-bar icon: a bold Greek pi. Idle is a template image so it follows
    /// the menu-bar appearance; processing/done tint the pi orange/green.
    private func statusImage(processing: Int, done: Int) -> NSImage? {
        let color: NSColor
        let template: Bool
        if processing > 0 {
            color = .systemOrange
            template = false
        } else if done > 0 {
            color = .systemGreen
            template = false
        } else {
            color = .black
            template = true
        }

        let image = NSImage(
            size: NSSize(width: 18, height: 18),
            flipped: false
        ) { rect in
            let font = NSFont.systemFont(ofSize: 15, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
            ]
            let text = "π" as NSString
            let textSize = text.size(withAttributes: attrs)
            text.draw(
                at: NSPoint(
                    x: (rect.width - textSize.width) / 2,
                    y: (rect.height - textSize.height) / 2
                ),
                withAttributes: attrs
            )
            return true
        }
        image.isTemplate = template
        return image
    }

    private func statusTooltip(processing: Int, done: Int) -> String {
        var text = "pi-overlay-native"
        if processing > 0 { text += " — \(processing) processing" }
        else if done > 0 { text += " — \(done) completed" }

        if let tab = activeRpcTab {
            let detail = Self.firstTokenDetail(for: tab)
            if !detail.isEmpty {
                text += "\n\(tab.displayName): \(detail)"
            } else if tab.status == .processing, let sent = tab.promptSentAt {
                text += String(
                    format: "\n%@: waiting %.0fs", tab.displayName, Date().timeIntervalSince(sent)
                )
            }
        }
        return text
    }

    private func statusMenu(
        rows: [(name: String, tabs: [RpcTab])],
        processing: Int,
        done: Int
    ) -> NSMenu {
        let menu = NSMenu()

        let show = NSMenuItem(
            title: "Show Overlay",
            action: #selector(statusShowOverlay),
            keyEquivalent: ""
        )
        show.target = self
        menu.addItem(show)

        let compactView = NSMenuItem(
            title: "Compact View",
            action: #selector(statusToggleCompactView),
            keyEquivalent: ""
        )
        compactView.target = self
        compactView.state = isCompactView ? .on : .off
        compactView.toolTip = "Hide the folder/model and session rows; "
            + "/session, /model, /parallel and /new replace their controls"
        menu.addItem(compactView)

        if mode == .selfHost {
            menu.addItem(.separator())
            let styleItem = NSMenuItem(
                title: "Response Style",
                action: nil,
                keyEquivalent: ""
            )
            let styleMenu = NSMenu()
            for style in [ResponseStyle.classic, .terminal] {
                let item = NSMenuItem(
                    title: style == .terminal ? "Terminal (mono)" : "Classic (light)",
                    action: #selector(responseStyleSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = style.rawValue
                item.state = style == responseStyle ? .on : .off
                styleMenu.addItem(item)
            }
            styleItem.submenu = styleMenu
            menu.addItem(styleItem)

            let test = NSMenuItem(
                title: "Send Test Notification",
                action: #selector(statusTestNotification),
                keyEquivalent: ""
            )
            test.target = self
            test.toolTip = "Post one notification now to check that banners arrive"
            menu.addItem(test)

            let restart = NSMenuItem(
                title: "Restart Overlay",
                action: #selector(statusRestartOverlay),
                keyEquivalent: ""
            )
            restart.target = self
            restart.toolTip = "Relaunch the overlay window; tabs and sessions come back from profiles.conf"
            menu.addItem(restart)

            menu.addItem(.separator())
            // Same two sections as the profile dropdown: workspaces, then chats.
            let local = rows.filter { row in
                profiles.first(where: { $0.name == row.name })?.isIm != true
            }
            let chats = FeatureFlags.im ? rows.filter { row in
                profiles.first(where: { $0.name == row.name })?.isIm == true
            } : []
            let sections: [(String, [(name: String, tabs: [RpcTab])])] = FeatureFlags.im
                ? [("Local profiles", local), ("Chat profiles", chats)]
                : [("Profiles", rows)]
            for (title, section) in sections {
                guard !section.isEmpty else { continue }
                menu.addItem(profileSectionHeader(title))
                for row in section {
                    let item = NSMenuItem(
                        title: row.name,
                        action: #selector(statusProfileSelected(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = row.name
                    item.state = row.name == activeProfileName ? .on : .off
                    item.attributedTitle = profileStatusTitle(name: row.name, tabs: row.tabs)
                    item.submenu = statusTabMenu(profile: row.name, tabs: row.tabs)
                    menu.addItem(item)
                }
            }
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "Quit pi-overlay-native",
            action: #selector(statusQuit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    private func profileStatusTitle(name: String, tabs: [RpcTab]) -> NSAttributedString {
        let title = NSMutableAttributedString(
            string: name,
            attributes: [.foregroundColor: NSColor.labelColor, .font: Theme.font(13)]
        )
        let unread = imUnreadCount(name)
        if unread > 0 {
            title.append(NSAttributedString(
                string: "  ✉ \(unread)",
                attributes: [.foregroundColor: NSColor.systemBlue]
            ))
        }
        let processing = tabs.filter { $0.status == .processing }.count
        let done = tabs.filter { $0.status == .done }.count
        if processing > 0 {
            title.append(NSAttributedString(
                string: "  ● \(processing)",
                attributes: [.foregroundColor: NSColor.systemRed]
            ))
        }
        if done > 0 {
            title.append(NSAttributedString(
                string: "  ✓ \(done)",
                attributes: [.foregroundColor: NSColor.systemGreen]
            ))
        }
        if processing == 0, done == 0 {
            title.append(NSAttributedString(
                string: "  idle",
                attributes: [.foregroundColor: NSColor.secondaryLabelColor]
            ))
        }
        return title
    }

    private func statusTabMenu(profile: String, tabs: [RpcTab]) -> NSMenu {
        let menu = NSMenu()
        if tabs.isEmpty {
            let empty = NSMenuItem(title: "No tabs", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }

        for tab in tabs {
            let item = NSMenuItem(
                title: tab.displayName,
                action: #selector(statusTabSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = StatusTabRef(profile: profile, tabID: tab.id)
            item.attributedTitle = tabStatusTitle(tab)
            item.toolTip = tab.remoteHost.map { "\($0.display):\(tab.directory?.path ?? "")" }
                ?? tab.directory?.path
            menu.addItem(item)
        }
        return menu
    }

    private func tabStatusTitle(_ tab: RpcTab) -> NSAttributedString {
        let (mark, color) = statusMark(for: tab)
        let name = tab.displayName
        let title = NSMutableAttributedString()
        if !mark.isEmpty {
            title.append(NSAttributedString(
                string: "\(mark) ",
                attributes: [.foregroundColor: color]
            ))
        }
        title.append(NSAttributedString(
            string: name,
            attributes: [.foregroundColor: NSColor.labelColor]
        ))

        let status: String
        switch tab.status {
        case .processing: status = "processing"
        case .done: status = "done"
        case .idle: status = tab.exitStatus != nil ? "exited" : "idle"
        }
        title.append(NSAttributedString(
            string: "  \(status)",
            attributes: [.foregroundColor: NSColor.secondaryLabelColor]
        ))
        let clock = Self.firstTokenLabel(for: tab)
        if !clock.isEmpty {
            title.append(NSAttributedString(
                string: "  \(clock)",
                attributes: [.foregroundColor: NSColor.systemOrange]
            ))
        }
        return title
    }

    private func statusMark(for tab: RpcTab) -> (String, NSColor) {
        if tab.exitStatus != nil, tab.session == nil, tab.status == .idle {
            return ("!", .systemRed)
        }
        switch tab.status {
        case .processing: return ("●", .systemRed)
        case .done: return ("✓", .systemGreen)
        case .idle: return ("", .secondaryLabelColor)
        }
    }

    @objc private func statusShowOverlay() {
        if isMinimized { toggleMinimize() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        focusOverlay()
    }

    @objc private func statusToggleCompactView() {
        setCompactView(!isCompactView)
    }

    private func setCompactView(_ enabled: Bool) {
        guard isCompactView != enabled else { return }
        isCompactView = enabled
        uiStore.set("compact_view", to: enabled ? "1" : "0")
        debugLog("compact view=\(enabled ? "on" : "off")")
        hideCommandPalette()
        hideInlinePicker()
        layoutViews()
        updateStatusItem()
        focusOverlay()
    }

    @objc private func statusRestartOverlay() {
        restartOverlayUI()
    }

    @objc private func statusProfileSelected(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if name != activeProfileName { switchProfile(to: name) }
        statusShowOverlay()
    }

    @objc private func statusTabSelected(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? StatusTabRef else { return }
        if ref.profile != activeProfileName { switchProfile(to: ref.profile) }
        if let tab = rpcTab(withID: ref.tabID),
           rpcTabs.contains(where: { $0.id == tab.id }) {
            activateRpcTab(tab)
        }
        statusShowOverlay()
    }

    @objc private func statusQuit() {
        closeApp()
    }

    private func rebuildDirectoryMenu() {
        let selectedTab = mode == .selfHost ? activeRpcTab : nil
        let selectedDirectory: URL? = mode == .selfHost
            ? selectedTab?.directory
            : activeDirectory
        let remoteRecents = mode == .selfHost ? directoryStore.remoteRecents() : []
        let menu = NSMenu()

        // For a pull-down button the first item supplies the button title.
        let titleBase = selectedDirectory?.lastPathComponent ?? "Select project…"
        let title = selectedTab?.remoteHost != nil ? "☁ \(titleBase)" : titleBase
        let header = NSMenuItem(
            title: "📁 \(title)",
            action: nil,
            keyEquivalent: ""
        )
        header.toolTip = selectedTab?.remoteHost.map { "\($0.display):\(selectedDirectory?.path ?? "")" }
            ?? selectedDirectory?.path
            ?? "Choose a project directory"
        menu.addItem(header)

        for url in directoryStore.recents {
            let item = NSMenuItem(
                title: displayPath(url),
                action: #selector(directoryMenuItemSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = url.path
            item.state = selectedTab?.remoteHost == nil && url.path == selectedDirectory?.path
                ? .on
                : .off
            if hasSession(for: url.path) {
                item.toolTip = "pi session open"
            }
            menu.addItem(item)
        }

        if !directoryStore.recents.isEmpty {
            menu.addItem(.separator())
        }

        if !remoteRecents.isEmpty {
            let remoteHeader = NSMenuItem(title: "Remote", action: nil, keyEquivalent: "")
            remoteHeader.isEnabled = false
            menu.addItem(remoteHeader)

            for remote in remoteRecents {
                let key = TabLocationCodec.encode(host: remote.host, path: remote.path)
                let item = NSMenuItem(
                    title: "☁ \(remote.host.display):\(remote.path)",
                    action: #selector(remoteDirectoryMenuItemSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = key
                item.state = key == selectedTab?.locationKey ? .on : .off
                item.toolTip = hasSession(for: key)
                    ? "pi session open on \(remote.host.display)"
                    : "\(remote.host.display):\(remote.path)"
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let choose = NSMenuItem(
            title: "Choose Folder…   ⌃N",
            action: #selector(chooseDirectory),
            keyEquivalent: ""
        )
        choose.target = self
        menu.addItem(choose)

        if mode == .selfHost {
            let connect = NSMenuItem(
                title: "Connect to Remote Host…",
                action: #selector(connectToRemoteHost),
                keyEquivalent: ""
            )
            connect.target = self
            connect.toolTip = "Run pi --mode rpc on another machine over SSH"
            menu.addItem(connect)
        }

        if selectedDirectory != nil, selectedTab?.remoteHost == nil {
            let reveal = NSMenuItem(
                title: "Reveal in Finder",
                action: #selector(revealActiveDirectory),
                keyEquivalent: ""
            )
            reveal.target = self
            menu.addItem(reveal)
        }

        if mode == .selfHost {
            if let tab = activeRpcTab, tab.directory != nil, tab.session == nil {
                let restart = NSMenuItem(
                    title: tab.exitStatus == nil ? "Start pi" : "Restart pi",
                    action: #selector(restartActiveSession),
                    keyEquivalent: ""
                )
                restart.target = self
                menu.addItem(restart)
            }
            if activeRpcTab != nil {
                let close = NSMenuItem(
                    title: "Close tab",
                    action: #selector(closeActiveSession),
                    keyEquivalent: ""
                )
                close.target = self
                menu.addItem(close)
            }
        } else if hasSession(for: activeDirectory.path) {
            let close = NSMenuItem(
                title: "Close pi session",
                action: #selector(closeActiveSession),
                keyEquivalent: ""
            )
            close.target = self
            menu.addItem(close)
        }

        directoryPopup.menu = menu
        directoryPopup.title = "📁 \(title)"
        directoryPopup.toolTip = header.toolTip
    }

    @objc private func directoryMenuItemSelected(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        switchSession(to: URL(fileURLWithPath: path))
    }

    @objc private func remoteDirectoryMenuItemSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        let location = TabLocationCodec.decode(raw)
        guard let host = location.host, !location.path.isEmpty else { return }
        switchRemoteSession(host: host, path: location.path)
    }

    /// Asks for an SSH destination and a remote directory, validates them with
    /// one round trip, then opens (or focuses) a tab for that location.
    /// Step 1: ask for the SSH destination and prove it works. Step 2: browse
    /// the remote folders (the path field in the sheet still accepts any path).
    @objc func connectToRemoteHost() {
        guard mode == .selfHost else { return }
        if isMinimized { toggleMinimize() }

        let alert = NSAlert()
        alert.messageText = "Connect to a remote pi"
        alert.informativeText =
            "Runs `pi --mode rpc` on another machine over SSH. Your ~/.ssh/config, "
            + "keys and agent are used; no passwords are stored in the overlay."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let last = directoryStore.lastRemote
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 76))
        let hostLabel = NSTextField(labelWithString: "Host")
        hostLabel.frame = NSRect(x: 0, y: 54, width: 380, height: 16)
        hostLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let hostField = NSTextField(frame: NSRect(x: 0, y: 26, width: 380, height: 24))
        hostField.stringValue = last?.host.display ?? ""
        hostField.placeholderString = "user@host or ~/.ssh alias (e.g. 192.168.1.21)"
        accessory.addSubview(hostLabel)
        accessory.addSubview(hostField)
        alert.accessoryView = accessory

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.focusOverlay()
                return
            }

            let rawHost = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let host = RemoteHost.parse(rawHost) else {
                self.showAlert(title: "Invalid host", message: "Use `host`, `user@host` or `host:port`.")
                return
            }

            self.statusLabel.stringValue = "CONNECTING TO \(host.display.uppercased())…"
            self.statusLabel.textColor = .systemOrange

            DispatchQueue.global(qos: .userInitiated).async {
                // Resolve the remote home and check that ssh + pi work before
                // opening the browser sheet. `~` is expanded on the remote.
                let prepared = RemotePi.prepare(host: host, path: "~")
                DispatchQueue.main.async {
                    if prepared.error.isEmpty {
                        let lastPath = self.directoryStore.lastRemote.flatMap {
                            $0.host == host ? $0.path : nil
                        }
                        self.statusLabel.stringValue = "CHOOSE A REMOTE FOLDER"
                        self.statusLabel.textColor = .systemOrange
                        self.presentRemoteBrowser(host: host, startPath: lastPath ?? "~")
                    } else {
                        self.statusLabel.stringValue = "SSH FAILED"
                        self.statusLabel.textColor = .systemRed
                        self.showAlert(
                            title: "Could not connect to \(host.display)",
                            message: prepared.error
                        )
                    }
                }
            }
        }
    }

    private func presentRemoteBrowser(host: RemoteHost, startPath: String) {
        let browser = RemoteFolderBrowser(host: host, startPath: startPath)
        browser.onChoose = { [weak self] path in
            guard let self else { return }
            self.remoteBrowser = nil
            self.directoryStore.addRemoteRecent(host: host, path: path)
            self.switchRemoteSession(host: host, path: path)
        }
        browser.onCancel = { [weak self] in
            self?.remoteBrowser = nil
            self?.focusOverlay()
            self?.showIdleStatus()
        }
        remoteBrowser = browser
        browser.begin(for: window)
    }

    @objc func chooseDirectory() {
        // A 32pt-tall window cannot host a sheet; come back up first.
        if isMinimized { toggleMinimize() }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Open pi here"
        panel.message = "Choose the working directory for a new pi session."
        let activeLocal = activeRpcTab?.remoteHost == nil ? activeRpcTab?.directory : nil
        panel.directoryURL = activeLocal ?? directoryStore.lastDirectory
            ?? URL(fileURLWithPath: NSHomeDirectory())
        NSApp.activate(ignoringOtherApps: true)

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                self?.focusOverlay()
                return
            }
            self?.switchSession(to: url)
        }
    }

    @objc private func revealActiveDirectory() {
        guard activeRpcTab?.remoteHost == nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([activeDirectory])
    }

    /// pi's `name` field is provider-supplied and sometimes padded with
    /// generated ids ("Deepseek V4 1 Flash 763205315794"). Show the stable
    /// `provider/model` reference instead, like pi's own `--model` flag.
    private func modelIdentifier(_ model: [String: Any]?) -> String? {
        guard let model,
              let provider = model["provider"] as? String, !provider.isEmpty,
              let id = model["id"] as? String, !id.isEmpty else { return nil }
        return "\(provider)/\(id)"
    }

    private func modelFriendlyName(_ model: [String: Any]?) -> String? {
        guard let name = model?["name"] as? String else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != modelIdentifier(model) else { return nil }
        return trimmed
    }

    private func modelDisplayName(_ model: [String: Any]?) -> String {
        guard let model else { return "Model…" }
        return modelIdentifier(model) ?? (model["name"] as? String) ?? "Model"
    }

    private func isSameModel(_ a: [String: Any]?, _ b: [String: Any]?) -> Bool {
        guard let a, let b else { return false }
        return (a["provider"] as? String) == (b["provider"] as? String)
            && (a["id"] as? String) == (b["id"] as? String)
    }

    private func setModelTooltip(_ model: [String: Any]?) {
        guard let model,
              let provider = model["provider"] as? String,
              let modelId = model["id"] as? String else {
            modelPopup.toolTip = "Model for this pi RPC session"
            return
        }
        if let friendly = modelFriendlyName(model) {
            modelPopup.toolTip = "\(friendly)\n\(provider)/\(modelId)"
        } else {
            modelPopup.toolTip = "\(provider)/\(modelId)"
        }
    }

    private func rebuildModelMenu() {
        guard mode == .selfHost, let tab = activeRpcTab else {
            modelPopup.removeAllItems()
            modelPopup.addItem(withTitle: "Model…")
            modelPopup.isEnabled = false
            modelPopup.toolTip = "Model for this pi RPC session"
            return
        }

        let models = tab.models ?? []
        let current = tab.currentModel
        let key = tab.locationKey

        modelPopup.removeAllItems()

        guard !models.isEmpty else {
            modelPopup.addItem(withTitle: modelDisplayName(current))
            modelPopup.lastItem?.isEnabled = false
            modelPopup.isEnabled = false
            setModelTooltip(current)
            debugLog("model menu key=\(key) models=0 current=\(modelDisplayName(current)) items=\(modelPopup.numberOfItems)")
            return
        }

        var selectedIndex = 0

        if current == nil {
            modelPopup.addItem(withTitle: "Model…")
        } else if !models.contains(where: { isSameModel($0, current) }) {
            modelPopup.addItem(withTitle: modelDisplayName(current))
        }

        for model in models {
            let provider = model["provider"] as? String ?? ""
            let modelId = model["id"] as? String ?? ""
            let label = "\(provider)/\(modelId)"
            let ref = ModelRef(provider: provider, modelId: modelId, name: label)

            modelPopup.addItem(withTitle: label)
            guard let item = modelPopup.lastItem else { continue }
            item.representedObject = ref
            item.target = self
            item.action = #selector(modelSelected(_:))
            let friendly = modelFriendlyName(model)
            item.toolTip = friendly.map { "\($0)\n\(label)" } ?? label

            if isSameModel(current, model) {
                item.state = .on
                selectedIndex = modelPopup.numberOfItems - 1
            }
        }

        modelPopup.selectItem(at: selectedIndex)
        modelPopup.isEnabled = (tab.session != nil && tab.exitStatus == nil)
        setModelTooltip(current)
        debugLog("model menu key=\(key) models=\(models.count) current=\(modelDisplayName(current)) items=\(modelPopup.numberOfItems) selected=\(modelPopup.titleOfSelectedItem ?? "nil")")
    }

    // MARK: - Reasoning effort

    /// Rebuilds the reasoning-effort dropdown. Pi owns the level list: RPC answers
    /// `get_available_thinking_levels`, and in tty mode the levels arrive on the
    /// extension's `thinking` event because the overlay cannot read the model's
    /// `thinkingLevelMap` itself. A model that cannot reason reports only `off`, so
    /// the control stays visible but disabled instead of disappearing when the model
    /// changes — a control that vanishes reads as a bug.
    private func rebuildThinkingMenu() {
        let levels = isSelfMode ? (activeRpcTab?.thinkingLevels ?? []) : eventThinkingLevels
        let current = isSelfMode ? activeRpcTab?.thinkingLevel : eventThinkingLevel

        thinkingPopup.removeAllItems()
        guard !levels.isEmpty else {
            thinkingPopup.addItem(withTitle: "Reasoning…")
            thinkingPopup.isEnabled = false
            thinkingPopup.toolTip = "No reasoning levels reported for this model"
            return
        }

        var selected = 0
        for (index, level) in levels.enumerated() {
            thinkingPopup.addItem(withTitle: level)
            thinkingPopup.item(at: index)?.representedObject = level
            if level == current { selected = index }
        }
        thinkingPopup.selectItem(at: selected)
        // One level means there is nothing to choose, so it reads as a label.
        thinkingPopup.isEnabled = levels.count > 1
        thinkingPopup.toolTip = levels.count > 1
            ? "Reasoning effort for this model (pi's /thinking)"
            : "This model supports only \(levels.first ?? "off")"
    }

    @objc private func thinkingLevelSelected(_ sender: NSMenuItem) {
        guard let level = sender.representedObject as? String else { return }
        setThinkingLevel(level)
    }

    /// Sets the reasoning level in self mode over RPC, or in tty mode by typing
    /// pi's `/thinking` into the terminal. Shared by the dropdown and the
    /// `/model thinking` and `/thinking` commands.
    private func setThinkingLevel(_ level: String) {
        if isSelfMode {
            guard let tab = activeRpcTab, let session = tab.session, session.isRunning else {
                flashStatus("NO PI SESSION", tone: .bad)
                return
            }
            if !tab.thinkingLevels.isEmpty, !tab.thinkingLevels.contains(level) {
                flashStatus(
                    "REASONING LEVELS: \(tab.thinkingLevels.joined(separator: " "))",
                    tone: .warn
                )
                return
            }
            tab.thinkingLevel = level
            rebuildThinkingMenu()
            session.setThinkingLevel(level)
            session.requestState()
            flashStatus("REASONING \(level)", tone: .ok)
        } else {
            // tty mode has no command channel back into pi, so the level moves only
            // by typing pi's own slash command into the terminal.
            guard injectSlashCommand("/thinking \(level)") else {
                flashStatus("CANNOT SET REASONING", tone: .bad)
                return
            }
            eventThinkingLevel = level
            rebuildThinkingMenu()
            flashStatus("REASONING \(level)", tone: .ok)
        }
        focusOverlay()
    }

    /// Types a slash command into the attached terminal. Needs the overlay to share
    /// the controlling TTY, same requirement as the prompt path.
    private func injectSlashCommand(_ command: String) -> Bool {
        guard mode == .tty, let tty = ttyPath, tty == controllingTTY(), let injector else {
            return false
        }
        return injector.inject(command + "\r")
    }

    @objc private func modelSelected(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? ModelRef else { return }
        switchModel(provider: ref.provider, modelId: ref.modelId)
    }

    /// Applies a model switch to the active tab. Both the `/model` command and
    /// the model menus funnel through here so the follow-up state reads stay in
    /// sync with pi's clamped thinking level.
    private func switchModel(provider: String, modelId: String) {
        guard let tab = activeRpcTab,
              let session = tab.session,
              session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        if let current = tab.currentModel,
           (current["provider"] as? String) == provider,
           (current["id"] as? String) == modelId {
            flashStatus("ALREADY ON \(provider)/\(modelId)", tone: .warn)
            focusOverlay()
            return
        }
        session.setModel(provider: provider, modelId: modelId)
        // Levels are per model and pi clamps the current one to the new model, so
        // both numbers have to be re-read after a switch.
        session.requestState()
        session.requestThinkingLevels()
        flashStatus("MODEL \(provider)/\(modelId)", tone: .ok)
        focusOverlay()
    }

    // MARK: - Tabs

    /// Marker shown before the tab name plus the color it should be drawn in.
    /// Parallel sessions: show the session at `path` in the active tab. A session this
    /// tab already holds keeps its child (and its running turn); one it has not seen
    /// gets its own `pi --mode rpc --session` child, so the session being left keeps
    /// running in the background.
    private func openTabSession(_ path: String) {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let directory = tab.directory else {
            flashStatus("NO FOLDER", tone: .bad)
            return
        }
        guard path != tab.sessionFile else { return }
        if let slot = tab.slots.first(where: { $0.sessionFile == path }) {
            debugLog(
                "parallel session switch tab=\(tab.displayName) "
                    + "session=\((path as NSString).lastPathComponent) (existing child)"
            )
            activateTabSlot(slot, in: tab)
            return
        }
        let slot = RpcSessionSlot()
        slot.sessionFile = path
        tab.slots.append(slot)
        debugLog(
            "parallel session tab dir=\(directory.path) "
                + "session=\((path as NSString).lastPathComponent)"
        )
        activateTabSlot(slot, in: tab)
    }

    /// Parallel sessions: a new conversation is a new slot in this tab with its own
    /// child, so the session currently on screen keeps running.
    private func startParallelSession() {
        guard mode == .selfHost, let tab = activeRpcTab, tab.directory != nil else { return }
        let slot = RpcSessionSlot()
        tab.slots.append(slot)
        debugLog("parallel session tab dir=\(tab.directory?.path ?? "") session=new")
        activateTabSlot(slot, in: tab)
    }

    private func tabTitleParts(_ tab: RpcTab) -> (marker: String, name: String, color: NSColor?) {
        let name = tab.displayName
        if tab.isLaunching {
            return ("…", name, nil)
        }
        if tab.exitStatus != nil && tab.session == nil {
            return ("!", name, nil)
        }
        switch tab.status {
        case .processing:
            return ("●", name, .systemRed)
        case .done:
            return ("✓", name, .systemGreen)
        case .idle:
            // Parallel sessions: another session in this tab is running a turn in the
            // background, so the tab strip still shows the tab as busy.
            if tab.backgroundSlotProcessing {
                return ("◐", name, Theme.accent)
            }
            return ("", name, nil)
        }
    }

    private func tabTitle(_ tab: RpcTab) -> String {
        let parts = tabTitleParts(tab)
        return parts.marker.isEmpty ? parts.name : "\(parts.marker) \(parts.name)"
    }

    private func rebuildTabBar() {
        guard mode == .selfHost else { return }

        tabContentView.subviews.forEach { $0.removeFromSuperview() }

        let font = Theme.font(12, .medium)
        let activeFont = Theme.font(12, .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var x: CGFloat = 0
        var activeOrigin: CGFloat = 0

        for (index, tab) in rpcTabs.enumerated() {
            let parts = tabTitleParts(tab)
            let title = tabTitle(tab)
            let width = min(
                240,
                max(112, (title as NSString).size(withAttributes: attrs).width + 56)
            )
            let isActive = tab.id == activeRpcTabID
            let button = NSButton(
                title: title,
                target: self,
                action: #selector(selectTabButton(_:))
            )
            button.tag = index
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 9
            button.layer?.borderWidth = isActive ? 1 : 0
            button.layer?.borderColor = Theme.border.cgColor
            button.layer?.backgroundColor = (isActive
                ? Theme.field
                : Theme.fieldAlt).cgColor
            button.alignment = .center
            button.toolTip = tab.fullLocation.isEmpty ? "No project selected" : tab.fullLocation
            button.frame = NSRect(x: x, y: 1, width: width, height: 32)
            let titleColor = isActive ? Theme.text : Theme.textSecondary
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.tailIndent = -24
            let attributed = NSMutableAttributedString(
                string: title,
                attributes: [
                    .font: isActive ? activeFont : font,
                    .foregroundColor: titleColor,
                    .paragraphStyle: paragraph,
                ]
            )
            // Tint only the status marker: red while processing, green when done.
            if !parts.marker.isEmpty, let markerColor = parts.color {
                attributed.addAttribute(
                    .foregroundColor,
                    value: markerColor,
                    range: NSRange(location: 0, length: parts.marker.utf16.count)
                )
            }
            button.attributedTitle = attributed
            tabContentView.addSubview(button)

            let close = NSButton(
                title: "×",
                target: self,
                action: #selector(closeTabButton(_:))
            )
            close.tag = index
            close.isBordered = false
            close.wantsLayer = true
            close.layer?.cornerRadius = 4
            close.font = Theme.font(12, .medium)
            close.contentTintColor = Theme.textTertiary
            close.toolTip = "Close tab (Ctrl+W)"
            close.frame = NSRect(x: x + width - 24, y: 7, width: 16, height: 20)
            tabContentView.addSubview(close)

            if isActive {
                activeOrigin = x
            }
            x += width + 6
        }

        tabContentWidth = max(1, x)
        tabContentView.frame = NSRect(x: 0, y: 0, width: tabContentWidth, height: 34)

        let visibleWidth = tabScrollView.contentSize.width
        let maxScroll = max(0, x - visibleWidth)
        let targetX = min(max(0, activeOrigin - 8), maxScroll)
        tabScrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
        tabScrollView.reflectScrolledClipView(tabScrollView.contentView)
        saveOpenTabs()
        updateStatusItem()
    }

    // MARK: - Saved sessions row

    /// Rescans the directory's session folder off the main thread.
    private func refreshSessionRow() {
        guard mode == .selfHost else { return }

        guard let tab = activeRpcTab, let directory = tab.directory else {
            sessionInfos = []
            rebuildSessionMenu()
            return
        }

        sessionLoadToken += 1
        let token = sessionLoadToken
        let host = tab.remoteHost
        DispatchQueue.global(qos: .utility).async {
            let infos: [PiSessionInfo]
            if let host {
                // Remote listing does one ssh round trip; keep it off the main
                // thread like the on-disk scan.
                infos = RemotePiSessionStore.list(host: host, path: directory.path)
            } else {
                infos = PiSessionStore.list(for: directory)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.sessionLoadToken else { return }
                self.sessionInfos = infos
                self.rebuildSessionMenu()
            }
        }
    }

    private static func sessionTimestamp(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MMM d"
        } else {
            formatter.dateFormat = "MMM d, yyyy"
        }
        return formatter.string(from: date)
    }

    private func rebuildSessionMenu() {
        guard mode == .selfHost else { return }

        sessionPopup.removeAllItems()

        guard !sessionInfos.isEmpty else {
            sessionPopup.addItem(withTitle: "No saved sessions")
            sessionPopup.lastItem?.isEnabled = false
            sessionPopup.isEnabled = false
            return
        }

        let currentFile = activeRpcTab?.sessionFile
        var selected = 0

        for (index, info) in sessionInfos.enumerated() {
            let stamp = Self.sessionTimestamp(info.modified)
            let label = info.name ?? info.preview
            var title = label.map { "\($0) · \(stamp)" } ?? stamp
            // Parallel sessions: a session this tab already runs has its own pi, so
            // mark it in the list (and say whether its turn is running).
            let slot = activeRpcTab?.slots.first { $0.sessionFile == info.path }
            let slotRunning = slot?.session?.isRunning == true
            if slotRunning { title += "  ●" }

            sessionPopup.addItem(withTitle: title)
            guard let item = sessionPopup.lastItem else { continue }
            item.representedObject = info.path
            item.target = self
            item.action = #selector(sessionMenuItemSelected(_:))
            var tip = "\(info.path)\nLast activity \(stamp)"
            if let slot, slotRunning {
                tip += slot.status == .processing
                    ? "\nParallel session: own pi, running a turn"
                    : "\nParallel session: own pi, idle"
            }
            // Sessions generated from a chat carry their Lark ids; showing them makes
            // the session traceable back to the message it came from.
            if let meta = imChats.sessionMeta(path: info.path) {
                if let id = meta["message_id"] { tip += "\nLark message \(id)" }
                if let thread = meta["thread_id"] { tip += "\nThread \(thread)" }
                if let chat = meta["chat_id"] { tip += "\nChat \(chat)" }
                if let link = meta["message_link"], !link.isEmpty { tip += "\n\(link)" }
            }
            item.toolTip = tip
            if info.path == currentFile {
                item.state = .on
                selected = index
            }
        }

        sessionPopup.selectItem(at: selected)
        let running = activeRpcTab?.session?.isRunning == true
        // Parallel sessions can switch to another session even when this one's child
        // died, and always start a new one.
        let parallel = activeRpcTab?.parallelSessions == true
        sessionPopup.isEnabled = running || parallel
        newSessionButton.isEnabled = running || parallel

        debugLog(
            "session menu key=\(activeRpcTab?.locationKey ?? "blank") "
                + "count=\(sessionInfos.count) "
                + "current=\((currentFile as NSString?)?.lastPathComponent ?? "none")"
        )
    }

    @objc private func newSession() {
        // Parallel sessions: a new conversation gets its own pi in this tab, so the
        // turn running in the current session keeps going.
        if parallelSessionsEnabled, mode == .selfHost, activeRpcTab?.directory != nil {
            startParallelSession()
            flashStatus("STARTING NEW SESSION", tone: .warn)
            focusOverlay()
            return
        }
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let session = tab.session,
              session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        guard !session.isStreaming, !tab.isCompacting else {
            flashStatus(
                tab.isCompacting
                    ? "COMPACTING — CANNOT START NEW SESSION"
                    : "BUSY — CANNOT START NEW SESSION",
                tone: .warn
            )
            return
        }

        session.newSession()
        flashStatus("STARTING NEW SESSION", tone: .warn)
        focusOverlay()
    }

    @objc private func sessionMenuItemSelected(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        _ = switchToSavedSession(path: path)
    }

    /// Selects a saved session in the active tab. Parallel sessions open the
    /// session as its own child (so the session being left keeps running);
    /// otherwise pi switches in process. Returns false when refused.
    @discardableResult
    private func switchToSavedSession(path: String) -> Bool {
        guard let tab = activeRpcTab else { return false }
        guard path != tab.sessionFile else {
            flashStatus("ALREADY ON THAT SESSION", tone: .warn)
            return false
        }
        // Parallel sessions: every session has its own pi child in this tab, so the turn
        // still running in the session being left is untouched.
        if parallelSessionsEnabled {
            guard tab.directory != nil else {
                flashStatus("NO FOLDER", tone: .bad)
                return false
            }
            openTabSession(path)
            return true
        }
        guard let session = tab.session, session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return false
        }
        // `switch_session` is an in-process RPC command, but pi aborts an in-flight
        // turn or compaction to take it, so both are refused here like `/reload`.
        guard !session.isStreaming, !tab.isCompacting else {
            flashStatus(
                tab.isCompacting ? "COMPACTING — CANNOT SWITCH" : "BUSY — CANNOT SWITCH",
                tone: .warn
            )
            return false
        }
        statusLabel.stringValue = "SWITCHING SESSION"
        statusLabel.textColor = .systemOrange
        updateFooter()
        session.switchToSession(path: path)
        focusOverlay()
        return true
    }

    @objc private func selectTabButton(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < rpcTabs.count else { return }
        activateRpcTab(rpcTabs[sender.tag])
    }

    private func makeBlankTab() -> RpcTab {
        let tab = RpcTab()
        tab.webView.navigationDelegate = self
        tab.webView.loadHTMLString(Self.markdownHTML(style: responseStyle), baseURL: nil)
        tab.webView.isHidden = true
        window.contentView?.addSubview(tab.webView)
        return tab
    }

    private func removeTab(_ tab: RpcTab) {
        tab.stopAllSessions()
        tab.webView.navigationDelegate = nil
        tab.webView.removeFromSuperview()
        rpcTabs.removeAll { $0.id == tab.id }
    }

    private func saveActiveTabState() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        tab.responseText = responseText
        tab.responseExpanded = responseExpanded
        tab.responseUserCollapsed = responseUserCollapsed
        tab.queries = sessionQueries
        tab.selectedQueryID = selectedQueryID
        tab.rawText = rawText
        tab.tape = tape
        tab.status = keyTape.agentStatus
    }

    private func loadTabState(_ tab: RpcTab) {
        responseText = tab.responseText
        responseExpanded = tab.responseExpanded
        responseUserCollapsed = tab.responseUserCollapsed
        sessionQueries = tab.queries
        selectedQueryID = tab.selectedQueryID
        rawText = tab.rawText
        tape = tab.tape
        keyTape.agentStatus = tab.status
    }

    // MARK: - Prompt history

    private static func queryID(from message: [String: Any], fallbackIndex: Int?) -> String {
        if let stamp = (message["timestamp"] as? NSNumber)?.doubleValue {
            return String(stamp)
        }
        if let fallbackIndex {
            return "user-\(fallbackIndex)"
        }
        return "user-\(UUID().uuidString)"
    }

    /// Session entries form an append-only tree; walk from the current leaf
    /// back to the root so abandoned branches are not shown as history.
    private static func activeBranch(
        from entries: [[String: Any]],
        leafId: String?
    ) -> [[String: Any]] {
        guard let leafId else { return [] }

        var byID: [String: [String: Any]] = [:]
        for entry in entries {
            if let id = entry["id"] as? String { byID[id] = entry }
        }

        var path: [[String: Any]] = []
        var current: String? = leafId
        var remaining = entries.count + 1
        while let id = current, let entry = byID[id], remaining > 0 {
            path.append(entry)
            current = entry["parentId"] as? String
            remaining -= 1
        }
        return path.reversed()
    }

    /// Groups the conversation into user prompts and the last assistant text
    /// that followed each one. Messages arrive in conversation order.
    private static func buildQueries(from messages: [[String: Any]]) -> [SessionQuery] {
        var queries: [SessionQuery] = []
        var current: SessionQuery?

        for (index, message) in messages.enumerated() {
            let role = message["role"] as? String
            guard role == "user" || role == "assistant" else { continue }

            let text = RpcSession.messageText(from: message)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if role == "user" {
                if let open = current { queries.append(open) }
                current = SessionQuery(
                    id: Self.queryID(from: message, fallbackIndex: index),
                    prompt: text.isEmpty ? "(image prompt)" : text,
                    answer: ""
                )
            } else if var open = current {
                let thinking = RpcSession.messageThinking(from: message)
                if !thinking.isEmpty {
                    open.thinking = open.thinking.isEmpty
                        ? thinking
                        : open.thinking + "\n\n" + thinking
                }
                if !text.isEmpty { open.answer = text }
                current = open
            }
        }

        if let open = current { queries.append(open) }
        return queries
    }

    private static func queryTitle(_ prompt: String, limit: Int = 90) -> String {
        let flat = prompt
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !flat.isEmpty else { return "(empty prompt)" }
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func rebuildQueryMenu() {
        queryPopup.removeAllItems()
        queryPopup.addItem(withTitle: "Latest answer")

        for query in sessionQueries.reversed() {
            queryPopup.addItem(withTitle: Self.queryTitle(query.prompt))
            guard let item = queryPopup.lastItem else { continue }
            item.representedObject = query.id
            item.toolTip = query.prompt
        }

        if let id = selectedQueryID,
           let index = sessionQueries.firstIndex(where: { $0.id == id }) {
            // Items are newest-first; item 0 is the synthetic "Latest answer".
            queryPopup.selectItem(at: sessionQueries.count - index)
        } else {
            selectedQueryID = nil
            if mode == .selfHost, let tab = activeRpcTab {
                tab.selectedQueryID = nil
            }
            queryPopup.selectItem(at: 0)
        }

        queryPopup.isEnabled = !sessionQueries.isEmpty
        queryPopup.isHidden = isMinimized || isCompact || sessionQueries.isEmpty
        updateResponseButton()
    }

    @objc private func querySelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        if index <= 0 {
            selectedQueryID = nil
        } else {
            let queryIndex = sessionQueries.count - index
            guard sessionQueries.indices.contains(queryIndex) else { return }
            selectedQueryID = sessionQueries[queryIndex].id
        }

        if mode == .selfHost, let tab = activeRpcTab {
            tab.selectedQueryID = selectedQueryID
        }
        applyQuerySelection(expand: true)
        focusOverlay()
    }

    /// Puts the selected prompt's answer (or the latest answer) into the
    /// response panel. `expand` is true when the user picked an item.
    private func applyQuerySelection(expand: Bool) {
        if let id = selectedQueryID,
           !sessionQueries.contains(where: { $0.id == id }) {
            selectedQueryID = nil
        }

        let latest: String
        if mode == .selfHost, let tab = activeRpcTab {
            latest = tab.latestAnswerText.isEmpty ? tab.streamingText : tab.latestAnswerText
        } else {
            latest = latestResponseText
        }

        let text: String
        if let id = selectedQueryID,
           let query = sessionQueries.first(where: { $0.id == id }) {
            text = query.answer
        } else {
            text = latest
        }

        responseText = text
        if expand && !text.isEmpty {
            responseExpanded = true
            responseUserCollapsed = false
        }

        if mode == .selfHost, let tab = activeRpcTab {
            tab.responseText = text
            tab.responseExpanded = responseExpanded
            tab.responseUserCollapsed = responseUserCollapsed
            renderTabResponse(tab)
        }
        updateResponseButton()
        renderMarkdown()
        layoutViews()
    }

    private func activateRpcTab(_ tab: RpcTab) {
        hideInlinePicker()
        if activeRpcTabID != tab.id {
            saveActiveTabState()
            activeRpcTabID = tab.id
            loadTabState(tab)
            clearAttachments()
        }
        presentActiveTab(tab)

        // Tabs restored from profiles.conf have a directory but no child yet, so
        // start one the first time the tab is activated.
        if tab.session == nil, tab.exitStatus == nil, let directory = tab.directory {
            startRpcSession(in: tab, directory: directory, resumeLatest: true)
        }

        focusOverlay()
        updateCommandPalette()

        debugLog(
            "rpc tab active dir=\(tab.directory?.path ?? "blank") "
                + "host=\(tab.remoteHost?.display ?? "local")"
        )
    }

    /// Parallel sessions: make `slot` the session on screen in `tab`. The session left
    /// behind keeps its own child, so a running turn carries on in the background.
    private func activateTabSlot(_ slot: RpcSessionSlot, in tab: RpcTab) {
        hideInlinePicker()
        guard tab.id == activeRpcTabID else {
            tab.activeSlot = slot
            return
        }
        let previous = tab.activeSlot
        guard previous !== slot else { return }
        saveActiveTabState()
        tab.activeSlot = slot
        loadTabState(tab)
        clearAttachments()
        // A slot that never got a session file (launch failed before get_state)
        // would only be an empty entry in the strip; drop it once it is left.
        if !previous.hasSession, tab.slots.count > 1 {
            tab.slots.removeAll { $0 === previous }
        }
        presentActiveTab(tab)
        if tab.session == nil, tab.exitStatus == nil, let directory = tab.directory {
            startRpcSession(in: tab, directory: directory, resumeLatest: false)
        }
        focusOverlay()
    }

    /// Stops and removes every slot except the active one (folder change, teardown).
    private func dropBackgroundSlots(in tab: RpcTab) {
        for slot in tab.slots where slot !== tab.activeSlot {
            slot.session?.stop()
            slot.session = nil
        }
        tab.slots.removeAll { $0 !== tab.activeSlot }
    }

    /// Draws the chrome that mirrors the active tab's active session.
    private func presentActiveTab(_ tab: RpcTab) {
        if let directory = tab.directory {
            activeDirectory = directory
        }

        if speech.isListening {
            stopVoice()
        }

        ttyPath = nil
        injector?.closeAll()
        injector = nil
        appleInjector = nil
        terminalInjector = nil

        let directory = tab.directory
        let locationName: String = {
            guard let remote = tab.remoteHost else { return directory?.lastPathComponent ?? "New Tab" }
            return "\(remote.display):\(directory?.lastPathComponent ?? "")"
        }()
        directoryPopup.title = tab.remoteHost == nil
            ? (directory.map { "📁 \($0.lastPathComponent)" } ?? "📁 Select project…")
            : "☁ \(directory?.lastPathComponent ?? "Select project…")"
        directoryPopup.toolTip = tab.remoteHost.map { "\($0.display):\(directory?.path ?? "")" }
            ?? directory?.path
            ?? "Choose a project directory"
        window.title = "pi rpc · \(locationName)"

        if let session = tab.session {
            pidLabel.stringValue = session.processLabel
            pidLabel.toolTip = session.isRemote
                ? "ssh client PID \(session.processIdentifier) → \(tab.remoteHost?.display ?? "")"
                : "pi RPC child process ID \(session.processIdentifier)"
        } else if tab.exitStatus != nil {
            pidLabel.stringValue = tab.isRemote ? "ssh —" : "pi —"
            compactPidLabel.stringValue = pidLabel.stringValue
            pidLabel.toolTip = nil
        } else {
            pidLabel.stringValue = ""
            pidLabel.toolTip = nil
        }

        rebuildModelMenu()
        rebuildThinkingMenu()
        refreshSessionRow()

        if tab.isLaunching {
            statusLabel.stringValue = tab.isRemote ? "CONNECTING…" : "STARTING PI"
            statusLabel.textColor = .systemOrange
        } else if tab.directory == nil {
            statusLabel.stringValue = "SELECT PROJECT"
            statusLabel.textColor = .systemOrange
        } else if tab.session == nil, tab.exitStatus != nil {
            statusLabel.stringValue = tab.isRemote ? "SSH/PI EXITED" : "PI EXITED"
            statusLabel.textColor = .systemRed
        } else if tab.session == nil {
            statusLabel.stringValue = "NO PI SESSION"
            statusLabel.textColor = .systemOrange
        } else {
            statusLabel.stringValue = "READY"
            statusLabel.textColor = .systemGreen
        }

        rebuildQueryMenu()
        updateResponseButton()
        updateFooter()
        rebuildDirectoryMenu()
        rebuildTabBar()
        layoutViews()
        renderMarkdown()
        keyTape.needsDisplay = true
    }

    @objc func openNewTab() {
        guard mode == .selfHost else { return }
        if isMinimized { toggleMinimize() }

        if let tab = activeRpcTab, tab.directory == nil, tab.session == nil {
            chooseDirectory()
            return
        }

        let tab = makeBlankTab()
        rpcTabs.append(tab)
        activateRpcTab(tab)
        chooseDirectory()
    }

    private func closeTab(_ tab: RpcTab) {
        guard mode == .selfHost else { return }

        let wasActive = tab.id == activeRpcTabID
        let index = rpcTabs.firstIndex(where: { $0.id == tab.id }) ?? 0

        if wasActive {
            saveActiveTabState()
        }
        removeTab(tab)

        if wasActive {
            if rpcTabs.isEmpty {
                let blank = makeBlankTab()
                rpcTabs.append(blank)
                activateRpcTab(blank)
            } else {
                let nextIndex = min(max(0, index - 1), rpcTabs.count - 1)
                activateRpcTab(rpcTabs[nextIndex])
            }
        }
        rebuildTabBar()
    }

    private func closeActiveTab() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        closeTab(tab)
    }

    @objc private func closeTabButton(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < rpcTabs.count else { return }
        closeTab(rpcTabs[sender.tag])
    }

    private func startRpcSession(
        in tab: RpcTab,
        directory: URL,
        resumeLatest: Bool = false
    ) {
        tab.session?.stop()

        let host = tab.remoteHost

        // Resume the session pinned to this tab (profiles.conf) or, for a
        // restored local tab without one, the newest session for the project.
        // Remote sessions are only resumed when pinned: the remote store is a
        // network round trip, so a fresh tab starts a new conversation and the
        // Sessions row lists the rest.
        let pinned: String?
        if host != nil {
            pinned = tab.sessionFile
        } else {
            pinned = tab.sessionFile.flatMap {
                FileManager.default.fileExists(atPath: $0) ? $0 : nil
            }
        }
        let resumePath: String?
        if let pinned {
            resumePath = pinned
        } else if resumeLatest, host == nil {
            resumePath = PiSessionStore.list(for: directory, limit: 1).first?.path
        } else {
            resumePath = nil
        }

        tab.session = nil
        tab.directory = directory
        tab.isLaunching = true
        tab.exitStatus = nil
        tab.status = .idle
        tab.sessionFile = resumePath
        tab.sessionName = nil
        tab.pendingSessionName = nil
        tab.assistantText = ""
        tab.streamingText = ""
        tab.thinkingText = ""
        tab.streamingThinking = ""
        tab.lastError = nil
        tab.activeTool = nil
        tab.turnSegments = []
        tab.promptSentAt = nil
        tab.firstThinkingAt = nil
        tab.firstTextAt = nil
        tab.timeToFirstThinking = nil
        tab.timeToFirstText = nil
        tab.latestAnswerText = ""
        tab.responseText = ""
        tab.responseExpanded = false
        tab.responseUserCollapsed = false
        tab.queries = []
        tab.selectedQueryID = nil
        activeDirectory = directory
        if host == nil {
            directoryStore.addRecent(directory)
        }
        rebuildTabBar()

        if activeRpcTabID == tab.id {
            keyTape.agentStatus = .idle
            keyTape.needsDisplay = true
            responseText = ""
            responseExpanded = false
            responseUserCollapsed = false
            sessionQueries = []
            selectedQueryID = nil
            rebuildQueryMenu()
            statusLabel.stringValue = tab.reloadPending
                ? "RELOADING PI"
                : (host == nil ? "STARTING PI" : "CONNECTING…")
            statusLabel.textColor = .systemOrange
        }

        debugLog(
            "rpc start \(host.map { "host=\($0.display) " } ?? "")dir=\(directory.path) session="
                + "\((resumePath as NSString?)?.lastPathComponent ?? "new")"
        )

        do {
            let session = try RpcSession.launch(
                in: directory,
                host: host,
                sessionFile: resumePath
            )
            let tabID = tab.id
            session.onEvent = { [weak self, weak session] record in
                guard let session else { return }
                self?.handleRpcEvent(record, tabID: tabID, session: session)
            }
            session.onExit = { [weak self, weak session] status in
                guard let session else { return }
                self?.handleRpcExit(tabID: tabID, session: session, status: status)
            }
            tab.session = session
            tab.isLaunching = false
            session.requestState()
            session.requestModels()
            session.requestThinkingLevels()
            session.requestCommands()
            session.requestSessionStats()
            // Load the resumed session's last answer and prompt history so the
            // response panel and query dropdown are populated immediately.
            session.requestLastAssistantText()
            session.requestEntries()

            if activeRpcTabID == tab.id {
                activateRpcTab(tab)
            } else {
                rebuildTabBar()
            }
        } catch {
            tab.isLaunching = false
            tab.reloadPending = false
            let message = error.localizedDescription
            debugLog("rpc launch failed: \(message)")

            if activeRpcTabID == tab.id {
                statusLabel.stringValue = "LAUNCH ERROR"
                statusLabel.textColor = .systemRed
                showAlert(title: "Could not start pi", message: message)
            }
            rebuildTabBar()
        }
    }

    private func switchRemoteSession(host: RemoteHost, path: String) {
        guard mode == .selfHost else { return }
        guard path.hasPrefix("/"),
              !path.contains("\n"),
              !path.contains("\r") else {
            statusLabel.stringValue = "REMOTE PATH MUST BE ABSOLUTE"
            statusLabel.textColor = .systemRed
            return
        }
        switchSession(to: URL(fileURLWithPath: path), remoteHost: host)
    }

    private func switchSession(to url: URL, remoteHost: RemoteHost? = nil) {
        if remoteHost != nil, mode != .selfHost { return }

        let normalized: URL
        let key: String
        if let remoteHost {
            guard !url.path.isEmpty else { return }
            normalized = url
            key = TabLocationCodec.encode(host: remoteHost, path: normalized.path)
            directoryStore.addRemoteRecent(host: remoteHost, path: normalized.path)
        } else {
            guard let local = directoryStore.normalize(url.path) else {
                statusLabel.stringValue = "DIR MISSING"
                statusLabel.textColor = .systemRed
                return
            }
            normalized = local
            key = local.path
            directoryStore.addRecent(local)
        }

        switch mode {
        case .selfHost:
            if let existing = rpcTabs.first(where: { $0.locationKey == key }) {
                if let blank = activeRpcTab,
                   blank.directory == nil,
                   blank.session == nil,
                   blank.id != existing.id {
                    removeTab(blank)
                }

                activateRpcTab(existing)
                if existing.session == nil {
                    startRpcSession(in: existing, directory: normalized)
                }
                return
            }

            saveActiveTabState()

            let tab: RpcTab
            if let blank = activeRpcTab, blank.directory == nil, blank.session == nil {
                tab = blank
            } else {
                tab = makeBlankTab()
                rpcTabs.append(tab)
            }

            tab.remoteHost = remoteHost
            // Parallel sessions kept for the old folder go with the folder change.
            dropBackgroundSlots(in: tab)
            activateRpcTab(tab)
            startRpcSession(in: tab, directory: normalized)

        case .selfTerminal:
            activeDirectory = normalized

            if let session = terminalSessions[key] {
                activateTerminalSession(session)
                return
            }

            rebuildDirectoryMenu()
            statusLabel.stringValue = "STARTING PI"
            statusLabel.textColor = .systemOrange

            guard !pendingSessions.contains(key) else { return }
            pendingSessions.insert(key)

            launcher.launch(in: normalized) { [weak self] result in
                guard let self else { return }
                self.pendingSessions.remove(key)
                switch result {
                case .success(let session):
                    self.terminalSessions[key] = session
                    if self.activeDirectory.path == key {
                        self.activateTerminalSession(session)
                    } else {
                        self.rebuildDirectoryMenu()
                    }
                case .failure(let error):
                    debugLog("self launch failed: \(error.localizedDescription)")
                    self.statusLabel.stringValue = "LAUNCH ERROR"
                    self.statusLabel.textColor = .systemRed
                    self.targetLabel.stringValue = error.localizedDescription
                    self.rebuildDirectoryMenu()
                    self.showAlert(title: "Could not start pi", message: error.localizedDescription)
                }
            }

        default:
            break
        }
    }

    private func activateTerminalSession(_ session: PiSession) {
        activeDirectory = session.directory
        ttyPath = session.ttyPath
        injector = session.ttyPath.map { TtyInjector(path: $0) }
        appleInjector = session.ttyPath.map { AppleScriptInjector(ttyPath: $0) }
        terminalInjector = AppleScriptInjector(
            ttyPath: session.ttyPath ?? "",
            windowId: session.terminalWindowId
        )

        targetLabel.stringValue = session.ttyPath.map { "TTY \($0)" } ?? "TTY unknown"
        terminalTitleLabel.stringValue = displayPath(session.directory)
        directoryPopup.title = "📁 \(session.directory.lastPathComponent)"
        directoryPopup.toolTip = session.directory.path
        window.title = "pi · \(session.directory.lastPathComponent)"

        rawText.removeAll()
        tape.removeAll()
        // The extension may have already written the current session's
        // response and prompt history into the pipe while the overlay was
        // launching, so only clear them when switching backend modes.
        if mode != .tty {
            responseText = ""
            responseExpanded = false
            responseUserCollapsed = false
            sessionQueries = []
            selectedQueryID = nil
            latestResponseText = ""
        }
        keyTape.agentStatus = .idle
        rebuildQueryMenu()
        updateResponseButton()
        statusLabel.stringValue = "READY"
        statusLabel.textColor = .systemGreen
        rebuildDirectoryMenu()
        layoutViews()
        keyTape.needsDisplay = true
        focusOverlay()

        debugLog("terminal session active dir=\(session.directory.path) tty=\(session.ttyPath ?? "nil")")
    }

    /// Markdown block used when a turn fails. The raw provider text is kept in
    /// a blockquote so it renders predictably even with punctuation/code.
    private static func errorBlock(title: String, message: String) -> String {
        let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.isEmpty ? "Pi ended the request with an error." : body
        let quoted = text
            .components(separatedBy: .newlines)
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
        return "**\(title)**\n\n\(quoted)"
    }

    /// Puts an error (or a retry notice) in the response panel. Errors are
    /// forced open even if the user collapsed the panel, and the last prompt
    /// in the history gets the same text as its answer.
    private func showAssistantFailure(
        _ message: String,
        title: String,
        tab: RpcTab,
        isActive: Bool,
        existingText: String = "",
        statusText: String = "PI ERROR",
        isFinal: Bool = true
    ) {
        let block = Self.errorBlock(title: title, message: message)
        let trimmed = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? block : trimmed + "\n\n---\n\n" + block

        tab.lastError = message.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.assistantText = display
        tab.latestAnswerText = display
        if !tab.queries.isEmpty {
            tab.queries[tab.queries.count - 1].answer = display
        }

        let latestID = tab.queries.last?.id
        if tab.selectedQueryID == nil || tab.selectedQueryID == latestID {
            tab.responseText = display
            tab.responseExpanded = true
            tab.responseUserCollapsed = false
            // The webview is shared by the tab's sessions: a background session's
            // failure must not overwrite what the tab is showing.
            if isActive { renderMarkdown(in: tab.webView, text: display) }
        }

        if isActive {
            responseText = tab.responseText
            responseExpanded = tab.responseExpanded
            responseUserCollapsed = tab.responseUserCollapsed
            updateResponseButton()
            renderMarkdown()
            layoutViews()
            statusLabel.stringValue = statusText
            statusLabel.textColor = isFinal ? .systemRed : .systemOrange
            // Compact view mirrors the status pill in the footer.
            updateFooter()
        }

        debugLog(
            "rpc failure tab=\(tabTitle(tab)) status=\(statusText) final=\(isFinal) "
                + "error=\(tab.lastError?.prefix(200) ?? "")"
        )
        debugLog("rpc failure display=\(display.prefix(400))")
    }

    private func handleRpcEvent(_ record: [String: Any], tabID: UUID, session: RpcSession) {
        guard let tab = rpcTab(withID: tabID),
              let slot = tab.slot(for: session),
              let type = record["type"] as? String else { return }

        // Events can arrive from a background session too. Point the tab's forwarding
        // properties at the slot that owns the session while its event is applied, so
        // its state is updated without touching what the tab is showing.
        let shownSlot = tab.activeSlot
        let isActive = tab.id == activeRpcTabID && shownSlot === slot
        let previousStatus = slot.status
        if shownSlot !== slot { tab.activeSlot = slot }

        if type == "agent_start" || type == "agent_settled" {
            debugLog("rpc event tab=\(tabTitle(tab)) type=\(type)")
        }

        switch type {
        case "thinking_level_changed":
            // pi clamps the level to the model, so the value that comes back is the
            // one to show even when the overlay asked for a different one.
            if let level = record["level"] as? String {
                tab.thinkingLevel = level
                if isActive { rebuildThinkingMenu() }
            }

        case "agent_start":
            tab.status = .processing
            tab.assistantText = ""
            tab.streamingText = ""
            tab.thinkingText = ""
            tab.streamingThinking = ""
            tab.turnSegments = []
            tab.lastError = nil
            tab.firstThinkingAt = nil
            tab.firstTextAt = nil
            tab.timeToFirstThinking = nil
            tab.timeToFirstText = nil
            // A turn can also start without this overlay sending the prompt (a queued
            // follow-up, a resumed run). Those get a fresh stamp here, otherwise the
            // clock would measure from a prompt sent minutes ago; a turn that follows
            // our own send keeps that send's stamp, which is milliseconds earlier.
            if let sent = tab.promptSentAt, Date().timeIntervalSince(sent) < 1.0 {
                // stamped by the send that caused this run
            } else {
                tab.promptSentAt = Date()
            }
            startActivityTicker()
            tab.responseStartedAt = nil
            tab.tokensPerSecond = nil
            tab.streamedChars = 0
            tab.estimatedTokensPerSecond = nil
            if isActive && tab.showThinking {
                ensureThinkingPanelOpen(tab)
                scheduleLiveResponseRender()
            }

        case "agent_settled":
            tab.status = .done
            session.requestSessionStats()
            if tab.assistantText.isEmpty,
               let lastError = tab.lastError,
               !lastError.isEmpty {
                // Some failures only arrive as a retry/command error; make
                // sure the panel is not left blank.
                tab.assistantText = Self.errorBlock(title: "Request failed", message: lastError)
                tab.latestAnswerText = tab.assistantText
            }
            let finalText = tab.assistantText.isEmpty ? tab.streamingText : tab.assistantText
            if !finalText.isEmpty {
                tab.assistantText = finalText
                tab.latestAnswerText = finalText
                if !tab.queries.isEmpty {
                    tab.queries[tab.queries.count - 1].answer = finalText
                }
            }
            if tab.selectedQueryID == nil || tab.selectedQueryID == tab.queries.last?.id {
                // A turn that ends without assistant text (tool-only, aborted) must
                // not blank the answer the panel is still showing.
                if !finalText.isEmpty {
                    tab.responseText = finalText
                    if !tab.responseExpanded && !tab.responseUserCollapsed {
                        tab.responseExpanded = true
                    }
                }
                if isActive { renderTabResponse(tab) }
            }
            notifyTurnFinished(profile: profileName(for: tab), tab: tab)
            debugLog(
                "rpc final tab=\(tabTitle(tab)) chars=\(finalText.count) "
                    + "thinking=\(tab.thinkingText.count) show=\(tab.showThinking) "
                    + "segments=\(tab.turnSegments.count)"
            )
            // An automatic investigation ends here: offer its drafted reply — but never
            // when the turn failed, or the failure text would be offered as a channel
            // message.
            if let pending = tab.autoInvestigation {
                tab.autoInvestigation = nil
                if let error = tab.lastError, !error.isEmpty {
                    debugLog(
                        "im auto investigate reply skipped (turn failed): \(error.prefix(120))"
                    )
                } else {
                    presentAutoInvestigateReply(
                        tab,
                        pending: pending,
                        answer: finalText.isEmpty ? tab.responseText : finalText
                    )
                }
            }

        case "tool_execution_start":
            let name = record["toolName"] as? String ?? "tool"
            let args = record["args"] as? [String: Any]
            tab.activeTool = ToolActivity(
                callID: record["toolCallId"] as? String ?? "",
                name: name,
                summary: ToolActivity.describe(name: name, args: args),
                startedAt: Date()
            )
            tab.turnSegments.append(.tool(TurnTool(
                callID: tab.activeTool?.callID ?? "",
                name: name,
                summary: tab.activeTool?.summary ?? "",
                output: "",
                isError: false,
                duration: nil,
                startedAt: Date()
            )))
            debugLog("rpc tool start tab=\(tabTitle(tab)) name=\(name) args=\(tab.activeTool?.summary ?? "")")
            startToolTicker()
            if isActive {
                updateResponseButton()
                showIdleStatus()
                if responseExpanded { scheduleLiveResponseRender() }
            }

        case "tool_execution_update":
            // Streaming output: keep the tail in the transcript so a long command's
            // log is visible while it runs.
            if let callID = record["toolCallId"] as? String {
                updateTool(
                    callID: callID,
                    output: TurnTool.text(from: record["partialResult"]),
                    tab: tab,
                    isActive: isActive
                )
            }

        case "tool_execution_end":
            let callID = record["toolCallId"] as? String ?? ""
            // pi can run the tool calls of one message concurrently, so this end can
            // belong to a call other than the one the pill is showing — match by id
            // instead of skipping it (skipping left that call "running" forever).
            let finished = tab.turnSegments.last(where: {
                guard case .tool(let tool) = $0 else { return false }
                return callID.isEmpty ? tool.duration == nil : tool.callID == callID
            })
            let finishedTool: TurnTool? = finished.flatMap {
                if case .tool(let tool) = $0 { return tool }
                return nil
            }
            finishTool(
                callID: callID,
                output: TurnTool.text(from: record["result"]),
                isError: record["isError"] as? Bool == true,
                tab: tab,
                isActive: isActive
            )
            debugLog(
                "rpc tool end tab=\(tabTitle(tab)) name=\(finishedTool?.name ?? "-") "
                    + "seconds=\(finishedTool.map { Int(Date().timeIntervalSince($0.startedAt)) } ?? 0) "
                    + "error=\(record["isError"] as? Bool == true)"
            )
            refreshActiveTool(tab)
            if isActive {
                updateResponseButton()
                showIdleStatus()
                if responseExpanded { scheduleLiveResponseRender() }
            }

        case "message_start":
            if (record["message"] as? [String: Any])?["role"] as? String == "assistant" {
                tab.responseStartedAt = Date()
                tab.tokensPerSecond = nil
                tab.streamedChars = 0
                tab.estimatedTokensPerSecond = nil
                // A turn has one assistant message per tool round. These buffers are
                // per message: carrying them over appends the next round's deltas to
                // the previous round's reasoning and repeats blocks in the transcript.
                tab.streamingText = ""
                tab.streamingThinking = ""
            }

        case "message_update":
            if let usage = record["usage"] as? [String: Any] {
                applyUsage(usage, tab: tab, isActive: isActive)
            }
            if let update = record["assistantMessageEvent"] as? [String: Any] {
                let updateType = update["type"] as? String
                if updateType == "error",
                   (update["reason"] as? String) != "aborted" {
                    let message = (update["error"] as? String)
                        ?? (update["reason"] as? String)
                        ?? "The provider stream ended with an error."
                    showAssistantFailure(
                        message,
                        title: "Request failed",
                        tab: tab,
                        isActive: isActive,
                        statusText: "PI ERROR"
                    )
                } else if updateType == "thinking_delta",
                          let delta = update["delta"] as? String {
                    tab.streamingThinking += delta
                    appendThinking(delta, tab: tab)
                    noteFirstToken(kind: .thinking, tab: tab, isActive: isActive)
                    noteStreamDelta(delta, tab: tab, isActive: isActive)
                    if isActive && tab.showThinking {
                        ensureThinkingPanelOpen(tab)
                        scheduleLiveResponseRender()
                    }
                } else if updateType == "thinking_end",
                          let content = update["content"] as? String {
                    tab.streamingThinking = content
                    setThinking(content, tab: tab)
                    if isActive && tab.showThinking {
                        ensureThinkingPanelOpen(tab)
                        scheduleLiveResponseRender()
                    }
                } else if updateType == "text_delta",
                          let delta = update["delta"] as? String {
                    tab.streamingText += delta
                    noteFirstToken(kind: .text, tab: tab, isActive: isActive)
                    noteStreamDelta(delta, tab: tab, isActive: isActive)
                    if isActive && tab.showThinking {
                        scheduleLiveResponseRender()
                    }
                } else if updateType == "text_end",
                          let content = update["content"] as? String {
                    tab.streamingText = content
                    if isActive && tab.showThinking {
                        scheduleLiveResponseRender()
                    }
                }
            }

        case "message_end":
            // A turn cannot end with a tool still "running"; losing the end event
            // (aborted call, provider error) must not leave the pill stuck.
            if (record["message"] as? [String: Any])?["role"] as? String == "assistant" {
                tab.activeTool = nil
            }
            if let message = record["message"] as? [String: Any],
               let role = message["role"] as? String {
                let text = RpcSession.messageText(from: message)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if role == "user" {
                    let id = Self.queryID(from: message, fallbackIndex: nil)
                    if !tab.queries.contains(where: { $0.id == id }) {
                        tab.queries.append(
                            SessionQuery(
                                id: id,
                                prompt: text.isEmpty ? "(image prompt)" : text,
                                answer: ""
                            )
                        )
                        if isActive {
                            sessionQueries = tab.queries
                            rebuildQueryMenu()
                            layoutViews()
                        }
                    }
                } else if role == "assistant" {
                    if let usage = message["usage"] as? [String: Any] {
                        applyUsage(usage, tab: tab, isActive: isActive)
                    }
                    let thinking = RpcSession.messageThinking(from: message)
                    if !thinking.isEmpty {
                        tab.thinkingText = thinking
                        setThinking(thinking, tab: tab)
                    } else if !tab.streamingThinking.isEmpty {
                        // Deltas arrived but the final message carried no reasoning
                        // field; keep what streamed for this message only.
                        tab.thinkingText = tab.streamingThinking
                        setThinking(tab.streamingThinking, tab: tab)
                    }
                    // Do not carry this message's reasoning into the next one: a
                    // tool-round message with no thinking would repeat the block.
                    tab.streamingThinking = ""
                    if !tab.thinkingText.isEmpty {
                        debugLog(
                            "rpc thinking tab=\(tabTitle(tab)) chars=\(tab.thinkingText.count)"
                        )
                    }

                    let stopReason = message["stopReason"] as? String ?? ""
                    let isAborted = stopReason == "aborted"
                    let errorMessage = (message["errorMessage"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    if !isAborted, let errorMessage, !errorMessage.isEmpty {
                        showAssistantFailure(
                            errorMessage,
                            title: "Request failed",
                            tab: tab,
                            isActive: isActive,
                            existingText: text
                        )
                    } else if stopReason == "error", text.isEmpty {
                        showAssistantFailure(
                            "Pi ended the request with an error and no details.",
                            title: "Request failed",
                            tab: tab,
                            isActive: isActive
                        )
                    } else if !text.isEmpty {
                        tab.assistantText = text
                        tab.latestAnswerText = text
                        if !tab.queries.isEmpty {
                            tab.queries[tab.queries.count - 1].answer = text
                            if !tab.thinkingText.isEmpty {
                                tab.queries[tab.queries.count - 1].thinking = tab.thinkingText
                            }
                        }
                        let latestID = tab.queries.last?.id
                        if tab.selectedQueryID == nil || tab.selectedQueryID == latestID {
                            tab.responseText = text
                            if !tab.responseExpanded && !tab.responseUserCollapsed {
                                tab.responseExpanded = true
                            }
                            if isActive { renderTabResponse(tab) }
                        }
                    }
                }
            }

        case "agent_end":
            // Safety net: if the stream skipped message_end but the final run
            // carries an error message, surface it instead of leaving a blank
            // response panel. Retrying runs are handled by auto_retry_*.
            if record["willRetry"] as? Bool != true,
               tab.assistantText.isEmpty,
               let messages = record["messages"] as? [[String: Any]] {
                for message in messages.reversed() where message["role"] as? String == "assistant" {
                    if let errorMessage = (message["errorMessage"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !errorMessage.isEmpty {
                        showAssistantFailure(
                            errorMessage,
                            title: "Request failed",
                            tab: tab,
                            isActive: isActive
                        )
                        break
                    }
                    if message["stopReason"] as? String == "error" {
                        showAssistantFailure(
                            "Pi ended the request with an error and no details.",
                            title: "Request failed",
                            tab: tab,
                            isActive: isActive
                        )
                        break
                    }
                }
            }

        case "auto_retry_start":
            let attempt = record["attempt"] as? Int ?? 1
            let maxAttempts = record["maxAttempts"] as? Int ?? attempt
            let message = record["errorMessage"] as? String ?? "Request failed"
            tab.lastError = message
            let title = "Request failed — retrying \(attempt)/\(maxAttempts)"
            if tab.assistantText.isEmpty && tab.streamingText.isEmpty {
                showAssistantFailure(
                    message,
                    title: title,
                    tab: tab,
                    isActive: isActive,
                    statusText: "RETRYING \(attempt)/\(maxAttempts)",
                    isFinal: false
                )
            } else if isActive {
                statusLabel.stringValue = "RETRYING \(attempt)/\(maxAttempts)"
                statusLabel.textColor = .systemOrange
            }

        case "auto_retry_end":
            if record["success"] as? Bool == false {
                let finalError = (record["finalError"] as? String)
                    ?? tab.lastError
                    ?? "Request failed after retries"
                showAssistantFailure(
                    finalError,
                    title: "Request failed",
                    tab: tab,
                    isActive: isActive,
                    statusText: "PI ERROR"
                )
            } else {
                tab.lastError = nil
            }

        case "response":
            let command = record["command"] as? String
            let success = record["success"] as? Bool ?? false
            let data = record["data"] as? [String: Any]

            if !success {
                let error = record["error"] as? String ?? "RPC command failed"
                debugLog("rpc error tab=\(tabTitle(tab)) command=\(command ?? "?"): \(error)")

                if command == "prompt" {
                    tab.status = .idle
                    showAssistantFailure(
                        error,
                        title: "Prompt failed",
                        tab: tab,
                        isActive: isActive,
                        statusText: "PROMPT ERROR"
                    )
                } else if command == "set_model", isActive {
                    statusLabel.stringValue = "MODEL ERROR"
                    statusLabel.textColor = .systemRed
                    rebuildModelMenu()
                } else if command == "get_available_models", isActive {
                    statusLabel.stringValue = "MODEL REFRESH ERROR"
                    statusLabel.textColor = .systemRed
                } else if command == "set_session_name" {
                    tab.pendingSessionName = nil
                    session.requestState()
                    if isActive {
                        statusLabel.stringValue = "NAME ERROR"
                        statusLabel.textColor = .systemRed
                    }
                }
                // Compaction failures are reported by `compaction_end`, which also covers
                // auto compaction; flashing here as well would double-print the status.
            } else {
                switch command {
                case "get_state":
                    if let model = data?["model"] as? [String: Any] {
                        tab.currentModel = model
                        if let window = intValue(model["contextWindow"]), window > 0 {
                            tab.contextWindow = window
                        }
                    }
                    if let level = data?["thinkingLevel"] as? String {
                        tab.thinkingLevel = level
                    }
                    // A get_state reply reflects the live flag, so a tab switch or a
                    // refresh while a summary is running still reads as COMPACTING.
                    if let compacting = data?["isCompacting"] as? Bool {
                        tab.isCompacting = compacting
                        if isActive { showIdleStatus() }
                    }
                    if let file = data?["sessionFile"] as? String {
                        if tab.sessionFile != file {
                            tab.sessionFile = file
                            if isActive { saveOpenTabs() }
                            // A fresh remote session file appears after the RPC
                            // child starts; rescan so it is in the Sessions row
                            // too, not only in the "current" label.
                            if isActive { refreshSessionRow() }
                        }
                    } else {
                        tab.sessionFile = nil
                    }
                    if let pending = tab.pendingSessionName {
                        if let returned = data?["sessionName"] as? String,
                           returned == pending {
                            tab.sessionName = returned
                            tab.pendingSessionName = nil
                        } else {
                            tab.sessionName = pending
                        }
                    } else {
                        tab.sessionName = data?["sessionName"] as? String
                    }
                    if isActive {
                        rebuildModelMenu()
                        rebuildThinkingMenu()
                        rebuildSessionMenu()
                        // The state reply can carry a different model (a resumed
                        // session, or the default model of a fresh one), so the
                        // footer's window has to be redrawn with it.
                        updateFooter()
                    }
                    if tab.reloadPending {
                        tab.reloadPending = false
                        if isActive {
                            debugLog("pi reload confirmed tab=\(tabTitle(tab))")
                            flashStatus("PI RELOADED", tone: .ok)
                        }
                    }

                case "switch_session":
                    debugLog(
                        "rpc switch_session tab=\(tabTitle(tab)) "
                            + "cancelled=\(data?["cancelled"] as? Bool == true) "
                            + "file=\((data?["sessionFile"] as? String).map { ($0 as NSString).lastPathComponent } ?? "-")"
                    )
                    if data?["cancelled"] as? Bool == true {
                        if isActive {
                            statusLabel.stringValue = "SWITCH CANCELED"
                            statusLabel.textColor = .systemOrange
                        }
                    } else {
                        // The conversation changed: drop the old transcript and
                        // show the resumed session's last answer instead.
                        tab.assistantText = ""
                        tab.streamingText = ""
                        // A compaction belongs to the conversation just left, so the
                        // footer's `↓` marker goes with it.
                        tab.compactedBefore = nil
                        tab.compactedAfter = nil
                        tab.isCompacting = false
                        tab.latestAnswerText = ""
                        tab.thinkingText = ""
                        tab.streamingThinking = ""
                        tab.turnSegments = []
                        tab.lastError = nil
                        tab.pendingSessionName = nil
                        tab.reloadPending = false
                        tab.responseText = ""
                        tab.responseExpanded = false
                        tab.responseUserCollapsed = false
                        tab.queries = []
                        tab.selectedQueryID = nil
                        tab.status = .idle
                        // Same rule as new_session: the usage of the conversation
                        // just left must not show up under the resumed one.
                        tab.contextTokens = nil
                        tab.tokensPerSecond = nil
                        tab.responseStartedAt = nil
                        tab.streamedChars = 0
                        tab.estimatedTokensPerSecond = nil
                        session.requestState()
                        session.requestLastAssistantText()
                        session.requestEntries()
                        session.requestCommands()
                        if isActive {
                            responseText = ""
                            responseExpanded = false
                            responseUserCollapsed = false
                            sessionQueries = []
                            selectedQueryID = nil
                            rebuildQueryMenu()
                            statusLabel.stringValue = "READY"
                            statusLabel.textColor = .systemGreen
                            keyTape.agentStatus = .idle
                            renderMarkdown()
                            layoutViews()
                            rebuildSessionMenu()
                        }
                    }

                case "new_session":
                    debugLog(
                        "rpc new_session tab=\(tabTitle(tab)) "
                            + "cancelled=\(data?["cancelled"] as? Bool == true)"
                    )
                    if data?["cancelled"] as? Bool == true {
                        if isActive {
                            statusLabel.stringValue = "NEW SESSION CANCELED"
                            statusLabel.textColor = .systemOrange
                        }
                    } else {
                        tab.assistantText = ""
                        tab.streamingText = ""
                        // A compaction belongs to the conversation just left, so the
                        // footer's `↓` marker goes with it.
                        tab.compactedBefore = nil
                        tab.compactedAfter = nil
                        tab.isCompacting = false
                        tab.latestAnswerText = ""
                        tab.thinkingText = ""
                        tab.streamingThinking = ""
                        tab.turnSegments = []
                        tab.lastError = nil
                        tab.responseText = ""
                        tab.responseExpanded = false
                        tab.responseUserCollapsed = false
                        tab.queries = []
                        tab.selectedQueryID = nil
                        tab.status = .idle
                        tab.sessionName = nil
                        tab.pendingSessionName = nil
                        tab.reloadPending = false
                        tab.sessionFile = nil
                        // The footer numbers belong to the conversation just left:
                        // pi reports no usage for the new session until its first
                        // assistant reply, so a stale count would otherwise sit in
                        // the meter looking like the new session inherited it.
                        tab.contextTokens = nil
                        tab.tokensPerSecond = nil
                        tab.responseStartedAt = nil
                        tab.streamedChars = 0
                        tab.estimatedTokensPerSecond = nil
                        // pi starts a new session from the settings default model; the
                        // selection made in the conversation just left is not carried
                        // over. Re-apply it, and take the window from the model we are
                        // re-applying: pi handles RPC lines concurrently, so the
                        // get_state sent below can be answered while the switch is still
                        // in flight and would otherwise report the default model.
                        if let model = tab.currentModel,
                           let provider = model["provider"] as? String,
                           let modelId = model["id"] as? String {
                            session.setModel(provider: provider, modelId: modelId)
                            // The re-applied model is the one the session will run,
                            // so its window is the right number to show while the
                            // switch is in flight (the `set_model` reply confirms).
                            if let window = intValue(model["contextWindow"]), window > 0 {
                                tab.contextWindow = window
                            }
                        }
                        session.requestState()
                        session.requestLastAssistantText()
                        session.requestEntries()
                        session.requestCommands()
                        if isActive {
                            responseText = ""
                            responseExpanded = false
                            responseUserCollapsed = false
                            latestResponseText = ""
                            sessionQueries = []
                            selectedQueryID = nil
                            rebuildQueryMenu()
                            updateResponseButton()
                            statusLabel.stringValue = "READY"
                            statusLabel.textColor = .systemGreen
                            keyTape.agentStatus = .idle
                            renderMarkdown()
                            updateFooter()
                            layoutViews()
                            rebuildSessionMenu()
                        }
                        if isActive { refreshSessionRow() }
                    }

                case "get_last_assistant_text":
                    if let text = data?["text"] as? String, !text.isEmpty {
                        tab.assistantText = text
                        tab.latestAnswerText = text
                        if tab.selectedQueryID == nil {
                            tab.responseText = text
                            if !tab.responseExpanded && !tab.responseUserCollapsed {
                                tab.responseExpanded = true
                            }
                            if isActive { renderTabResponse(tab) }
                        }
                        if isActive {
                            responseText = tab.responseText
                            responseExpanded = tab.responseExpanded
                            updateResponseButton()
                            renderMarkdown()
                            layoutViews()
                        }
                    }

                case "get_entries":
                    let entries = data?["entries"] as? [[String: Any]] ?? []
                    let messages = Self.activeBranch(
                        from: entries,
                        leafId: data?["leafId"] as? String
                    ).compactMap { $0["message"] as? [String: Any] }
                    if !entries.isEmpty || data?["leafId"] != nil {
                        tab.queries = Self.buildQueries(from: messages)
                        if let id = tab.selectedQueryID,
                           !tab.queries.contains(where: { $0.id == id }) {
                            tab.selectedQueryID = nil
                        }
                        if let id = tab.selectedQueryID,
                           let query = tab.queries.first(where: { $0.id == id }) {
                            tab.responseText = query.answer
                        } else if let latest = tab.queries.last?.answer, !latest.isEmpty {
                            tab.assistantText = latest
                            tab.latestAnswerText = latest
                            tab.responseText = latest
                            if !tab.responseExpanded && !tab.responseUserCollapsed {
                                tab.responseExpanded = true
                            }
                        }
                        if isActive { renderTabResponse(tab) }
                        if isActive {
                            sessionQueries = tab.queries
                            selectedQueryID = tab.selectedQueryID
                            rebuildQueryMenu()
                            renderMarkdown()
                            layoutViews()
                        }
                        debugLog(
                            "rpc queries tab=\(tabTitle(tab)) count=\(tab.queries.count) "
                                + "selected=\(tab.selectedQueryID ?? "latest")"
                        )
                    }

                case "get_available_models":
                    if let models = data?["models"] as? [[String: Any]] {
                        let before = Set((tab.models ?? []).compactMap { $0["id"] as? String })
                        let after = Set(models.compactMap { $0["id"] as? String })
                        tab.models = models
                        if isActive {
                            rebuildModelMenu()
                            if tab.modelRefreshRetries > 0
                                || statusLabel.stringValue == "REFRESHING MODELS" {
                                let added = after.subtracting(before).sorted()
                                debugLog(
                                    "model refresh done tab=\(tabTitle(tab)) models=\(models.count) "
                                        + "added=\(added.joined(separator: ","))"
                                )
                                flashStatus("MODELS REFRESHED", tone: .ok)
                            }
                        }
                    }

                case "get_available_thinking_levels":
                    if let levels = data?["levels"] as? [String] {
                        tab.thinkingLevels = levels
                        if isActive { rebuildThinkingMenu() }
                    }

                case "get_session_stats":
                    if let usage = data?["contextUsage"] as? [String: Any] {
                        // `tokens` is null straight after a compaction; keep the estimate the
                        // `compact` result seeded instead of dropping the meter to `—` for
                        // the next turn.
                        if let tokens = intValue(usage["tokens"]) { tab.contextTokens = tokens }
                        if let window = intValue(usage["contextWindow"]), window > 0 {
                            tab.contextWindow = window
                        }
                    }
                    if isActive { updateFooter() }

                case "set_session_name":
                    if let pending = tab.pendingSessionName {
                        tab.sessionName = pending
                    }
                    if isActive {
                        debugLog(
                            "session rename confirmed tab=\(tabTitle(tab)) "
                                + "name=\(tab.sessionName ?? "")"
                        )
                        flashStatus("SESSION NAMED", tone: .ok)
                        refreshSessionRow()
                    }

                case "get_commands":
                    let parsed = (data?["commands"] as? [[String: Any]] ?? [])
                        .compactMap(PiCommand.init(json:))
                    tab.commands = parsed.filter {
                        $0.source == "skill" || $0.name == "mcp"
                    }
                    debugLog(
                        "rpc commands tab=\(tabTitle(tab)) total=\(parsed.count) "
                            + "kept=\(tab.commands.count)"
                    )
                    if isActive {
                        updateCommandPalette()
                    }

                case "set_model":
                    if let model = data {
                        tab.currentModel = model
                        // The reply carries the model that is now applied, which is the
                        // last word on the window: a `get_state` sent right after
                        // `set_model` can be answered while the switch is still in
                        // flight and reports the previous model's window.
                        if let window = intValue(model["contextWindow"]), window > 0 {
                            tab.contextWindow = window
                        }
                        // The reply also marks the end of the race, so re-read what
                        // depends on the applied model: pi clamps the thinking level
                        // and its supported list is per model.
                        session.requestState()
                        session.requestThinkingLevels()
                        if isActive {
                            rebuildModelMenu()
                            updateFooter()
                            statusLabel.stringValue = "READY"
                            statusLabel.textColor = .systemGreen
                        }
                    }

                case "prompt":
                    if data?["disposition"] as? String == "handled" {
                        tab.status = .idle
                    }

                default:
                    break
                }
            }

        case "compaction_start":
            // Covers both `/compact` and pi's own threshold/overflow compaction, which
            // otherwise leave no trace in the overlay.
            tab.isCompacting = true
            if isActive {
                showIdleStatus()
                updateSendButton()
            }

        case "compaction_end":
            tab.isCompacting = false
            let reason = record["reason"] as? String
            let result = record["result"] as? [String: Any]
            debugLog(
                "compaction tab=\(tabTitle(tab)) reason=\(reason ?? "?") "
                    + "before=\(intValue(result?["tokensBefore"]) ?? -1) "
                    + "after=\(intValue(result?["estimatedTokensAfter"]) ?? -1) "
                    + "aborted=\(record["aborted"] as? Bool == true)"
            )
            if let result {
                // `contextUsage.tokens` is null until the next assistant response, so the
                // meter is seeded from the post-compaction estimate instead of reading `—`
                // right after the work that just freed the window.
                let after = intValue(result["estimatedTokensAfter"])
                if let after, after > 0 { tab.contextTokens = after }
                tab.compactedBefore = intValue(result["tokensBefore"])
                tab.compactedAfter = after
                if isActive {
                    flashStatus(
                        compactionMessage(
                            before: tab.compactedBefore,
                            after: after,
                            reason: reason
                        ),
                        tone: .ok
                    )
                }
            } else if isActive && record["aborted"] as? Bool == true {
                flashStatus("COMPACT CANCELLED", tone: .warn)
            } else if isActive {
                flashStatus("COMPACT ERROR", tone: .bad)
            }
            if isActive {
                updateFooter()
                // The send pill goes back to Send now that a prompt is allowed again.
                updateSendButton()
            }

        case "extension_ui_request":
            handleRpcExtensionRequest(record, tabID: tabID, session: session)

        default:
            break
        }

        tab.activeSlot = shownSlot

        if isActive {
            responseText = tab.responseText
            responseExpanded = tab.responseExpanded
            responseUserCollapsed = tab.responseUserCollapsed
            sessionQueries = tab.queries
            selectedQueryID = tab.selectedQueryID
            keyTape.agentStatus = tab.status
            keyTape.needsDisplay = true
            updateResponseButton()

            if type == "message_end" || type == "agent_settled" {
                layoutViews()
                renderMarkdown()
            }
            if type == "agent_settled" {
                refreshSessionRow()
                showIdleStatus()
            }
            if tab.status != previousStatus {
                rebuildTabBar()
            }
            updateFooter()
            updateStatusItem()
        } else {
            // A background session starting or settling changes the tab strip's
            // background-busy marker, so the strip has to be rebuilt.
            if slot.status != previousStatus, tab.id == activeRpcTabID {
                rebuildTabBar()
            }
            if type == "agent_start" || type == "agent_settled" || type == "response"
                || type == "extension_ui_request" {
                // One line per turn milestone for a background session; delta events
                // would flood the log and change nothing on screen.
                debugLog(
                    "rpc background tab=\(tab.displayName) type=\(type) "
                        + "status=\(slot.status == .processing ? "processing" : slot.status == .done ? "done" : "idle")"
                )
            }
        }
    }

    private func handleRpcExit(tabID: UUID, session: RpcSession, status: Int32) {
        guard let tab = rpcTab(withID: tabID),
              let slot = tab.slot(for: session) else { return }

        let shownSlot = tab.activeSlot
        let isActive = tab.id == activeRpcTabID && shownSlot === slot
        if shownSlot !== slot { tab.activeSlot = slot }
        defer { tab.activeSlot = shownSlot }

        tab.session = nil
        tab.status = .idle
        tab.exitStatus = status
        tab.reloadPending = false

        if isActive {
            keyTape.agentStatus = .idle
            keyTape.needsDisplay = true
            if tab.isRemote {
                statusLabel.stringValue = "SSH/PI EXITED (\(status))"
            } else {
                statusLabel.stringValue = "PI EXITED (\(status))"
            }
            statusLabel.textColor = .systemRed
            pidLabel.stringValue = tab.isRemote ? "ssh —" : "pi —"
            compactPidLabel.stringValue = pidLabel.stringValue
            pidLabel.toolTip = nil
            modelPopup.isEnabled = false
            modelPopup.toolTip = "pi exited"

            if status != 0 {
                let detail = session.recentStderr()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !detail.isEmpty {
                    showAlert(
                        title: tab.remoteHost.map { "\($0.display): pi exited (\(status))" }
                            ?? "pi exited (\(status))",
                        message: String(detail.suffix(1500))
                    )
                }
            }
        }

        if isActive {
            rebuildTabBar()
            rebuildDirectoryMenu()
            updateStatusItem()
        }
        debugLog(
            "rpc exit tab=\(tabTitle(tab)) status=\(status) active=\(isActive)"
        )
    }

    private func handleRpcExtensionRequest(
        _ request: [String: Any],
        tabID: UUID,
        session: RpcSession
    ) {
        let method = request["method"] as? String ?? ""
        switch method {
        case "setTitle":
            if tabID == activeRpcTabID,
               let title = request["title"] as? String,
               !title.isEmpty {
                window.title = title
            }
        case "notify":
            if let message = request["message"] as? String {
                debugLog("rpc notify[\(tabID)]: \(message)")
                if let until = mcpCaptureUntil, Date() < until {
                    mcpCaptureLines.append(message)
                }
            }
        case "confirm", "select", "input", "editor":
            dialogQueue.append((tabID, session, request))
            showNextRpcDialog()
        default:
            break
        }
    }

    private func showNextRpcDialog() {
        guard !dialogVisible, !dialogQueue.isEmpty, mode == .selfHost else { return }

        if window.attachedSheet != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showNextRpcDialog()
            }
            return
        }

        let item = dialogQueue.removeFirst()
        let session = item.session
        guard let tab = rpcTab(withID: item.tabID), session.isRunning else {
            showNextRpcDialog()
            return
        }

        let request = item.request
        guard let id = request["id"] as? String else { return }
        let method = request["method"] as? String ?? ""

        let alert = NSAlert()
        alert.messageText = request["title"] as? String ?? "pi"
        var infoParts: [String] = []
        if let message = request["message"] as? String, !message.isEmpty {
            infoParts.append(message)
        }
        infoParts.append(
            "Session: "
                + (tab.remoteHost.map { "\($0.display):\(tab.directory?.path ?? "")" }
                    ?? tab.directory.map { displayPath($0) }
                    ?? "New Tab")
        )
        alert.informativeText = infoParts.joined(separator: "\n\n")
        alert.alertStyle = .informational

        var popup: NSPopUpButton?
        var textField: NSTextField?
        var textView: NSTextView?

        switch method {
        case "confirm":
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

        case "select":
            let options = request["options"] as? [String] ?? []
            let picker = NSPopUpButton(
                frame: NSRect(x: 0, y: 0, width: 280, height: 26),
                pullsDown: false
            )
            picker.addItems(withTitles: options)
            alert.accessoryView = picker
            popup = picker
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

        case "input":
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.placeholderString = request["placeholder"] as? String ?? ""
            alert.accessoryView = field
            textField = field
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

        case "editor":
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
            editor.isRichText = false
            editor.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            editor.string = request["prefill"] as? String ?? ""
            editor.isVerticallyResizable = true
            editor.autoresizingMask = [.width]
            scroll.documentView = editor
            alert.accessoryView = scroll
            textView = editor
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

        default:
            session.cancelExtensionUI(id: id)
            showNextRpcDialog()
            return
        }

        dialogVisible = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.dialogVisible = false
            defer { self.showNextRpcDialog() }

            if response == .alertFirstButtonReturn {
                switch method {
                case "confirm":
                    session.respondExtensionUI(id: id, confirmed: true)
                case "select":
                    session.respondExtensionUI(id: id, value: popup?.titleOfSelectedItem ?? "")
                case "input":
                    session.respondExtensionUI(id: id, value: textField?.stringValue ?? "")
                case "editor":
                    session.respondExtensionUI(id: id, value: textView?.string ?? "")
                default:
                    break
                }
            } else if response == .alertSecondButtonReturn {
                if method == "confirm" {
                    session.respondExtensionUI(id: id, confirmed: false)
                } else {
                    session.cancelExtensionUI(id: id)
                }
            } else {
                session.cancelExtensionUI(id: id)
            }
            self.focusOverlay()
        }
    }

    /// Relaunch the overlay itself from the menu-bar status item. Sessions are
    /// already mirrored into profiles.conf, so the new process restores the tab
    /// strip and resumes each tab's conversation. Refuses while a turn or a
    /// compaction runs because quitting stops the RPC children mid-turn.
    private func restartOverlayUI() {
        guard !isProcessingActive else {
            flashStatus("BUSY — CANNOT RESTART", tone: .warn)
            return
        }

        // An installed overlay lives in PiOverlay.app: let LaunchServices start a
        // fresh instance so the bundle (binary, extension, notifier) is used. A
        // bare `make` build re-execs itself with the arguments it was given.
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            NSWorkspace.shared.openApplication(
                at: bundle,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                guard error == nil else {
                    debugLog("restart overlay failed: \(error?.localizedDescription ?? "unknown")")
                    DispatchQueue.main.async {
                        self.flashStatus("RESTART FAILED", tone: .bad)
                    }
                    return
                }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }

        let executable = URL(fileURLWithPath: Bundle.main.executablePath
            ?? CommandLine.arguments[0])
        let process = Process()
        process.executableURL = executable
        process.arguments = Array(CommandLine.arguments.dropFirst())
        do {
            try process.run()
        } catch {
            debugLog("restart overlay failed: \(error.localizedDescription)")
            flashStatus("RESTART FAILED", tone: .bad)
            return
        }
        debugLog("restart overlay pid=\(process.processIdentifier) exec=\(executable.path)")
        NSApp.terminate(nil)
    }

    @objc private func restartActiveSession() {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let directory = tab.directory else { return }
        tab.exitStatus = nil
        startRpcSession(in: tab, directory: directory, resumeLatest: true)
    }

    @objc private func closeActiveSession() {
        if mode == .selfHost {
            closeActiveTab()
            return
        }

        let key = activeDirectory.path
        guard mode == .selfTerminal,
              let session = terminalSessions.removeValue(forKey: key) else { return }
        launcher.close(session)
        resetActiveSessionUI()
    }

    private func resetActiveSessionUI() {
        injector?.closeAll()
        injector = nil
        appleInjector = nil
        terminalInjector = nil
        ttyPath = nil
        statusLabel.stringValue = "NO PI SESSION"
        statusLabel.textColor = .systemOrange
        targetLabel.stringValue = "NO SESSION"
        pidLabel.stringValue = ""
        pidLabel.toolTip = nil
        modelPopup.removeAllItems()
        modelPopup.addItem(withTitle: "Model…")
        modelPopup.isEnabled = false
        modelPopup.toolTip = "Model for this pi RPC session"
        rawText.removeAll()
        tape.removeAll()
        responseText = ""
        responseExpanded = false
        responseUserCollapsed = false
        keyTape.agentStatus = .idle
        updateResponseButton()
        rebuildDirectoryMenu()
        layoutViews()
        renderMarkdown()
        keyTape.needsDisplay = true
        focusOverlay()
    }

    private func sendToActiveSession(_ text: String) -> Bool {
        if mode == .selfHost {
            guard let tab = activeRpcTab,
                  let session = tab.session,
                  session.isRunning else {
                statusLabel.stringValue = "NO PI SESSION"
                statusLabel.textColor = .systemRed
                return false
            }
            guard session.prompt(text, images: pendingImages) else {
                statusLabel.stringValue = "SEND ERROR"
                statusLabel.textColor = .systemRed
                return false
            }

            tab.status = .processing
            tab.promptSentAt = Date()
            tab.firstThinkingAt = nil
            tab.firstTextAt = nil
            tab.timeToFirstThinking = nil
            tab.timeToFirstText = nil
            startActivityTicker()
            updateFooter()
            tab.rawText = ""
            tab.tape = []
            clearAttachments()
            // A new question returns the viewer to the latest answer; the
            // prompt itself appears in the dropdown via message_end.
            tab.selectedQueryID = nil
            selectedQueryID = nil
            tab.responseText = tab.latestAnswerText.isEmpty
                ? tab.streamingText
                : tab.latestAnswerText
            responseText = tab.responseText
            rebuildQueryMenu()
            layoutViews()
            keyTape.agentStatus = .processing
            keyTape.needsDisplay = true
            rebuildTabBar()
            return true
        }

        guard terminalSessions[activeDirectory.path] != nil else {
            statusLabel.stringValue = "NO PI SESSION"
            statusLabel.textColor = .systemRed
            return false
        }

        // Fast path: only works when the overlay shares the controlling TTY.
        if let tty = ttyPath, tty == controllingTTY(), let inj = injector {
            if inj.inject(text + "\r") {
                return true
            }
            debugLog("self tty inject failed: \(inj.lastError)")
        }

        // Primary path for GUI-launched overlays.
        if let inj = terminalInjector, inj.sendTerminalScript(text) {
            focusOverlay()
            return true
        }

        // Last resort: type into the frontmost Terminal window.
        if let inj = terminalInjector, inj.activateWindow() {
            let ok = inj.sendText(text)
            if ok {
                _ = inj.sendKey(36)
            }
            focusOverlay()
            return ok
        }

        return false
    }

    func shutdown() {
        if let responseCopyMonitor {
            NSEvent.removeMonitor(responseCopyMonitor)
            self.responseCopyMonitor = nil
        }
        commandPalettePanel.orderOut(nil)
        inlinePickerPanel.orderOut(nil)
        // Do not autosave the 96 pt compact frame for the next launch.
        if isCompact, let frame = compactRestoreFrame {
            isCompact = false
            window.setFrame(frame, display: false)
        }
        injector?.closeAll()
        for tab in rpcTabs {
            tab.stopAllSessions()
        }
        for runtime in profileRuntime.values {
            for tab in runtime.tabs {
                tab.stopAllSessions()
            }
        }
        profileRuntime.removeAll()
        // The chat streamers outlive profile switches by design, so quit is the
        // one place that has to take them down.
        for streamer in imStreamers.values { streamer.stop() }
        imStreamers.removeAll()
        imInbox.removeAll()
        pendingSessions.removeAll()
        dialogQueue.removeAll()
    }

    private func focusOverlay() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        keyTape.focusTextView()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    private static func markdownHTML(style: ResponseStyle) -> String {
        let js = overlayResourceURL("markdown-it.min.js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let css = style == .terminal ? markdownTerminalCSS : markdownClassicCSS
        // Terminal style draws markdown tables as Unicode boxes, the way the pi TUI does;
        // classic keeps the HTML table.
        let boxTables = style == .terminal ? "true" : "false"

        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
        \(css)
        </style>
        <script>\(js)</script>
        </head>
        <body>
        <div id="content"></div>
        <script>
        const md = window.markdownit
          ? window.markdownit({ html: false, linkify: true, typographer: true, breaks: true })
          : null;
        const boxTables = \(boxTables);

        // Plain text of a cell's inline tokens: styling is dropped so the box columns
        // line up regardless of the font's inline-code metrics.
        function cellText(tokens) {
          let out = "";
          for (const t of tokens || []) {
            if (t.type === "text" || t.type === "code_inline") out += t.content;
            else if (t.type === "softbreak" || t.type === "hardbreak") out += " ";
            else if (t.children) out += cellText(t.children);
          }
          return out;
        }
        function charWidth(cp) {
          if (cp === 0) return 0;
          if (cp < 32) return 0;
          // Combining marks, variation selectors and joiners do not advance a cell.
          if ((cp >= 0x0300 && cp <= 0x036f) || (cp >= 0x1ab0 && cp <= 0x1aff)
              || (cp >= 0x1dc0 && cp <= 0x1dff) || (cp >= 0x20d0 && cp <= 0x20ff)
              || (cp >= 0xfe00 && cp <= 0xfe0f) || (cp >= 0xfe20 && cp <= 0xfe2f)
              || cp === 0x200b || cp === 0x200d) {
            return 0;
          }
          if ((cp >= 0x1100 && cp <= 0x115f) || (cp >= 0x2e80 && cp <= 0xa4cf)
              || (cp >= 0xac00 && cp <= 0xd7a3) || (cp >= 0xf900 && cp <= 0xfaff)
              || (cp >= 0xfe30 && cp <= 0xfe4f) || (cp >= 0xff00 && cp <= 0xff60)
              || (cp >= 0xffe0 && cp <= 0xffe6)
              || (cp >= 0x2600 && cp <= 0x27bf) || (cp >= 0x2b00 && cp <= 0x2bff)
              || (cp >= 0x1f000 && cp <= 0x1faff)) {
            return 2;
          }
          return 1;
        }
        function displayWidth(s) {
          let w = 0;
          for (const ch of s) w += charWidth(ch.codePointAt(0));
          return w;
        }
        function padCell(s, width) {
          return s + " ".repeat(Math.max(0, width - displayWidth(s)));
        }
        function wrapCell(text, width) {
          if (displayWidth(text) <= width) return [text];
          const words = text.split(/\\s+/).filter(Boolean);
          const lines = [];
          let line = "";
          for (const word of words) {
            const candidate = line ? line + " " + word : word;
            if (displayWidth(candidate) <= width) { line = candidate; continue; }
            if (line) lines.push(line);
            let rest = word;
            while (displayWidth(rest) > width) {
              let cut = "", used = 0;
              for (const ch of rest) {
                const cw = charWidth(ch.codePointAt(0));
                if (used + cw > width) break;
                cut += ch; used += cw;
              }
              if (!cut) break;
              lines.push(cut);
              rest = rest.slice(cut.length);
            }
            line = rest;
          }
          if (line) lines.push(line);
          return lines.length ? lines : [""];
        }
        function escapeHTML(s) {
          return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
        }
        function boxTableHTML(tokens) {
          let header = [], rows = [], row = null, inHead = false;
          for (const t of tokens) {
            if (t.type === "thead_open") inHead = true;
            else if (t.type === "thead_close") inHead = false;
            else if (t.type === "tr_open") row = [];
            else if (t.type === "tr_close") {
              if (inHead) header = row || [];
              else if (row) rows.push(row);
              row = null;
            } else if (t.type === "inline" && row) row.push(cellText(t.children));
          }
          const cols = Math.max(header.length, ...rows.map((r) => r.length), 0);
          if (!cols) return "";
          const fit = (r) => Array.from({ length: cols }, (_, i) => r[i] ?? "");
          header = fit(header);
          rows = rows.map(fit);

          let widths = new Array(cols).fill(1);
          for (const cell of [...header, ...rows.flat()]) {
            const i = header.indexOf(cell);
            void i;
          }
          for (let i = 0; i < cols; i++) {
            widths[i] = displayWidth(header[i]);
            for (const r of rows) widths[i] = Math.max(widths[i], displayWidth(r[i]));
          }

          // Shrink wide tables to the panel: borders take 3*cols + 1 characters, the
          // rest is shared between the columns (min 6 each).
          const available = Math.max(20, window.innerWidth - 36) - (3 * cols + 1);
          const natural = widths.reduce((a, b) => a + b, 0);
          if (natural > available) {
            const minW = Math.min(6, Math.floor(available / cols));
            let budget = Math.max(minW * cols, available);
            const scale = budget / natural;
            widths = widths.map((w) => Math.max(minW, Math.floor(w * scale)));
            let total = widths.reduce((a, b) => a + b, 0);
            while (total > budget) {
              const i = widths.indexOf(Math.max(...widths));
              if (widths[i] <= minW) break;
              widths[i]--; total--;
            }
            while (total < budget) {
              const i = widths.indexOf(Math.min(...widths));
              if (i < 0 || widths[i] >= Math.max(...widths) + 6) break;
              widths[i]++; total++;
            }
          }

          const line = (left, mid, right, fill) =>
            '<span class="br">' + left + widths.map((w) => fill.repeat(w + 2)).join(mid) + right + '</span>';

          const bodyRows = (cells) => {
            const wrapped = cells.map((c, i) => wrapCell(c, widths[i]));
            const height = Math.max(...wrapped.map((w) => w.length));
            const out = [];
            for (let li = 0; li < height; li++) {
              let rowText = '<span class="br">│</span>';
              for (let ci = 0; ci < cols; ci++) {
                rowText += " " + escapeHTML(padCell(wrapped[ci][li] ?? "", widths[ci]))
                  + ' <span class="br">│</span>';
              }
              out.push(rowText);
            }
            return out;
          };
          const headerRows = (cells) => {
            const wrapped = cells.map((c, i) => wrapCell(c, widths[i]));
            const height = Math.max(...wrapped.map((w) => w.length));
            const out = [];
            for (let li = 0; li < height; li++) {
              let rowText = "";
              for (let ci = 0; ci < cols; ci++) {
                rowText += '<span class="br">│</span><span class="hd"> '
                  + escapeHTML(padCell(wrapped[ci][li] ?? "", widths[ci])) + " </span>";
              }
              rowText += '<span class="br">│</span>';
              out.push(rowText);
            }
            return out;
          };

          const lines = [line("┌", "┬", "┐", "─")];
          lines.push(...headerRows(header));
          lines.push(line("├", "┼", "┤", "─"));
          rows.forEach((r, idx) => {
            lines.push(...bodyRows(r));
            if (idx < rows.length - 1) lines.push(line("├", "┼", "┤", "─"));
          });
          lines.push(line("└", "┴", "┘", "─"));
          return '<pre class="table-box">' + lines.join("\\n") + "</pre>";
        }
        // Response text separates the reasoning transcript from the answer with
        // `### Thinking` … `### Response`. Style every top-level block before that
        // boundary as a thinking block so reasoning reads grey against the black
        // answer, without wrapping the markdown in HTML (and without changing
        // block margins: `.thinking-block` is `display: contents`).
        function thinkingCut(fullText) {
          if (!fullText || !fullText.startsWith("### Thinking\\n\\n")) return -1;
          const marker = "\\n\\n---\\n\\n### Response";
          const at = fullText.lastIndexOf(marker);
          return at < 0 ? fullText.length : at + 2;
        }
        function lineStarts(text) {
          const starts = [0];
          for (let i = 0; i < text.length; i++) {
            if (text.charCodeAt(i) === 10) starts.push(i + 1);
          }
          return starts;
        }
        function renderMarkdownSlice(text, sliceStart, fullText) {
          const env = {};
          const tokens = md.parse(text || "", env);
          const starts = lineStarts(text);
          const cut = thinkingCut(fullText);
          let out = "";
          let i = 0;
          while (i < tokens.length) {
            let j = i;
            let depth = 0;
            const isTable = boxTables && tokens[i].type === "table_open";
            if (isTable) {
              for (; j < tokens.length; j++) {
                const t = tokens[j];
                if (t.type === "table_open") depth++;
                if (t.type === "table_close") {
                  depth--;
                  if (!depth) { j++; break; }
                }
              }
            } else {
              // A top-level block: container tokens open at +1 and close at -1;
              // leaf blocks (hr, fence, code_block) are one token with nesting 0.
              do {
                const t = tokens[j];
                if (t.nesting === 1) depth++;
                else if (t.nesting === -1) depth--;
                j++;
              } while (j < tokens.length && depth > 0);
            }
            const group = tokens.slice(i, j);
            const html = isTable
              ? boxTableHTML(group)
              : md.renderer.render(group, md.options, env);
            const line = tokens[i].map ? tokens[i].map[0] : -1;
            const inThinking = cut >= 0 && line >= 0 && line < starts.length
              && sliceStart + starts[line] < cut;
            out += inThinking
              ? '<div class="thinking-block">' + html + "</div>"
              : html;
            i = j;
          }
          return out;
        }

        // ---- Incremental streaming renderer ------------------------------
        // Re-rendering the whole document every frame was O(n²) per turn: each
        // ~80 ms frame re-parsed the entire response and rebuilt the whole DOM.
        // Instead, settled blocks — everything up to the last blank-line
        // boundary outside a fenced code block — are rendered once and appended,
        // and only the trailing block the deltas can still mutate is re-rendered
        // per frame. Cost per frame is now bounded by the current block, not the
        // response length.
        //
        // Safety: text that does not *extend* the previous render (tab switch,
        // query switch, a tool line inserted mid-text) falls through to a full
        // re-render, and message_end / agent_settled re-render in full too — so
        // a misjudged boundary self-heals by the end of the turn at the latest.
        // The fence scanner approximates CommonMark (indented code spanning a
        // blank line, fences nested in lists); the worst case is a cosmetically
        // split block, never lost text. Known corner: a reference-style link
        // definition separated from its usage by a blank line renders the usage
        // as literal text, because each slice is rendered on its own.

        let incLastText = null;    // text of the last render call, any path
        let incCommitted = 0;      // chars of incLastText frozen into stable DOM
        let incTailNodes = 0;      // DOM child nodes making up the uncommitted tail
        let incScanPos = 0;        // scanner: end of last complete line consumed
        let incInFence = false;    // scanner: inside a fenced code block?
        let incFenceChar = "";
        let incFenceLen = 0;

        function renderHTML(text, startOffset, fullText) {
          return renderMarkdownSlice(text, startOffset, fullText);
        }

        // Appends rendered HTML as DOM nodes and returns the node count, so the
        // next frame can remove exactly the tail without touching committed
        // blocks.
        function appendHTML(html) {
          const content = document.getElementById('content');
          const tpl = document.createElement('template');
          tpl.innerHTML = html;
          const nodes = Array.from(tpl.content.childNodes);
          for (const node of nodes) content.appendChild(node);
          return nodes.length;
        }

        function removeTailNodes() {
          const content = document.getElementById('content');
          for (let i = 0; i < incTailNodes; i++) {
            const last = content.lastChild;
            if (last) content.removeChild(last);
          }
          incTailNodes = 0;
        }

        // Consumes complete lines from `from` (a trailing partial line waits for
        // the next frame), tracks fenced-code state across frames, and returns
        // the last safe block boundary found — the position just after a blank
        // line outside a fence — or -1. Prefix and tail sliced at such a
        // boundary start and end on block edges, so they render the same blocks
        // the whole document would.
        function scanBlockBoundaries(text, from) {
          let pos = from;
          let boundary = -1;
          while (true) {
            const nl = text.indexOf("\\n", pos);
            if (nl < 0) break;
            const line = text.slice(pos, nl);
            let indent = 0;
            while (indent < line.length && line[indent] === " " && indent < 3) indent++;
            if (incInFence) {
              // Closing fence: same char as the opener, at least as many, and
              // nothing but whitespace after it.
              let j = indent;
              while (j < line.length && line[j] === incFenceChar) j++;
              let k = j;
              while (k < line.length && (line[k] === " " || line.charCodeAt(k) === 9)) k++;
              if (j > indent && j - indent >= incFenceLen && k === line.length) incInFence = false;
            } else {
              const ch = indent < line.length ? line[indent] : "";
              if (ch === "`" || ch === "~") {
                let j = indent;
                while (j < line.length && line[j] === ch) j++;
                if (j - indent >= 3) {
                  // A backtick fence's info string may not contain backticks;
                  // with one, this line is not an opener.
                  let opens = true;
                  if (ch === "`") {
                    for (let k = j; k < line.length; k++) {
                      if (line[k] === "`") { opens = false; break; }
                    }
                  }
                  if (opens) { incInFence = true; incFenceChar = ch; incFenceLen = j - indent; }
                }
              }
            }
            if (!incInFence && line.trim() === "") boundary = nl + 1;
            pos = nl + 1;
          }
          incScanPos = pos;
          return boundary;
        }

        // Full render: exact whole-text semantics, but the DOM is split at the
        // last safe boundary so subsequent streaming frames can go incremental.
        function renderFullMarkdown(text) {
          const content = document.getElementById('content');
          incLastText = text;
          incCommitted = 0;
          incTailNodes = 0;
          incScanPos = 0;
          incInFence = false;
          incFenceChar = "";
          incFenceLen = 0;
          if (!md) { content.textContent = text; return; }
          content.innerHTML = "";
          const boundary = scanBlockBoundaries(text, 0);
          incCommitted = boundary > 0 ? boundary : 0;
          appendHTML(renderHTML(text.slice(0, incCommitted), 0, text));
          incTailNodes = appendHTML(
            renderHTML(text.slice(incCommitted), incCommitted, text)
          );
        }

        function renderIncrementalMarkdown(text) {
          const boundary = scanBlockBoundaries(text, incScanPos);
          let cut = incCommitted;
          if (boundary > cut) cut = boundary;
          if (cut > incCommitted) {
            // New blocks settled: retire the tail and append them as stable.
            removeTailNodes();
            appendHTML(renderHTML(text.slice(incCommitted, cut), incCommitted, text));
            incCommitted = cut;
          } else {
            removeTailNodes();
          }
          incTailNodes = appendHTML(
            renderHTML(text.slice(incCommitted), incCommitted, text)
          );
          incLastText = text;
        }

        window.renderMarkdown = function(text) {
          text = text || '';
          const content = document.getElementById('content');
          const scroller = document.scrollingElement || document.documentElement;
          // Follow the stream only when the reader is already at the bottom;
          // replacing the HTML would otherwise jump back to the top on every
          // delta (and on every tool-line update), which read as broken layout.
          const atBottom = window.innerHeight + window.scrollY >= scroller.scrollHeight - 32;
          const previous = window.scrollY;
          if (text === incLastText) {
            // Redundant call (two events, no delta between): the DOM already
            // shows this text; rebuilding it would only risk scroll jitter.
            window.scrollTo(0, atBottom ? scroller.scrollHeight : previous);
            return;
          }
          if (md && incLastText !== null && text.length > incLastText.length
              && text.startsWith(incLastText)) {
            renderIncrementalMarkdown(text);
          } else {
            renderFullMarkdown(text);
          }
          window.scrollTo(0, atBottom ? scroller.scrollHeight : previous);
        };
        </script>
        </body>
        </html>
        """
    }

    /// The default light document look: white background, black text.
    private static let markdownClassicCSS = """
    :root { color-scheme: light; }
    html, body { margin: 0; padding: 0; background: #ffffff; color: #000000; }
    body { font: 13.5px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
    #content { padding: 16px 18px 20px; }
    h1, h2, h3, h4 { margin: 0.8em 0 0.4em; line-height: 1.25; color: #000000; letter-spacing: -0.01em; }
    h1 { font-size: 1.5em; }
    h2 { font-size: 1.28em; }
    h3 { font-size: 1.12em; }
    p { margin: 0.55em 0; line-height: 1.55; }
    ul, ol { margin: 0.55em 0; padding-left: 1.5em; }
    li { margin: 0.18em 0; line-height: 1.5; }
    table { border-collapse: collapse; width: 100%; margin: 0.7em 0; font-size: 12.5px; }
    th, td { border: 1px solid #e4e4ea; padding: 6px 8px; text-align: left; vertical-align: top; }
    th { background: #f4f4f7; font-weight: 600; }
    code { font-family: ui-monospace, Menlo, monospace; background: #f1f1f5; color: #000000; padding: 1.5px 5px; border-radius: 5px; }
    pre { background: #f4f4f7; color: #000000; padding: 12px 14px; border-radius: 10px; overflow: auto; }
    pre code { background: none; padding: 0; color: inherit; }
    blockquote { margin: 0.7em 0; padding: 0.15em 0.9em; border-left: 3px solid #ddddE6; color: #333333; }
    a { color: #000000; text-decoration: underline; }
    a:hover { text-decoration: underline; }
    hr { border: none; border-top: 1px solid #e8e8ee; margin: 1em 0; }
    .thinking-block { display: contents; color: #6e6e78; }
    #content .thinking-block,
    #content .thinking-block :is(h1, h2, h3, h4, p, li, strong, em, a, code, pre, pre code, blockquote, th, td) { color: #6e6e78; }
    #content .thinking-block li::marker { color: #8a8a94; }
    """

    /// Terminal-style answer: white background, black monospace text, with the pi
    /// TUI's box tables. Kept in one block so the palette is easy to tune.
    private static let markdownTerminalCSS = """
    :root { color-scheme: light; }
    html, body { margin: 0; padding: 0; background: #ffffff; color: #000000; }
    body { font: 12.5px ui-monospace, "SF Mono", Menlo, monospace; }
    #content { padding: 14px 18px 18px; }
    ::selection { background: #dcd4ff; color: #000000; }
    h1, h2, h3, h4 { margin: 0.75em 0 0.3em; line-height: 1.3; font-weight: 600; letter-spacing: 0; color: #000000; }
    h1 { font-size: 1.32em; }
    h2 { font-size: 1.18em; }
    h3 { font-size: 1.06em; }
    h4 { font-size: 1em; }
    h1::before, h2::before { content: "# "; color: #555555; }
    h3::before { content: "## "; color: #555555; }
    p { margin: 0.5em 0; line-height: 1.6; }
    strong { color: #000000; font-weight: 600; }
    em { color: #333333; font-style: italic; }
    a { color: #000000; text-decoration: underline; }
    a:hover { text-decoration: underline; }
    ul, ol { margin: 0.5em 0; padding-left: 1.4em; }
    li { margin: 0.16em 0; line-height: 1.55; }
    ul > li::marker { color: #555555; }
    ol > li::marker { color: #555555; }
    code { font-family: inherit; background: #f1f1f5; color: #000000; padding: 1px 5px; border-radius: 4px; border: 1px solid #e0e0e5; }
    pre { background: #f5f5f7; border: 1px solid #e0e0e5; border-left: 2px solid #b8b8c0; padding: 10px 12px; border-radius: 6px; overflow: auto; color: #000000; }
    pre code { background: none; border: none; color: #000000; padding: 0; }
    pre code.language-console, pre code.language-bash, pre code.language-sh { color: #000000; }
    pre code.language-json { color: #000000; }
    blockquote { margin: 0.6em 0; padding: 0.1em 0.9em; border-left: 2px solid #cfcfd6; color: #333333; }
    hr { border: none; border-top: 1px dashed #cfcfd6; margin: 0.9em 0; }
    pre.table-box { background: transparent; border: none; padding: 0; margin: 0.6em 0; overflow-x: auto; color: #000000; border-radius: 0; }
    pre.table-box .br { color: #555555; }
    pre.table-box .hd { color: #000000; font-weight: 600; }
    table { border-collapse: collapse; width: 100%; margin: 0.6em 0; font-size: 12px; }
    th, td { border-bottom: 1px solid #d8d8de; padding: 5px 8px; text-align: left; vertical-align: top; }
    th { color: #000000; font-weight: 600; border-bottom: 1px solid #b8b8c0; }
    .thinking-block { display: contents; color: #6e6e78; }
    #content .thinking-block,
    #content .thinking-block :is(h1, h2, h3, h4, p, li, strong, em, a, code, pre, pre code, blockquote, th, td) { color: #6e6e78; }
    #content .thinking-block .br,
    #content .thinking-block .hd { color: #8a8a94; }
    #content .thinking-block li::marker { color: #8a8a94; }
    """

    /// Applies the current style to every response view. `didFinish` re-renders each
    /// tab's text, so switching is a reload rather than a re-render in JS.
    private func applyResponseStyle() {
        let html = Self.markdownHTML(style: responseStyle)
        responseWebView.loadHTMLString(html, baseURL: nil)
        for tab in rpcTabs {
            tab.webView.loadHTMLString(html, baseURL: nil)
        }
        for runtime in profileRuntime.values {
            for tab in runtime.tabs {
                tab.webView.loadHTMLString(html, baseURL: nil)
            }
        }
    }

    @objc private func responseStyleSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = ResponseStyle(rawValue: raw) else { return }
        uiStore.set("response_style", to: style.rawValue)
        debugLog("response style=\(style.rawValue)")
        flashStatus(style == .terminal ? "RESPONSE: TERMINAL" : "RESPONSE: CLASSIC", tone: .ok)
        applyResponseStyle()
        updateStatusItem()
    }

    private func renderMarkdown(in webView: WKWebView, text: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed),
              let literal = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("renderMarkdown(\(literal));", completionHandler: nil)
    }

    private func renderMarkdown() {
        if mode == .selfHost {
            guard let tab = activeRpcTab else { return }
            renderTabResponse(tab)
        } else {
            renderMarkdown(in: responseWebView, text: responseText)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let tab = rpcTabs.first(where: { $0.webView === webView }) {
            renderTabResponse(tab)
        } else {
            renderMarkdown(in: webView, text: responseText)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    private func startIPCReader() {
        // Only read stdin when it is a pipe (the pi extension); do not steal
        // keyboard input when launched manually from a terminal.
        guard isatty(FileHandle.standardInput.fileDescriptor) == 0 else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data()
            while true {
                let chunk = FileHandle.standardInput.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)

                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[..<newline]
                    buffer.removeSubrange(0...newline)

                    guard !line.isEmpty,
                          let object = try? JSONSerialization.jsonObject(with: Data(line)),
                          let event = object as? [String: Any] else { continue }

                    DispatchQueue.main.async {
                        self?.handleIPCEvent(event)
                    }
                }
            }
        }
    }

    private func handleIPCEvent(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }

        switch type {
        case "status":
            let value = (event["value"] as? String)?.lowercased() ?? ""
            let next: KeyTapeView.AgentStatus
            if value == "processing" {
                next = .processing
            } else if value == "done" {
                next = .done
            } else {
                next = .idle
            }
            if keyTape.agentStatus != next {
                keyTape.agentStatus = next
                keyTape.needsDisplay = true
                updateStatusItem()
                // Extension modes report completion through IPC, not RPC.
                if next == .done, mode != .selfHost {
                    notifyTurnFinished(profile: nil, tab: nil)
                }
            }

        case "response":
            let text = (event["text"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isNewAnswer = text != latestResponseText
            latestResponseText = text
            if selectedQueryID == nil {
                responseText = text
                if text.isEmpty {
                    responseExpanded = false
                    responseUserCollapsed = false
                } else {
                    // Show the latest answer by default. A manual collapse is
                    // kept for the answer the user collapsed, but a fresh
                    // answer re-opens the panel.
                    if isNewAnswer { responseUserCollapsed = false }
                    responseExpanded = !responseUserCollapsed
                }
            }
            updateResponseButton()
            layoutViews()
            renderMarkdown()

        case "queries":
            let items = event["items"] as? [[String: Any]] ?? []
            sessionQueries = items.compactMap { item in
                guard let id = item["id"] as? String,
                      let prompt = item["prompt"] as? String else { return nil }
                return SessionQuery(
                    id: id,
                    prompt: prompt,
                    answer: item["answer"] as? String ?? ""
                )
            }
            rebuildQueryMenu()
            applyQuerySelection(expand: false)

        case "thinking":
            eventThinkingLevel = event["level"] as? String
            eventThinkingLevels = (event["levels"] as? [String]) ?? []
            rebuildThinkingMenu()

        case "usage":
            eventContextTokens = intValue(event["contextTokens"])
            eventContextWindow = intValue(event["contextWindow"])
            eventTokensPerSecond = doubleValue(event["tokensPerSecond"])
            eventEstimatedTokensPerSecond = doubleValue(event["estimatedTokensPerSecond"])
            if let cwd = event["cwd"] as? String { eventCWD = cwd }
            if let model = event["model"] as? String { eventModel = model }

        case "compact":
            // tty mode cannot run compaction: the terminal did it. The event carries the
            // pre-compaction count only, so the meter waits for the next usage event.
            let before = intValue(event["tokensBefore"])
            if let before {
                flashStatus(compactionMessage(before: before, after: nil), tone: .ok)
            }
            updateFooter()

        default:
            break
        }

        updateFooter()
    }

    // MARK: Footer numbers

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        return nil
    }

    private func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        return nil
    }

    /// Context estimate and live token rate from a provider usage record.
    /// `totalTokens` is the same estimate pi uses for the context footer.
    /// Rough chars-per-token for the streamed estimate: good enough to move the
    /// footer, not good enough to bill for. Providers report usage only in the
    /// final chunk, so during a turn this is the only number that can move.
    private static let charsPerToken = 4.0

    /// Records the first thinking and the first answer token of a turn, each once,
    /// measured from the moment the prompt was written to pi — so queueing and the
    /// provider's prefill are included, which is what the wait feels like.
    private func noteFirstToken(kind: RpcStreamToken, tab: RpcTab, isActive: Bool) {
        guard let sent = tab.promptSentAt else { return }
        let now = Date()
        var measured = false
        switch kind {
        case .thinking:
            if tab.firstThinkingAt == nil {
                tab.firstThinkingAt = now
                tab.timeToFirstThinking = now.timeIntervalSince(sent)
                measured = true
            }
        case .text:
            if tab.firstTextAt == nil {
                tab.firstTextAt = now
                tab.timeToFirstText = now.timeIntervalSince(sent)
                measured = true
            }
        }
        guard measured else { return }
        debugLog(
            "rpc first \(kind == .thinking ? "thinking" : "text") token tab=\(tabTitle(tab)) ttft="
                + String(format: "%.2fs", now.timeIntervalSince(sent))
        )
        refreshStatusClock()
        if isActive {
            updateFooter()
            updateSendButton()
        }
    }

    /// `⏳3s` while the first output is still on its way, then the measurement with a
    /// glyph that says *which* one it is: `🧠1.2s` for the first reasoning token (shown
    /// while the 💡 thinking panel is open) and `⚡3.6s` for the first answer token
    /// (shown with it closed). Empty when idle.
    static func firstTokenLabel(for tab: RpcTab) -> String {
        if tab.showThinking, let seconds = tab.timeToFirstThinking {
            return String(format: "🧠%.1fs", seconds)
        }
        if let seconds = tab.timeToFirstText {
            return String(format: "⚡%.1fs", seconds)
        }
        guard tab.status == .processing, let sent = tab.promptSentAt else { return "" }
        return String(format: "⏳%.0fs", Date().timeIntervalSince(sent))
    }

    /// Both measurements, for tooltips: `first thought 1.2s · first answer token 3.6s`.
    static func firstTokenDetail(for tab: RpcTab) -> String {
        var parts: [String] = []
        if let thought = tab.timeToFirstThinking {
            parts.append(String(format: "first thought %.1fs", thought))
        }
        if let answer = tab.timeToFirstText {
            parts.append(String(format: "first answer token %.1fs", answer))
        }
        return parts.joined(separator: " · ")
    }

    private func noteStreamDelta(_ delta: String, tab: RpcTab, isActive: Bool) {
        guard tab.responseStartedAt != nil else { return }
        tab.streamedChars += delta.count
        guard let started = tab.responseStartedAt else { return }
        let elapsed = Date().timeIntervalSince(started)
        guard elapsed > 0.2 else { return }
        let rate = Double(tab.streamedChars) / Self.charsPerToken / elapsed
        // Only accept a move that changes the displayed digits, so a streamed
        // turn does not repaint the footer on every delta.
        guard String(format: "%.1f", rate)
            != String(format: "%.1f", tab.estimatedTokensPerSecond ?? -1) else { return }
        tab.estimatedTokensPerSecond = rate
        if isActive { updateFooter() }
    }

    private func applyUsage(_ usage: [String: Any], tab: RpcTab, isActive: Bool) {
        let input = intValue(usage["input"]) ?? 0
        let output = intValue(usage["output"]) ?? 0
        let cacheRead = intValue(usage["cacheRead"]) ?? 0
        let cacheWrite = intValue(usage["cacheWrite"]) ?? 0
        let total = intValue(usage["totalTokens"]) ?? (input + output + cacheRead + cacheWrite)
        if total > 0 { tab.contextTokens = total }
        if output > 0, let started = tab.responseStartedAt {
            let elapsed = Date().timeIntervalSince(started)
            if elapsed > 0.2 { tab.tokensPerSecond = Double(output) / elapsed }
        }
        if isActive { updateFooter() }
    }

    /// Per-tab numbers in RPC modes, controller-wide numbers in the tty modes.
    private func updateFooter() {
        let tab = activeRpcTab
        let tokens = tab?.contextTokens ?? eventContextTokens
        let window = tab?.contextWindow ?? eventContextWindow
        let streaming = tab?.status == .processing || keyTape.agentStatus == .processing
        // While a turn is running the provider's usage is usually still zero, so
        // the live number is the streamed estimate; the reported usage takes over
        // once the turn settles.
        let estimated = streaming
            ? (tab?.estimatedTokensPerSecond ?? eventEstimatedTokensPerSecond)
            : nil
        let rate = estimated ?? tab?.tokensPerSecond ?? eventTokensPerSecond
        let compactedFrom = tab?.compactedBefore
        let compactedTo = tab?.compactedAfter
        let firstToken = tab.map(Self.firstTokenLabel(for:)) ?? ""
        let waiting = tab.map { Self.firstTokenLabel(for: $0).hasPrefix("⏳") } ?? false

        // Compact view hides the header row, so the folder, model and reasoning
        // level move down here — replaced by the status pill's message whenever
        // it has something to say (errors, busy notices, command feedback).
        let compact = isCompactView && !isMinimized
        var infoParts: [String] = []
        if compact {
            if let folder = compactFolderText() { infoParts.append(folder) }
            if let model = compactModelText() { infoParts.append(model) }
            if let thinking = compactThinkingText() { infoParts.append(thinking) }
        }
        let statusText = statusLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let notice = compact && !statusText.isEmpty && statusText != "READY" ? statusText : nil
        let noticeColor = statusLabel.textColor ?? Theme.textSecondary

        // Channel event stream state, IM profiles only: `Lark 2/2 · 27 ev`, with a
        // Start/Stop pill drawn next to it in the footer.
        var imText: String?
        var imRunning = false
        var imPaused = false
        if let preview = previewImStatus {
            imText = preview.text
            imRunning = preview.running
        } else if activeProfileIsIm {
            imPaused = imStreamPaused.contains(activeProfileName)
            if let streamer = imStreamers[activeProfileName] {
                imRunning = streamer.isRunning
                let running = streamer.runningCount
                let total = streamer.totalCount
                if imPaused {
                    imText = "Lark paused"
                } else if imRunning {
                    imText = "Lark \(running)/\(total) · \(streamer.eventCount) ev"
                } else {
                    imText = "Lark stopped"
                }
            } else {
                imText = imPaused ? "Lark paused" : "Lark not started"
            }
        }

        var signatureParts: [String] = [
            imText ?? "-",
            imRunning ? "run" : "idle",
            firstToken,
            tokens.map { String($0) } ?? "-",
            window.map { String($0) } ?? "-",
            rate.map { String(format: "%.1f", $0) } ?? "-",
            streaming ? "live" : "idle",
            estimated != nil ? "approx" : "exact",
            compactedFrom.map { String($0) } ?? "-",
            compactedTo.map { String($0) } ?? "-",
        ]
        signatureParts.append(compact ? "compact" : "full")
        signatureParts.append(infoParts.joined(separator: "·"))
        signatureParts.append(notice ?? "-")
        let signature = signatureParts.joined(separator: "|")
        guard signature != footerSignature else { return }
        footerSignature = signature

        footerView.contextTokens = tokens
        footerView.contextWindow = window
        footerView.tokensPerSecond = rate
        footerView.isStreaming = streaming
        footerView.rateIsEstimated = estimated != nil
        footerView.compactedFrom = compactedFrom
        footerView.compactedTo = compactedTo
        footerView.firstTokenText = firstToken.isEmpty ? nil : firstToken
        footerView.firstTokenIsWaiting = waiting
        footerView.imStreamText = imText
        footerView.imStreamRunning = imRunning
        footerView.imStreamPaused = imPaused
        footerView.infoParts = infoParts
        footerView.noticeText = notice
        if notice != nil { footerView.noticeColor = noticeColor }

        var tip = "Context usage, first-token time and output token rate"
        if let tokens, let window, window > 0 {
            tip += " — \(tokens) of \(window) tokens (\(Int((Double(tokens) / Double(window)) * 100))%)"
        }
        if let compactedFrom, let compactedTo, compactedFrom > compactedTo {
            tip += " · last compaction \(compactedFrom) → \(compactedTo) tokens"
        }
        if let tab {
            let detail = Self.firstTokenDetail(for: tab)
            if !detail.isEmpty {
                let shown = tab.showThinking ? "🧠" : "⚡"
                tip += " · \(shown) shows the \(tab.showThinking ? "thought" : "answer token")"
                    + " · \(detail) after the prompt"
            } else if waiting, let sent = tab.promptSentAt {
                tip += String(
                    format: " · waiting %.0fs for the %@",
                    Date().timeIntervalSince(sent),
                    tab.showThinking ? "first thought" : "first answer token"
                )
            }
        }
        if let rate {
            tip += " · \(String(format: "%.1f", rate)) tokens/s"
            tip += estimated != nil ? " (estimated from streamed characters)" : " reported by the provider"
        }
        if let imText {
            tip += "\n\(imText)"
            if let streamer = imStreamers[activeProfileName] {
                tip += " — \(streamer.statusLine)"
            }
            tip += imRunning
                ? "\nClick Stop to pause the Lark event stream"
                : "\nClick Start to resume the Lark event stream"
        }
        footerView.toolTip = tip
        footerView.needsDisplay = true
    }

    private func compactFolderText() -> String? {
        if mode == .selfHost {
            guard let tab = activeRpcTab, let directory = tab.directory else { return nil }
            if let remote = tab.remoteHost {
                return "☁ \(remote.display):\(directory.lastPathComponent)"
            }
            return "📁 \(directory.lastPathComponent)"
        }
        guard let cwd = eventCWD, !cwd.isEmpty else { return nil }
        return "📁 \((cwd as NSString).lastPathComponent)"
    }

    private func compactModelText() -> String? {
        if mode == .selfHost {
            guard let model = activeRpcTab?.currentModel else { return nil }
            return modelDisplayName(model)
        }
        guard let model = eventModel, !model.isEmpty else { return nil }
        return model
    }

    private func compactThinkingText() -> String? {
        let level = isSelfMode ? activeRpcTab?.thinkingLevel : eventThinkingLevel
        guard let level, !level.isEmpty else { return nil }
        return level
    }

    private func updateResponseButton() {
        // In self mode keep the Response row available even before the first
        // answer so the thinking toggle can be armed ahead of a turn.
        let visible = !isMinimized && !isCompact && (isSelfMode || !responseText.isEmpty)
        responseButton.isHidden = !visible
        // Keep the caption short: the button has a fixed 118 pt frame in the response
        // row, and the running tool already shows in the status pill and the panel.
        responseButton.title = responseExpanded ? "▾  Response" : "▸  Response"
        responseDivider.isHidden = !visible
        responseCopyButton.isHidden = !visible
        responseDownloadButton.isHidden = !visible
        responseExpandButton.isHidden = !visible
        thinkingButton.isHidden = !visible || mode != .selfHost
        responseCopyButton.isEnabled = visible && !responseText.isEmpty
        responseDownloadButton.isEnabled = visible && !responseText.isEmpty
        responseExpandButton.isEnabled = visible
        applyThinkingButtonState()
    }

    private func applyThinkingButtonState() {
        let on = mode == .selfHost && activeRpcTab?.showThinking == true
        thinkingButton.setSymbol(
            on ? "lightbulb.fill" : "lightbulb",
            size: 14,
            tint: on ? Theme.accent : Theme.textTertiary
        )
        thinkingButton.baseFill = on ? Theme.accentSoft : .clear
        thinkingButton.toolTip = on
            ? "Hide thinking (reasoning)"
            : "Show thinking (reasoning)"
        thinkingButton.setAccessibilityLabel(on ? "Hide thinking" : "Show thinking")
        thinkingButton.needsDisplay = true
    }

    @objc private func toggleThinking() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        tab.showThinking.toggle()
        // The clock's meaning depends on the view, so it has to be recomputed.
        updateFooter()
        refreshStatusClock()
        if tab.showThinking {
            // A deliberate toggle should reveal the panel even if the user
            // collapsed it earlier.
            responseUserCollapsed = false
            tab.responseUserCollapsed = false
            ensureThinkingPanelOpen(tab)
        }
        applyThinkingButtonState()
        updateResponseButton()
        renderMarkdown()
        layoutViews()
        focusOverlay()
    }

    /// Opens the response panel when thinking starts streaming, unless the
    /// user explicitly collapsed it.
    private func ensureThinkingPanelOpen(_ tab: RpcTab) {
        guard !responseExpanded, !responseUserCollapsed else { return }
        responseExpanded = true
        responseUserCollapsed = false
        tab.responseExpanded = true
        tab.responseUserCollapsed = false
        updateResponseButton()
        layoutViews()
    }

    /// Refreshes the elapsed time of a running tool while no deltas arrive. One
    /// timer for the whole controller; it stops itself when nothing is running.
    private var toolTicker: Timer?

    private func startToolTicker() { startActivityTicker() }

    /// One second-granularity timer for everything that changes without an event: a
    /// tool's elapsed time in the pill and the menu bar's first-token clock. It stops
    /// itself when nothing is running.
    private func startActivityTicker() {
        guard toolTicker == nil else { return }
        toolTicker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let tabs = self.rpcTabs
                + self.profileRuntime.values.flatMap { $0.tabs }
            let busy = tabs.contains { $0.activeTool != nil || $0.status == .processing }
            if !busy {
                self.toolTicker?.invalidate()
                self.toolTicker = nil
                self.refreshStatusClock()
                return
            }
            self.refreshStatusClock()
            self.updateFooter()
            // Only the pill: re-rendering the panel every second would reset its
            // scroll position and any selection the user is making.
            if self.activeRpcTab?.activeTool != nil,
               self.statusLabel.stringValue.hasPrefix("RUNNING ") {
                self.showIdleStatus()
            }
        }
    }

    private var liveRenderScheduled = false

    /// Coalesces the high-frequency thinking/text deltas into ~12 fps renders.
    private func scheduleLiveResponseRender() {
        guard !liveRenderScheduled else { return }
        liveRenderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.liveRenderScheduled = false
            self.renderMarkdown()
        }
    }

    /// Composes thinking + answer. While a turn is running it uses the live
    /// streaming fields, so the panel updates as reasoning arrives.
    private func displayText(for tab: RpcTab) -> String {
        let processing = tab.status == .processing
        let thinking: String
        if processing {
            thinking = tab.streamingThinking.isEmpty
                ? tab.thinkingText
                : tab.streamingThinking
        } else {
            thinking = thinkingText(for: tab)
        }
        let answer = processing
            ? (tab.streamingText.isEmpty ? tab.responseText : tab.streamingText)
            : (tab.responseText.isEmpty ? tab.latestAnswerText : tab.responseText)

        // The transcript keeps every reasoning block and tool call of the turn in
        // order, like the TUI; the plain thinking string is the fallback for history.
        let transcript = Self.transcriptText(tab.turnSegments)
        let body = transcript.isEmpty ? thinking : transcript
        return Self.responseDisplayText(
            thinking: body,
            answer: answer,
            processing: processing,
            showThinking: tab.showThinking,
            toolLine: processing && tab.turnSegments.isEmpty
                ? tab.activeTool.map(Self.toolLine(for:))
                : nil
        )
    }

    /// Appends streamed reasoning to the transcript: into the open thinking segment,
    /// or a new one after a tool call.
    private func appendThinking(_ delta: String, tab: RpcTab) {
        guard !delta.isEmpty else { return }
        if case .thinking(let text)? = tab.turnSegments.last {
            tab.turnSegments[tab.turnSegments.count - 1] = .thinking(text + delta)
        } else {
            tab.turnSegments.append(.thinking(delta))
        }
    }

    /// Replaces the open thinking segment with the final text of one assistant
    /// message (a turn can have several, one per model call).
    private func setThinking(_ text: String, tab: RpcTab) {
        if case .thinking? = tab.turnSegments.last {
            tab.turnSegments[tab.turnSegments.count - 1] = .thinking(text)
        } else if !text.isEmpty {
            tab.turnSegments.append(.thinking(text))
        }
    }

    private func updateTool(callID: String, output: String, tab: RpcTab, isActive: Bool) {
        guard !callID.isEmpty,
              let index = tab.turnSegments.lastIndex(where: {
                  if case .tool(let tool) = $0 { return tool.callID == callID }
                  return false
              }),
              case .tool(var tool) = tab.turnSegments[index] else { return }
        tool.output = output
        tab.turnSegments[index] = .tool(tool)
        if isActive, tab.showThinking {
            scheduleLiveResponseRender()
        }
    }

    /// Points `activeTool` at the newest tool segment still running, or clears it when
    /// every tool call has ended. Parallel tool calls mean several can be open at once.
    private func refreshActiveTool(_ tab: RpcTab) {
        let open: TurnTool? = tab.turnSegments.reversed().lazy.compactMap { segment in
            if case .tool(let tool) = segment, tool.duration == nil { return tool }
            return nil
        }.first
        guard let open else {
            tab.activeTool = nil
            return
        }
        tab.activeTool = ToolActivity(
            callID: open.callID,
            name: open.name,
            summary: open.summary,
            startedAt: open.startedAt
        )
    }

    private func finishTool(
        callID: String,
        output: String,
        isError: Bool,
        tab: RpcTab,
        isActive: Bool
    ) {
        let match: (TurnSegment) -> Bool = { segment in
            guard case .tool(let tool) = segment else { return false }
            return callID.isEmpty || tool.callID == callID
        }
        guard let index = tab.turnSegments.lastIndex(where: match),
              case .tool(var tool) = tab.turnSegments[index] else { return }
        if !output.isEmpty { tool.output = output }
        tool.isError = isError
        // Measured from the segment's own start: the end event may arrive for a call
        // that is not the one the pill was showing, so the active tool's start is wrong.
        tool.duration = Date().timeIntervalSince(tool.startedAt)
        tab.turnSegments[index] = .tool(tool)
        if isActive, tab.showThinking {
            scheduleLiveResponseRender()
        }
    }

    /// The transcript as panel markdown: reasoning paragraphs and tool blocks in the
    /// order they happened.
    static func transcriptText(_ segments: [TurnSegment]) -> String {
        var blocks: [String] = []
        for segment in segments {
            switch segment {
            case .thinking(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { blocks.append(trimmed) }
            case .tool(let tool):
                blocks.append(tool.rendered())
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    /// `⚙ bash · ls -la /tmp` for the panel. The elapsed time is deliberately not
    /// part of it: the panel is markdown that would have to be re-rendered every
    /// second to tick, which resets its scroll position and text selection. The pill
    /// carries the live seconds instead.
    static func toolLine(for tool: ToolActivity) -> String {
        let args = tool.summary.isEmpty ? "" : " · \(tool.summary)"
        return "⚙ \(tool.name)\(args)"
    }

    /// The response panel's text. A Thinking section only exists when there is
    /// reasoning to show: a section with a "Waiting for reasoning…" placeholder used
    /// to stay on screen for the whole turn with models that never stream reasoning
    /// (many llama.cpp setups, or a model that decides not to think), which read as
    /// a stuck request even while the answer was arriving below it.
    static func responseDisplayText(
        thinking: String,
        answer: String,
        processing: Bool,
        showThinking: Bool,
        toolLine: String? = nil
    ) -> String {
        guard showThinking else { return answer }

        var sections: [String] = []
        if let toolLine, !toolLine.isEmpty {
            // What pi is doing right now, above the reasoning it produced before the
            // call. A running tool is why the turn looks idle.
            var body = "_" + toolLine + "_"
            if !thinking.isEmpty { body += "\n\n" + thinking }
            sections.append("### Thinking\n\n" + body)
        } else if !thinking.isEmpty {
            sections.append("### Thinking\n\n" + thinking)
        }
        if !answer.isEmpty {
            sections.append("### Response\n\n" + answer)
        } else if processing {
            let waiting: String
            if toolLine != nil || thinking.contains(" · running**") {
                waiting = "_Waiting for the tool…_"
            } else if thinking.isEmpty {
                waiting = "_Waiting for the model…_"
            } else {
                waiting = "_Generating…_"
            }
            sections.append("### Response\n\n" + waiting)
        }
        return sections.joined(separator: "\n\n---\n\n")
    }

    /// Thinking for the current/latest turn, or the selected historical one.
    private func thinkingText(for tab: RpcTab) -> String {
        if let id = tab.selectedQueryID,
           let query = tab.queries.first(where: { $0.id == id }) {
            if id == tab.queries.last?.id, !tab.thinkingText.isEmpty {
                return tab.thinkingText
            }
            return query.thinking
        }
        if !tab.thinkingText.isEmpty { return tab.thinkingText }
        return tab.queries.last?.thinking ?? ""
    }

    private func renderTabResponse(_ tab: RpcTab) {
        renderMarkdown(in: tab.webView, text: displayText(for: tab))
    }

    private func updateMinimizeButton() {
        let symbol = isMinimized ? "chevron.up" : "chevron.down"
        let description = isMinimized ? "Restore overlay" : "Minimize overlay"
        minimizeButton.setSymbol(symbol, size: 14, tint: Theme.textSecondary)
        if minimizeButton.image == nil {
            minimizeButton.title = isMinimized ? "▴" : "▾"
        } else {
            minimizeButton.title = ""
        }
        minimizeButton.toolTip = isMinimized
            ? "Restore the overlay (Cmd+M)"
            : "Minimize to the tab strip (Cmd+M)"
        minimizeButton.setAccessibilityLabel(description)
    }

    // MARK: - Attachments and response actions

    /// The pill is Send while idle and Cancel while a turn is running. Cancel
    /// sends `abort` to the RPC session (or Escape to a TTY backend).
    /// The visible response WebView when WebKit (or one of its subviews) owns
    /// the first responder. Used to scope copy shortcuts to the response area.
    private func responseWebViewIfFocused() -> WKWebView? {
        let webView: WKWebView?
        if mode == .selfHost {
            guard let tab = activeRpcTab,
                  tab.responseExpanded,
                  !tab.webView.isHidden else { return nil }
            webView = tab.webView
        } else {
            guard responseExpanded, !responseWebView.isHidden else { return nil }
            webView = responseWebView
        }
        guard let webView else { return nil }
        var responder: NSResponder? = window.firstResponder
        while let current = responder {
            if current === webView { return webView }
            if let view = current as? NSView, view.isDescendant(of: webView) {
                return webView
            }
            responder = current.nextResponder
        }
        return nil
    }

    /// Copies the WebView selection, or the whole response when nothing is
    /// selected. This makes Ctrl+C and Cmd+C work after clicking into the
    /// rendered answer.
    private func copySelectionFromResponse(_ webView: WKWebView) {
        let script = "(window.getSelection && String(window.getSelection())) || ''"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            let selection = (result as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            debugLog("response copy selection chars=\(selection.count)")
            if selection.isEmpty {
                self.copyResponse()
            } else {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(selection, forType: .string)
                self.flashStatus("COPIED", tone: .ok)
            }
        }
    }

    /// Handles `/name` and `/name <value>` without sending it to the TUI-only
    /// built-in command. With no argument, asks for a name.
    private func handleSessionNameCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/name" || trimmed.hasPrefix("/name ") else { return false }

        let name = String(trimmed.dropFirst("/name".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        keyTape.setText("")
        rawText = ""
        tape.removeAll()
        if name.isEmpty {
            promptForSessionName()
        } else {
            applySessionName(name)
        }
        return true
    }

    private func promptForSessionName() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        if isMinimized { toggleMinimize() }

        let alert = NSAlert()
        alert.messageText = "Name this session"
        alert.informativeText = "The name appears in the Sessions list."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = tab.sessionName ?? ""
        field.placeholderString = "Session name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else {
                self?.focusOverlay()
                return
            }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                self.focusOverlay()
                return
            }
            self.applySessionName(name)
        }
    }

    private func handleReloadCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/reload" else { return false }
        keyTape.setText("")
        rawText = ""
        tape.removeAll()
        reloadActivePiProcess()
        return true
    }

    // MARK: - Compaction (/compact)

    /// `/compact` in self mode. In tty mode the line is typed into the terminal and
    /// pi's TUI handles it, so only the mirror path exists there.
    private func handleCompactCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/compact" || trimmed.hasPrefix("/compact ") else { return false }

        let instructions = String(trimmed.dropFirst("/compact".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        keyTape.setText("")
        rawText = ""
        tape.removeAll()
        compactActiveSession(instructions: instructions.isEmpty ? nil : instructions)
        return true
    }

    private func compactActiveSession(instructions: String?) {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let session = tab.session, session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        guard !tab.isCompacting else {
            flashStatus("ALREADY COMPACTING", tone: .warn)
            return
        }
        // pi aborts the current turn before summarising, so a run in flight is dropped;
        // that is worth seeing in the log rather than silently cancelling.
        if tab.status == .processing {
            debugLog("compact aborts the running turn tab=\(tabTitle(tab))")
        }
        // Compaction makes its own model call, so the status reads as work in
        // progress for the whole summary, not as a 1.4s flash.
        tab.isCompacting = true
        showIdleStatus()
        updateSendButton()
        debugLog(
            "compact request tab=\(tabTitle(tab)) "
                + "instructions=\(instructions ?? "-")"
        )
        session.requestCompact(customInstructions: instructions)
    }

    private func compactionMessage(before: Int?, after: Int?, reason: String? = nil) -> String {
        // Auto compaction is worth naming: the user did not ask for it.
        let label = (reason == "threshold" || reason == "overflow") ? "AUTO COMPACTED" : "COMPACTED"
        if let before, let after {
            return "\(label) \(FooterView.tokenCount(before)) → \(FooterView.tokenCount(after))"
        }
        if let before { return "\(label) \(FooterView.tokenCount(before))" }
        return label
    }

    // MARK: - Compact view commands (/session, /model, /parallel, /new)

    private func clearPromptInput() {
        keyTape.setText("")
        rawText = ""
        tape.removeAll()
    }

    /// `/session` (also accepted as `/sessions`) with no argument opens the inline
    /// session picker; `/session <n|name>` switches directly without it.
    private func handleSessionCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix: String
        if trimmed == "/session" || trimmed == "/sessions" {
            prefix = trimmed
        } else if trimmed.hasPrefix("/session ") {
            prefix = "/session"
        } else if trimmed.hasPrefix("/sessions ") {
            prefix = "/sessions"
        } else {
            return false
        }
        clearPromptInput()
        let args = String(trimmed.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sessionInfos.isEmpty else {
            if args.isEmpty {
                refreshSessionRow()
                flashStatus("LOADING SESSIONS — TRY AGAIN", tone: .warn)
            } else {
                flashStatus("NO SESSIONS YET", tone: .warn)
            }
            return true
        }

        if args.isEmpty {
            presentSessionChooser()
            return true
        }

        let current = activeRpcTab?.sessionFile
        var chosen: PiSessionInfo?
        if let number = Int(args), (1...sessionInfos.count).contains(number) {
            chosen = sessionInfos[number - 1]
        } else {
            let query = args.lowercased()
            chosen = sessionInfos.first { info in
                info.displayLabel.lowercased().contains(query)
                    || ((info.path as NSString).lastPathComponent.lowercased().contains(query))
            }
        }
        guard let info = chosen else {
            flashStatus("NO SESSION MATCH", tone: .bad)
            return true
        }
        guard info.path != current else {
            flashStatus("ALREADY ON THAT SESSION", tone: .warn)
            return true
        }
        if switchToSavedSession(path: info.path) {
            flashStatus("SESSION \(String(info.displayLabel.prefix(36)))", tone: .ok)
        }
        return true
    }

    /// Presents the inline session picker used by `/session` with no arguments.
    private func presentSessionChooser() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        guard !sessionInfos.isEmpty else {
            refreshSessionRow()
            flashStatus("LOADING SESSIONS — TRY AGAIN", tone: .warn)
            return
        }
        if isMinimized { toggleMinimize() }
        var actions: [String: InlinePickerAction] = [:]
        let rows = sessionInfos.map { info in
            let id = "session:" + info.path
            actions[id] = .session(info)
            return InlinePickerRow(
                id: id,
                title: info.displayLabel,
                subtitle: info.path,
                trailing: info.timestampLabel,
                isCurrent: info.path == tab.sessionFile,
                monospacedTitle: false
            )
        }
        showInlinePicker(rows: rows, actions: actions)
    }

    /// Presents the inline model picker used by `/model` with no arguments.
    private func presentModelChooser() {
        guard mode == .selfHost, let tab = activeRpcTab else { return }
        let models = tab.models ?? []
        guard !models.isEmpty else {
            tab.session?.requestModels()
            flashStatus("LOADING MODELS — TRY AGAIN", tone: .warn)
            return
        }
        if isMinimized { toggleMinimize() }
        var actions: [String: InlinePickerAction] = [:]
        let rows = models.compactMap { model -> InlinePickerRow? in
            guard let provider = model["provider"] as? String,
                  let modelId = model["id"] as? String else { return nil }
            let id = "model:\(provider)/\(modelId)"
            actions[id] = .model(provider: provider, modelId: modelId)
            let context: String
            if let window = intValue(model["contextWindow"]), window > 0 {
                context = FooterView.tokenCount(window)
            } else {
                context = ""
            }
            return InlinePickerRow(
                id: id,
                title: "\(provider)/\(modelId)",
                subtitle: modelFriendlyName(model) ?? "",
                trailing: context,
                isCurrent: isSameModel(model, tab.currentModel),
                monospacedTitle: true
            )
        }
        guard !rows.isEmpty else {
            flashStatus("NO MODEL MATCH", tone: .bad)
            return
        }
        showInlinePicker(rows: rows, actions: actions)
    }

    /// `/model [name|thinking [level]]`: opens the inline model picker with no
    /// argument, or switches the active tab's model / reasoning level with one.
    private func handleModelCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/model" || trimmed.hasPrefix("/model ") else { return false }
        clearPromptInput()
        let args = String(trimmed.dropFirst("/model".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tab = activeRpcTab, let session = tab.session, session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return true
        }

        let lower = args.lowercased()
        if lower == "thinking" || lower.hasPrefix("thinking ") {
            let level = String(args.dropFirst("thinking".count))
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if level.isEmpty {
                cycleThinkingLevel()
            } else {
                setThinkingLevel(level)
            }
            return true
        }

        let models = tab.models ?? []
        guard !models.isEmpty else {
            session.requestModels()
            flashStatus("LOADING MODELS — TRY AGAIN", tone: .warn)
            return true
        }

        let chosen: [String: Any]?
        if args.isEmpty {
            presentModelChooser()
            return true
        } else {
            let query = args.lowercased()
            let exact = models.first { model in
                let provider = model["provider"] as? String ?? ""
                let id = model["id"] as? String ?? ""
                return "\(provider)/\(id)".lowercased() == query
                    || modelFriendlyName(model)?.lowercased() == query
            }
            chosen = exact ?? models.first { model in
                let provider = (model["provider"] as? String ?? "").lowercased()
                let id = (model["id"] as? String ?? "").lowercased()
                let friendly = (modelFriendlyName(model) ?? "").lowercased()
                return "\(provider)/\(id)".contains(query)
                    || friendly.contains(query)
                    || provider.contains(query)
            }
        }
        guard let model = chosen,
              let provider = model["provider"] as? String,
              let modelId = model["id"] as? String else {
            flashStatus("NO MODEL MATCH", tone: .bad)
            return true
        }
        switchModel(provider: provider, modelId: modelId)
        return true
    }

    /// `/refresh-models`: the keyboard path for the **↻** button and the ⚙ model
    /// menu, so compact view can refresh the catalogue without the header row.
    /// It runs the same restart-and-re-ask as `refreshModels()`. pi reads provider
    /// catalogues when its RPC child starts, so this is a restart, not a re-read;
    /// tty mode has no child to restart and refuses.
    private func handleRefreshModelsCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed == "/refresh-models" || trimmed == "/refreshmodels" else { return false }
        clearPromptInput()
        guard mode == .selfHost else {
            flashStatus("MODEL REFRESH NEEDS SELF MODE", tone: .warn)
            return true
        }
        refreshModels()
        return true
    }

    /// `/thinking [level]`: same reasoning path as `/model thinking [level]`.
    private func handleThinkingCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/thinking" || trimmed.hasPrefix("/thinking ") else { return false }
        clearPromptInput()
        let level = String(trimmed.dropFirst("/thinking".count))
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if level.isEmpty {
            cycleThinkingLevel()
        } else {
            setThinkingLevel(level)
        }
        return true
    }

    private func cycleThinkingLevel() {
        let levels = activeRpcTab?.thinkingLevels ?? []
        guard !levels.isEmpty else {
            flashStatus("NO REASONING LEVELS", tone: .bad)
            return
        }
        let index = levels.firstIndex(of: activeRpcTab?.thinkingLevel ?? "") ?? -1
        setThinkingLevel(levels[(index + 1) % levels.count])
    }

    /// `/parallel`: toggles per-tab parallel sessions (tty has no overlay-owned
    /// sessions to split, so it only reports that).
    private func handleParallelCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/parallel" else { return false }
        clearPromptInput()
        guard mode == .selfHost else {
            flashStatus("PARALLEL SESSIONS NEED SELF MODE", tone: .warn)
            return true
        }
        toggleParallelSessions()
        return true
    }

    /// `/new`: starts a fresh session (its own child when parallel is on). In tty
    /// mode the line is left to pi's own /new command in the terminal.
    private func handleNewCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/new" else { return false }
        clearPromptInput()
        newSession()
        return true
    }

    /// `/trust`, `/untrust`: save a project-trust decision for the active tab's
    /// folder. RPC mode cannot show pi's interactive trust prompt, so without a
    /// saved decision the project's `.pi` settings, MCP servers, extensions, skills
    /// and system-prompt files are skipped.
    ///
    /// The decision lives in pi's own trust store, so it applies to every pi process
    /// started in that folder, not just this overlay. Project resources are read at
    /// launch, so the tab's pi child is restarted (like `/reload`) when it is idle;
    /// a busy tab keeps the decision for its next launch.
    private func handleTrustCommand(_ text: String) -> Bool {
        guard mode == .selfHost else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trusted: Bool
        switch trimmed {
        case "/trust": trusted = true
        case "/untrust": trusted = false
        default: return false
        }

        // A local command: never send it to pi as a prompt.
        keyTape.setText("")
        rawText = ""
        tape.removeAll()

        guard let tab = activeRpcTab, let directory = tab.directory else {
            flashStatus("NO FOLDER", tone: .bad)
            return true
        }
        if let host = tab.remoteHost {
            // The store the decision belongs in lives on the other machine.
            debugLog("trust refused tab=\(tabTitle(tab)) host=\(host.display)")
            flashStatus("REMOTE FOLDER — TRUST ON THE HOST", tone: .warn)
            return true
        }

        do {
            try PiTrustStore.set(trusted, for: directory)
        } catch {
            debugLog("trust write failed: \(error.localizedDescription)")
            flashStatus("TRUST WRITE FAILED", tone: .bad)
            return true
        }

        let resources = PiTrustStore.projectResources(in: directory)
        debugLog(
            "trust saved dir=\(directory.path) key=\(PiTrustStore.key(for: directory)) "
                + "trusted=\(trusted) resources=\(resources.count) [\(resources.joined(separator: ","))]"
        )

        // Same guard as `/reload`: restarting mid-turn would abort it. Project
        // resources are read at launch, so a live idle child has to be restarted;
        // otherwise the decision simply applies to whatever starts next.
        let session = tab.session
        let canReload = session?.isRunning == true
            && !(session?.isStreaming ?? false)
            && tab.status != .processing
            && !tab.isCompacting
        if canReload {
            reloadActivePiProcess()
        }

        var parts = [trusted ? "TRUSTED" : "NOT TRUSTED"]
        if trusted, resources.isEmpty { parts.append("NO .PI RESOURCES") }
        if canReload {
            parts.append("RELOADING PI")
        } else if session == nil {
            parts.append("APPLIES WHEN PI STARTS")
        } else {
            parts.append("SAVED — APPLIES NEXT RELOAD")
        }
        flashStatus(parts.joined(separator: " · "), tone: trusted ? .ok : .warn)
        return true
    }

    private func reloadActivePiProcess() {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let directory = tab.directory else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        guard let session = tab.session, session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        guard !session.isStreaming, tab.status != .processing, !tab.isCompacting else {
            flashStatus("BUSY — CANNOT RELOAD", tone: .warn)
            return
        }

        tab.reloadPending = true
        statusLabel.stringValue = "RELOADING PI"
        statusLabel.textColor = .systemOrange
        debugLog(
            "pi reload tab=\(tabTitle(tab)) "
                + "session=\((tab.sessionFile as NSString?)?.lastPathComponent ?? "new") "
                + "host=\(tab.remoteHost?.display ?? "local")"
        )
        startRpcSession(in: tab, directory: directory, resumeLatest: false)
    }

    private func applySessionName(_ name: String) {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let session = tab.session,
              session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        tab.sessionName = name
        tab.pendingSessionName = name
        session.setSessionName(name)
        statusLabel.stringValue = "RENAMING SESSION"
        statusLabel.textColor = .systemOrange
        debugLog("session rename tab=\(tabTitle(tab)) name=\(name)")
        focusOverlay()
    }

    /// Refreshes the model list. `get_available_models` only re-reads the running
    /// child's snapshot; pi fetches provider catalogs once, when the RPC child
    /// starts, so a model added since then needs a new child. The restart resumes
    /// the tab's own session file, so the conversation and panel come back.
    @objc private func refreshModels() {
        guard mode == .selfHost,
              let tab = activeRpcTab,
              let session = tab.session,
              session.isRunning else {
            flashStatus("NO PI SESSION", tone: .bad)
            return
        }
        // A restart aborts whatever the child is doing, so refuse while busy.
        guard !session.isStreaming, tab.status != .processing, !tab.isCompacting else {
            flashStatus("BUSY — TRY AGAIN WHEN IDLE", tone: .warn)
            return
        }

        spinModelRefreshButton()
        statusLabel.stringValue = "REFRESHING MODELS"
        statusLabel.textColor = .systemOrange
        debugLog(
            "model refresh requested tab=\(tabTitle(tab)) "
                + "restart=\(tab.sessionFile != nil) file="
                + "\((tab.sessionFile as NSString?)?.lastPathComponent ?? "none")"
        )

        if tab.sessionFile != nil, let directory = tab.directory {
            tab.modelRefreshRetries = 3
            startRpcSession(in: tab, directory: directory, resumeLatest: true)
            scheduleModelRefreshRetry(tab)
        } else {
            // No pinned session file to resume: keep this child and settle for
            // its snapshot rather than risk resuming an unrelated session.
            session.requestModels()
        }
    }

    /// pi's startup catalog refresh is fire-and-forget, so the first
    /// `get_available_models` after a restart can still answer from the old
    /// snapshot. Re-ask a few times instead of leaving a stale list on screen.
    private func scheduleModelRefreshRetry(_ tab: RpcTab) {
        guard tab.modelRefreshRetries > 0 else { return }
        tab.modelRefreshRetries -= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak tab] in
            guard let self, let tab, let session = tab.session, session.isRunning else { return }
            session.requestModels()
            self.scheduleModelRefreshRetry(tab)
        }
    }

    private func spinModelRefreshButton() {
        guard let layer = modelRefreshButton.layer else { return }

        // Layer-backed NSViews use anchorPoint (0, 0), so a plain
        // `transform.rotation.z` animation orbits around the button corner.
        // Rotate around the button centre with explicit transform keyframes
        // instead, leaving AppKit's layer geometry untouched.
        let center = CGPoint(
            x: modelRefreshButton.bounds.midX,
            y: modelRefreshButton.bounds.midY
        )
        let steps = 12
        var values: [CATransform3D] = []
        for step in 0...steps {
            let angle = -CGFloat.pi * 2 * CGFloat(step) / CGFloat(steps)
            var transform = CATransform3DIdentity
            transform = CATransform3DTranslate(transform, center.x, center.y, 0)
            transform = CATransform3DRotate(transform, angle, 0, 0, 1)
            transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
            values.append(transform)
        }

        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = values
        animation.duration = 0.7
        animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(animation, forKey: "model-refresh-spin")
    }

    // MARK: - Slash commands (/skill, /mcp)

    /// Returns the first token after `/`, or nil when arguments have started.
    private func slashToken(from text: String) -> String? {
        guard text.hasPrefix("/") else { return nil }
        let rest = text.dropFirst()
        let token = rest.prefix { $0 != " " && $0 != "\t" && $0 != "\n" }
        guard token.count == rest.count else { return nil }
        return String(token)
    }

    private func updateCommandPalette() {
        guard mode == .selfHost,
              !isMinimized,
              !isCompact,
              !inlinePickerPanel.isVisible,
              let tab = activeRpcTab,
              !tab.commands.isEmpty,
              let token = slashToken(from: keyTape.text) else {
            hideCommandPalette()
            return
        }

        let query = token.lowercased()
        var candidates: [PiCommand] = []

        if query.isEmpty || "skill".hasPrefix(query) || query.hasPrefix("skill") {
            let matchesWholeGroup = query.isEmpty || "skill".hasPrefix(query)
            candidates += tab.commands.filter { command in
                guard command.source == "skill" else { return false }
                if matchesWholeGroup { return true }
                return command.name.lowercased().hasPrefix(query)
            }
        }
        if "mcp".hasPrefix(query) {
            candidates += tab.commands.filter { $0.name == "mcp" }
        }
        if query.isEmpty || "name".hasPrefix(query) {
            candidates.append(.sessionName)
        }
        if query.isEmpty || "reload".hasPrefix(query) {
            candidates.append(.reload)
        }
        if query.isEmpty || "trust".hasPrefix(query) {
            candidates.append(.trust)
        }
        if query.isEmpty || "compact".hasPrefix(query) {
            candidates.append(.compact)
        }
        if query.isEmpty || "session".hasPrefix(query) || "sessions".hasPrefix(query) {
            candidates.append(.session)
        }
        if query.isEmpty || "model".hasPrefix(query) {
            candidates.append(.model)
        }
        if query.isEmpty || "refresh-models".hasPrefix(query) || query == "refreshmodels" {
            candidates.append(.refreshModels)
        }
        if query.isEmpty || "parallel".hasPrefix(query) {
            candidates.append(.parallel)
        }
        if query.isEmpty || "new".hasPrefix(query) {
            candidates.append(.newSession)
        }

        guard !candidates.isEmpty else {
            hideCommandPalette()
            return
        }

        commandPalette.setCommands(candidates)
        positionCommandPalette()
        commandPalettePanel.orderFrontRegardless()
    }

    private func hideCommandPalette() {
        commandPalettePanel.orderOut(nil)
    }

    private func showInlinePicker(rows: [InlinePickerRow], actions: [String: InlinePickerAction]) {
        guard mode == .selfHost, !isMinimized else { return }
        hideCommandPalette()
        inlinePickerBaseRows = rows
        inlinePickerActions = actions
        inlinePicker.setRows(rows)
        focusOverlay()
        positionInlinePicker()
        inlinePickerPanel.orderFrontRegardless()
        debugLog("inline picker show rows=\(rows.count)")
    }

    private func hideInlinePicker(clearText: Bool = true) {
        let wasVisible = inlinePickerPanel.isVisible
        inlinePickerPanel.orderOut(nil)
        inlinePickerBaseRows = []
        inlinePickerActions = [:]
        if wasVisible {
            debugLog("inline picker hide")
        }
        if clearText, wasVisible {
            clearPromptInput()
            focusOverlay()
        }
    }

    private func updateInlinePickerFilter() {
        guard inlinePickerPanel.isVisible else { return }
        let query = keyTape.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows: [InlinePickerRow]
        if query.isEmpty {
            rows = inlinePickerBaseRows
        } else {
            rows = inlinePickerBaseRows.filter { row in
                row.title.lowercased().contains(query)
                    || row.subtitle.lowercased().contains(query)
                    || row.trailing.lowercased().contains(query)
            }
        }
        inlinePicker.setRows(rows)
        positionInlinePicker()
    }

    private func acceptInlinePickerRow(_ row: InlinePickerRow) {
        guard let action = inlinePickerActions[row.id] else { return }
        hideInlinePicker(clearText: true)
        switch action {
        case .model(let provider, let modelId):
            switchModel(provider: provider, modelId: modelId)
        case .session(let info):
            if switchToSavedSession(path: info.path) {
                flashStatus("SESSION \(String(info.displayLabel.prefix(36)))", tone: .ok)
            }
            focusOverlay()
        }
    }

    private func floatingListFrame(preferredHeight: CGFloat) -> NSRect? {
        guard window.contentView != nil else { return nil }
        let input = keyTape.convert(keyTape.bounds, to: nil)
        let screenRect = window.convertToScreen(input)
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame

        var width = max(320, screenRect.width)
        if let visible { width = min(width, max(320, visible.width - 8)) }

        var height = preferredHeight
        var originY = screenRect.maxY + 8
        if let visible {
            let available = max(120, visible.maxY - originY - 8)
            height = min(height, available)
            if originY + height > visible.maxY {
                originY = visible.maxY - height
            }
        }

        var originX = screenRect.minX
        if let visible {
            originX = min(
                max(originX, visible.minX + 4),
                visible.maxX - width - 4
            )
        }

        return NSRect(x: originX, y: originY, width: width, height: height)
    }

    private func positionCommandPalette() {
        guard let frame = floatingListFrame(preferredHeight: commandPalette.preferredHeight) else { return }
        commandPalettePanel.setFrame(frame, display: true)
        commandPalette.needsLayout = true
    }

    private func positionInlinePicker() {
        guard let frame = floatingListFrame(preferredHeight: inlinePicker.preferredHeight) else { return }
        inlinePickerPanel.setFrame(frame, display: true)
        inlinePicker.needsLayout = true
    }

    private func acceptCommand(_ command: PiCommand) {
        let token = slashToken(from: keyTape.text)?.lowercased()
        hideCommandPalette()

        if command.action == .setSessionName {
            // The handler in sendPrompt parses arguments or opens the name
            // sheet, and clears the prompt.
            if token != command.name.lowercased() {
                keyTape.setText("/" + command.name)
                rawText = keyTape.text
            }
            sendPrompt()
            return
        }
        if command.action == .reloadPi {
            keyTape.setText("/reload")
            rawText = keyTape.text
            sendPrompt()
            return
        }
        if command.action == .trustProject {
            // The handler in sendPrompt saves the decision and reloads pi.
            keyTape.setText("/" + command.name)
            rawText = keyTape.text
            sendPrompt()
            return
        }
        if command.action == .compactSession {
            // Run the RPC `compact` command rather than sending the typed text: in RPC
            // mode a prompt that starts with `/compact` goes to the model as text,
            // because slash commands are executed by the TUI, not by the prompt path.
            keyTape.setText("")
            rawText = ""
            tape.removeAll()
            compactActiveSession(instructions: nil)
            return
        }
        if command.action == .switchSession
            || command.action == .selectModel
            || command.action == .toggleParallel
            || command.action == .startNewSession
            || command.action == .refreshModels {
            // Picking one of these commands runs it right away: `/model` and
            // `/session` open their inline pickers, `/new`, `/parallel` and
            // `/refresh-models` act immediately.
            keyTape.setText("/" + command.name)
            rawText = keyTape.text
            sendPrompt()
            return
        }

        if token == command.name.lowercased() {
            // The user already typed the exact command; execute it.
            keyTape.setText("/" + command.name)
            rawText = keyTape.text
            sendPrompt()
        } else {
            // Insert the selected command and leave the caret after it.
            let newText = "/" + command.name + " "
            keyTape.setText(newText)
            rawText = newText
            updateCommandPalette()
            focusOverlay()
        }
    }

    /// `/mcp` reports server status through `notify` records in RPC mode.
    /// Collect them briefly and show a small sheet with the output.
    private func startMCPCapture() {
        mcpCaptureToken += 1
        let token = mcpCaptureToken
        mcpCaptureLines = []
        mcpCaptureUntil = Date().addingTimeInterval(3)
        debugLog("mcp capture start token=\(token)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            guard let self, self.mcpCaptureToken == token else { return }
            self.mcpCaptureToken = 0
            self.mcpCaptureUntil = nil
            let lines = self.mcpCaptureLines
            self.mcpCaptureLines = []
            debugLog("mcp capture end lines=\(lines.count)")
            guard !lines.isEmpty,
                  self.window.isVisible,
                  self.window.attachedSheet == nil else { return }
            self.showAlert(title: "MCP", message: lines.joined(separator: "\n"))
        }
    }

    @objc private func sendFromButton() {
        if isProcessingActive {
            cancelActiveTurn()
        } else {
            sendPrompt()
        }
    }

    private var isProcessingActive: Bool {
        if mode == .selfHost, let tab = activeRpcTab {
            if tab.status == .processing { return true }
            // Compaction is its own model call, so the pill has to read as busy while a
            // summary is being written; otherwise Return queues a prompt into the middle
            // of it and pi aborts the summary.
            if tab.isCompacting { return true }
            if let session = tab.session, session.isStreaming { return true }
        }
        return keyTape.agentStatus == .processing
    }

    private func updateSendButton() {
        let processing = isProcessingActive
        sendButton.title = processing ? "■   Cancel" : "⌘ ↵   Send"
        if processing {
            sendButton.fillColor = NSColor(calibratedRed: 0.23, green: 0.11, blue: 0.12, alpha: 1)
            sendButton.textColor = NSColor(calibratedRed: 1.0, green: 0.56, blue: 0.56, alpha: 1)
        } else if isCompact {
            // Matches the compact mockup's blue pill.
            sendButton.fillColor = NSColor(calibratedRed: 0.15, green: 0.39, blue: 0.92, alpha: 1)
            sendButton.textColor = .white
        } else {
            // White prompt card: the accent pill reads like the response actions.
            sendButton.fillColor = Theme.accent
            sendButton.textColor = Theme.accentText
        }
        sendButton.toolTip = processing
            ? "Cancel the running turn (Esc)"
            : "Send the prompt (Return)"
        sendButton.needsDisplay = true
    }

    private func cancelActiveTurn() {
        switch mode {
        case .selfHost:
            guard let tab = activeRpcTab, let session = tab.session else { return }
            guard tab.status == .processing || session.isStreaming || tab.isCompacting else { return }
            // During a summary this is the only way out: pi's abort stops the
            // compaction and `compaction_end` reports it as aborted.
            session.abort()
            statusLabel.stringValue = "CANCELLING…"
            statusLabel.textColor = .systemOrange
        case .tty:
            guard let injector else { return }
            _ = injector.inject("\u{1b}")
        case .terminal, .selfTerminal:
            guard let terminalInjector else { return }
            _ = terminalInjector.sendKey(53)
        case .apple:
            guard let appleInjector else { return }
            _ = appleInjector.sendKey(53)
        case .dry:
            return
        }
        focusOverlay()
    }

    @objc private func attachImage() {
        guard mode == .selfHost else { return }
        if isMinimized { toggleMinimize() }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP, .heic]
        panel.message = "Pick images to send with the next prompt."
        panel.prompt = "Attach"
        NSApp.activate(ignoringOtherApps: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            for url in panel.urls {
                guard let data = try? Data(contentsOf: url) else { continue }
                let mime: String
                switch url.pathExtension.lowercased() {
                case "png": mime = "image/png"
                case "jpg", "jpeg": mime = "image/jpeg"
                case "gif": mime = "image/gif"
                case "webp": mime = "image/webp"
                default: continue
                }
                self.pendingImages.append([
                    "type": "image",
                    "data": data.base64EncodedString(),
                    "mimeType": mime,
                ])
                self.pendingImageNames.append(url.lastPathComponent)
            }
            self.updateAttachmentChip()
            self.focusOverlay()
        }
    }

    @objc private func attachFiles() {
        guard mode == .selfHost else { return }
        if isMinimized { toggleMinimize() }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Insert the selected file paths into the prompt."
        panel.prompt = "Insert"
        NSApp.activate(ignoringOtherApps: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            let paths = panel.urls.map { url -> String in
                url.path.contains(" ") ? "\"\(url.path)\"" : url.path
            }
            guard !paths.isEmpty else { return }
            let addition = paths.joined(separator: " ")
            if self.keyTape.text.isEmpty {
                self.keyTape.insert(addition)
            } else {
                self.keyTape.insert(" " + addition)
            }
            self.rawText = self.keyTape.text
            self.focusOverlay()
        }
    }

    @objc private func clearAttachments() {
        pendingImages.removeAll()
        pendingImageNames.removeAll()
        updateAttachmentChip()
    }

    private func updateAttachmentChip() {
        let count = pendingImages.count
        attachmentChip.isHidden = count == 0
        if count == 0 {
            imageButton.setSymbol("photo", size: 15, tint: promptIconTint)
            attachmentChip.title = ""
        } else {
            imageButton.setSymbol("photo.fill", size: 15, tint: Theme.accent)
            attachmentChip.title = count == 1 ? "1 image  ×" : "\(count) images  ×"
        }
        layoutViews()
    }

    /// Gear in the top-bar cluster: one place for the controls compact view hides.
    /// The menu is rebuilt on every click, so its labels and checkmarks follow the
    /// active tab instead of going stale while a session or model changes.
    @objc private func showSettingsMenu(_ sender: NSButton) {
        guard mode == .selfHost else { return }
        func shortLabel(_ text: String) -> String {
            let trimmed = text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count <= 30 ? trimmed : String(trimmed.prefix(29)) + "…"
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        // Session: saved conversations plus the two actions that create/manage them.
        let currentSession: String
        if let info = sessionInfos.first(where: { $0.path == activeRpcTab?.sessionFile }) {
            currentSession = info.displayLabel
        } else if let file = activeRpcTab?.sessionFile {
            currentSession = (file as NSString).lastPathComponent
        } else {
            currentSession = "New session"
        }
        let sessionItem = NSMenuItem(title: "Session — \(shortLabel(currentSession))", action: nil, keyEquivalent: "")
        let sessionMenu = NSMenu(title: "Session")
        if sessionInfos.isEmpty {
            let empty = NSMenuItem(title: "No saved sessions", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sessionMenu.addItem(empty)
        } else {
            let currentFile = activeRpcTab?.sessionFile
            for info in sessionInfos {
                let item = NSMenuItem(
                    title: "\(info.displayLabel) · \(info.timestampLabel)",
                    action: #selector(sessionMenuItemSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = info.path
                item.toolTip = info.path
                if info.path == currentFile { item.state = .on }
                sessionMenu.addItem(item)
            }
        }
        sessionMenu.addItem(.separator())
        let newItem = NSMenuItem(title: "New Session", action: #selector(newSession), keyEquivalent: "")
        newItem.target = self
        sessionMenu.addItem(newItem)
        let parallelItem = NSMenuItem(
            title: "Parallel Sessions",
            action: #selector(toggleParallelSessions),
            keyEquivalent: ""
        )
        parallelItem.target = self
        parallelItem.state = activeRpcTab?.parallelSessions == true ? .on : .off
        sessionMenu.addItem(parallelItem)
        sessionItem.submenu = sessionMenu
        menu.addItem(sessionItem)

        // Model: pi's catalogue for this child, plus the same restart-to-refresh action.
        let tab = activeRpcTab
        let models = tab?.models ?? []
        let currentModel = tab?.currentModel
        let modelItem = NSMenuItem(
            title: "Model — \(shortLabel(modelDisplayName(currentModel)))",
            action: nil,
            keyEquivalent: ""
        )
        let modelMenu = NSMenu(title: "Model")
        let running = tab?.session?.isRunning == true && tab?.exitStatus == nil
        if models.isEmpty {
            let empty = NSMenuItem(title: "No models available", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            modelMenu.addItem(empty)
        } else {
            for model in models {
                let provider = model["provider"] as? String ?? ""
                let modelId = model["id"] as? String ?? ""
                let label = "\(provider)/\(modelId)"
                let ref = ModelRef(provider: provider, modelId: modelId, name: label)
                let item = NSMenuItem(title: label, action: #selector(modelSelected(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ref
                item.isEnabled = running
                if let friendly = modelFriendlyName(model) { item.toolTip = friendly }
                if isSameModel(currentModel, model) { item.state = .on }
                modelMenu.addItem(item)
            }
        }
        modelMenu.addItem(.separator())
        let refreshItem = NSMenuItem(title: "Refresh Models", action: #selector(refreshModels), keyEquivalent: "")
        refreshItem.target = self
        refreshItem.isEnabled = running
        modelMenu.addItem(refreshItem)
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        // Thinking: pi owns the level list; show exactly what it reported.
        let levels = tab?.thinkingLevels ?? []
        let currentThinking = tab?.thinkingLevel
        let thinkingItem = NSMenuItem(
            title: "Thinking — \(shortLabel(currentThinking ?? "—"))",
            action: nil,
            keyEquivalent: ""
        )
        let thinkingMenu = NSMenu(title: "Thinking")
        if levels.isEmpty {
            let empty = NSMenuItem(title: "No reasoning levels", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            thinkingMenu.addItem(empty)
        } else {
            for level in levels {
                let item = NSMenuItem(
                    title: level,
                    action: #selector(thinkingLevelSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = level
                item.isEnabled = running
                if level == currentThinking { item.state = .on }
                thinkingMenu.addItem(item)
            }
        }
        thinkingItem.submenu = thinkingMenu
        menu.addItem(thinkingItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func showDiagnosticsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let log = NSMenuItem(title: "Show debug log", action: #selector(openDebugLog), keyEquivalent: "")
        log.target = self
        menu.addItem(log)
        let profiles = NSMenuItem(title: "Open profiles.conf", action: #selector(openProfilesConf), keyEquivalent: "")
        profiles.target = self
        menu.addItem(profiles)
        let agent = NSMenuItem(title: "Open pi agent folder", action: #selector(openPiAgentFolder), keyEquivalent: "")
        agent.target = self
        menu.addItem(agent)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: sender)
    }

    @objc private func openDebugLog() {
        let url = URL(fileURLWithPath: "/tmp/pi-overlay-native.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openProfilesConf() {
        let url = profileStore.url
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func openPiAgentFolder() {
        NSWorkspace.shared.open(
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pi/agent")
        )
    }

    @objc private func copyResponse() {
        let text: String
        if mode == .selfHost, let tab = activeRpcTab {
            text = displayText(for: tab)
        } else {
            text = responseText
        }
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        flashStatus("COPIED", tone: .ok)
    }

    @objc private func downloadResponse() {
        let text: String
        if mode == .selfHost, let tab = activeRpcTab {
            text = displayText(for: tab)
        } else {
            text = responseText
        }
        guard !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "response.md"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "md") ?? .plainText,
            .plainText,
        ]
        panel.message = "Save the current response."
        panel.prompt = "Save"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                self.flashStatus("SAVED", tone: .ok)
            } catch {
                self.flashStatus("SAVE ERROR", tone: .bad)
            }
        }
    }

    private enum FlashTone { case ok, warn, bad }

    /// Shows a short confirmation in the header pill, then restores the idle
    /// status for the active tab.
    private func flashStatus(_ text: String, tone: FlashTone) {
        statusLabel.stringValue = text
        switch tone {
        case .ok: statusLabel.textColor = .systemGreen
        case .warn: statusLabel.textColor = .systemOrange
        case .bad: statusLabel.textColor = .systemRed
        }
        // Compact view hides the status pill; the footer shows this message instead.
        updateFooter()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            self?.showIdleStatus()
        }
    }

    /// Hides the window without closing it: the pi children, tabs and prompt
    /// keep running, and the menu-bar icon brings the overlay back.
    @objc func hideOverlay() {
        guard window.isVisible else { return }
        hideCommandPalette()
        hideInlinePicker()
        window.orderOut(nil)
        debugLog("hidden; reopen from the menu-bar icon")
    }

    // MARK: - Notifications

    private static let clickNotificationName =
        NSNotification.Name("com.abmateen.pi-overlay.notification-click")

    /// The helper `.app` that owns the notification permission (see
    /// notifier.swift). macOS refuses UserNotifications for a process that was
    /// not launched as an app bundle, which is how the pi extension starts the
    /// overlay, so posting goes through this bundle instead.
    private var notificationHelperURL: URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["PI_OVERLAY_NOTIFIER"] {
            candidates.append(URL(fileURLWithPath: override))
        }
        // Newer installs nest the helper inside the app bundle so one app is
        // the whole install; the other paths keep existing installs working.
        if let bundled = overlayResourceURL("PiOverlayNotifier.app") {
            candidates.append(bundled)
        }
        candidates.append(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/PiOverlayNotifier.app")
        )
        candidates.append(
            URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
                .appendingPathComponent("PiOverlayNotifier.app")
        )

        return candidates
            .map { URL(fileURLWithPath: $0.path) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Listens for the helper's click report; a click brings the overlay back
    /// on the tab that finished.
    func setupNotifications() {
        DistributedNotificationCenter.default().addObserver(
            forName: Self.clickNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let info = note.userInfo ?? [:]
            let profile = info["profile"] as? String ?? ""
            let tabID = (info["tab"] as? String).flatMap { UUID(uuidString: $0) }
            self.openFromNotification(profile: profile, tabID: tabID)
        }
        debugLog("notifications helper=\(notificationHelperURL?.path ?? "missing")")
    }

    /// Posts "prompt finished" when the overlay is hidden, carrying enough
    /// context to jump back to the tab that finished. The notification only
    /// names the tab; the answer itself stays in the overlay.
    private func notifyTurnFinished(profile: String?, tab: RpcTab?) {
        guard !window.isVisible else { return }

        let tabName = tab?.displayName ?? activeDirectory.lastPathComponent
        postNotification(
            title: tabName,
            body: "Update is available under the tab",
            profile: profile ?? "",
            tab: tab
        )
    }

    /// Which profile a tab belongs to, active or parked.
    private func profileName(for tab: RpcTab) -> String? {
        if rpcTabs.contains(where: { $0.id == tab.id }) { return activeProfileName }
        for (name, runtime) in profileRuntime
        where runtime.tabs.contains(where: { $0.id == tab.id }) {
            return name
        }
        return nil
    }

    private func postNotification(
        title: String,
        body: String,
        profile: String,
        tab: RpcTab?
    ) {
        guard let helper = notificationHelperURL else {
            debugLog("notification skipped: PiOverlayNotifier.app not installed")
            return
        }

        // `open -a` takes an application *name*; a path goes positionally. The old form
        // only proved that /usr/bin/open ran, so a helper that never launched was still
        // logged as a posted notification.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [
            "-n", helper.path, "--args",
            "--post",
            "--title", title,
            "--body", body,
            "--profile", profile,
            "--tab", tab?.id.uuidString ?? "",
        ]
        var launchFailure: String?
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                launchFailure = "open exited \(process.terminationStatus) for \(helper.path)"
            }
        } catch {
            launchFailure = error.localizedDescription
        }
        if let launchFailure {
            debugLog("notification helper could not be launched: \(launchFailure)")
            noteNotificationTrouble(launchFailure)
            return
        }
        debugLog(
            "notification requested title='\(title)' body='\(body)' "
                + "tab=\(tab?.id.uuidString ?? "nil")"
        )

        // The helper writes what the system told it (`authorized=…`, then `posted` or
        // `failed`); read it back so a silently dropped banner is visible here instead of
        // looking like a notification that was posted.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.checkNotifierStatus()
        }
    }

    /// Preview-only seed for the footer's IM stream pill (renders cannot start real
    /// streamers).
    private var previewImStatus: (text: String, running: Bool)?

    /// Has the user been told once, this run, that notifications are not arriving?
    private var warnedAboutNotifications = false

    /// Reads the helper's last status line and reports anything other than a clean post.
    private func checkNotifierStatus() {
        guard let text = try? String(
            contentsOfFile: "/tmp/pi_overlay_notifier.status",
            encoding: .utf8
        ), let last = text.split(separator: "\n").last.map(String.init) else { return }
        let fields = last.split(separator: " ").map(String.init)
        let event = fields.first { $0.hasPrefix("event=") }?
            .dropFirst("event=".count) ?? ""
        let authorized = fields.first { $0.hasPrefix("authorized=") }?
            .dropFirst("authorized=".count) ?? ""
        switch event {
        case "posted":
            debugLog("notifier status=posted")
        case "status":
            debugLog("notifier status=authorized \(authorized)")
        default:
            debugLog("notifier status=event=\(event) authorized=\(authorized)")
            noteNotificationTrouble("notification not delivered (event=\(event))")
        }
    }

    /// Says it once: the banner is missing, and where to fix it.
    private func noteNotificationTrouble(_ reason: String) {
        guard !warnedAboutNotifications else { return }
        warnedAboutNotifications = true
        let status = (try? String(
            contentsOfFile: "/tmp/pi_overlay_notifier.status",
            encoding: .utf8
        )) ?? ""
        if status.contains("authorized=2") {
            debugLog("notifications are allowed but none appeared: \(reason)")
            flashStatus("NOTIFICATION NOT SHOWN", tone: .warn)
        } else {
            debugLog("notifications are not allowed: \(reason)")
            flashStatus("ALLOW NOTIFICATIONS FOR PI-OVERLAY", tone: .warn)
        }
    }

    /// Menu-bar action: post one notification regardless of window state, so delivery can
    /// be checked without waiting for a turn to finish.
    @objc private func statusTestNotification() {
        flashStatus("TEST NOTIFICATION SENT", tone: .ok)
        postNotification(
            title: activeRpcTab?.displayName ?? "pi-overlay-native",
            body: "Test notification from pi-overlay",
            profile: activeProfileName,
            tab: activeRpcTab
        )
    }

    /// Brings the overlay back on the tab that finished.
    private func openFromNotification(profile: String, tabID: UUID?) {
        debugLog("notification clicked profile=\(profile) tab=\(tabID?.uuidString ?? "nil")")

        if !profile.isEmpty, profile != activeProfileName {
            switchProfile(to: profile)
        }
        if let tabID, let tab = rpcTab(withID: tabID) {
            activateRpcTab(tab)
        }
        statusShowOverlay()
    }

    /// Maximize to the screen's visible frame (menu bar and Dock excluded);
    /// toggling again returns to the frame the window had before. The user
    /// owns the window otherwise, so a drag while maximized clears the state
    /// via the resize notification comparing against `maximizedRect`.
    @objc func toggleMaximize() {
        // Maximizing from the collapsed tab strip must expand the chrome too,
        // otherwise the frame grows while every view stays hidden.
        if isMinimized { toggleMinimize() }
        if isMaximized {
            restoreFromMaximized()
        } else {
            guard let target = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            preMaximizeFrame = window.frame
            maximizedRect = target
            isMaximized = true
            window.setFrame(target, display: true)
        }
        updateMaximizeButton()
    }

    private func restoreFromMaximized() {
        guard isMaximized else { return }
        isMaximized = false
        maximizedRect = nil
        if let frame = preMaximizeFrame { window.setFrame(frame, display: true) }
        preMaximizeFrame = nil
        updateMaximizeButton()
    }

    private func updateMaximizeButton() {
        let symbol = isMaximized
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right"
        maximizeButton.setSymbol(symbol, size: 14, tint: Theme.textSecondary)
        if maximizeButton.image == nil {
            maximizeButton.title = isMaximized ? "❐" : "⤢"
        } else {
            maximizeButton.title = ""
        }
        maximizeButton.toolTip = isMaximized
            ? "Restore the previous window size"
            : "Maximize the window"
        maximizeButton.setAccessibilityLabel(isMaximized ? "Restore window" : "Maximize window")
    }

    @objc func toggleMinimize() {
        if isCompact { exitCompact() }
        // expandedHeight must be recorded from the un-maximized frame.
        restoreFromMaximized()
        isMinimized.toggle()
        window.minSize = isMinimized ? NSSize(width: 300, height: collapsedHeight) : baseMinSize
        if isMinimized {
            // Keep the 56 pt tab strip out of the frame autosave: a relaunch must
            // reopen the full window, never a collapsed one.
            setFrameAutosave(false)
        } else {
            // Re-enabling autosave reapplies the last saved (expanded) frame.
            setFrameAutosave(true)
        }

        var frame = window.frame
        let target: CGFloat
        if isMinimized {
            expandedHeight = frame.height
            target = collapsedHeight
        } else {
            target = max(
                expandedHeight,
                window.frame.height,
                baseMinSize.height,
                responseExpanded ? comfortableHeight : 0
            )
        }

        frame.size.height = target
        frame.origin.y = window.frame.maxY - target   // keep the top edge pinned
        // The width is free to shrink while collapsed; restore a usable one.
        if !isMinimized { frame.size.width = max(frame.size.width, baseMinSize.width) }
        window.setFrame(frame, display: true)
        debugLog(
            "minimize toggled collapsed=\(isMinimized) height=\(Int(target)) "
                + "responseExpanded=\(responseExpanded)"
        )

        updateMinimizeButton()

        layoutViews()
        keyTape.needsDisplay = true
        focusOverlay()
    }

    // MARK: - Compact textbox mode

    /// Toggle the capsule-only view: one rounded textbox on a transparent
    /// window, with a small restore control above its right end.
    @objc func toggleCompact() {
        if isCompact {
            exitCompact()
        } else {
            enterCompact()
        }
    }

    private static let compactHeight: CGFloat = 96

    private func setCompactChrome(_ compact: Bool) {
        guard let container = window.contentView else { return }
        container.layer?.backgroundColor = compact
            ? NSColor.clear.cgColor
            : Theme.card.cgColor
        container.layer?.borderWidth = compact ? 0 : 1
        container.layer?.borderColor = Theme.border.cgColor
    }

    private func enterCompact() {
        guard !isCompact else { return }
        hideCommandPalette()
        hideInlinePicker()
        if isMinimized { toggleMinimize() }
        restoreFromMaximized()
        if speech.isListening { stopVoice() }

        compactRestoreFrame = window.frame
        expandedHeight = window.frame.height
        // Keep the 96 pt capsule out of the frame autosave: it is not a window
        // shape the user wants restored on the next launch.
        setFrameAutosave(false)
        isCompact = true
        setCompactChrome(true)

        // Compact capsules live at the bottom-centre of the screen, with a
        // little breathing room above the Dock / screen edge so they never
        // hide behind it. `visibleFrame` already excludes the Dock and menu bar.
        let height = Self.compactHeight
        let screen = window.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bottomPadding: CGFloat = 28
        let maxWidth = max(420, visible.width - 48)
        let width = min(max(420, window.frame.width), maxWidth)
        let frame = NSRect(
            x: visible.midX - width / 2,
            y: visible.minY + bottomPadding,
            width: width,
            height: height
        )
        window.minSize = NSSize(width: 420, height: height)
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)
        window.setFrame(frame, display: true)
        debugLog(
            "compact frame=\(NSStringFromRect(frame)) "
                + "visible=\(NSStringFromRect(visible))"
        )

        layoutViews()
        updateMinimizeButton()
        updatePromptChrome()
        focusOverlay()
        debugLog("compact mode on")
    }

    private func exitCompact() {
        guard isCompact else { return }
        isCompact = false
        keyTape.isCompact = false
        setCompactChrome(false)
        window.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        window.minSize = baseMinSize

        if let frame = compactRestoreFrame {
            expandedHeight = frame.height
            window.setFrame(frame, display: true)
        }
        compactRestoreFrame = nil
        // Re-enable after the restore frame is in place: turning autosave back on
        // reapplies the saved frame, which is the expanded one we just set.
        setFrameAutosave(true)

        layoutViews()
        updateMinimizeButton()
        updatePromptChrome()
        focusOverlay()
        debugLog("compact mode off")
    }

    /// Frame autosave on/off around the capsule. Turning it off keeps the compact
    /// geometry out of the saved frame; turning it back on reapplies that saved
    /// (expanded) frame. Preview runs never touch the autosave at all.
    private func setFrameAutosave(_ active: Bool) {
        guard !isPreviewMode else { return }
        window.setFrameAutosaveName(active ? "PiOverlayWindow" : "")
    }

    private static func capsuleMask(size: NSSize) -> NSImage? {
        guard size.width > 1, size.height > 1 else { return nil }
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.black.setFill()
        NSBezierPath(
            roundedRect: NSRect(origin: .zero, size: size),
            xRadius: size.height / 2,
            yRadius: size.height / 2
        ).fill()
        image.unlockFocus()
        return image
    }

    private func layoutCompact(width: CGFloat, height: CGFloat) {
        let capsuleHeight = min(72, max(56, height - 32))
        keyTape.frame = NSRect(x: 8, y: 0, width: width - 16, height: capsuleHeight)
        keyTape.isCompact = true
        keyTape.alphaValue = 1

        let micSize = min(40, capsuleHeight - 14)
        voiceButton.frame = NSRect(
            x: 13,
            y: (capsuleHeight - micSize) / 2,
            width: micSize,
            height: micSize
        )
        voiceButton.layer?.cornerRadius = micSize / 2
        voiceButton.isHidden = false

        let sendWidth: CGFloat = 104
        let sendHeight: CGFloat = 38
        let sendX = keyTape.bounds.width - 12 - sendWidth
        sendButton.frame = NSRect(
            x: sendX,
            y: (capsuleHeight - sendHeight) / 2,
            width: sendWidth,
            height: sendHeight
        )
        sendButton.isHidden = false

        let pidWidth: CGFloat = 84
        // The capsule's identity slot is the RPC child's pid in self mode, but
        // `pidLabel` is empty in tty mode — name the terminal it types into.
        compactPidLabel.stringValue = mode == .tty
            ? (ttyPath.map { "TTY " + ($0 as NSString).lastPathComponent } ?? "")
            : pidLabel.stringValue
        compactPidLabel.frame = NSRect(
            x: sendX - 8 - pidWidth,
            y: (capsuleHeight - 18) / 2,
            width: pidWidth,
            height: 18
        )
        compactPidLabel.isHidden = false
        compactBackdrop.frame = keyTape.frame
        compactBackdrop.layer?.cornerRadius = capsuleHeight / 2
        compactBackdrop.layer?.masksToBounds = true
        compactBackdrop.maskImage = Self.capsuleMask(size: keyTape.frame.size)
        compactBackdrop.isHidden = false
        keyTape.compactRightInset = 13 + sendWidth + 8 + pidWidth + 14
        keyTape.statusRightInset = keyTape.compactRightInset

        imageButton.isHidden = true
        attachButton.isHidden = true
        attachmentChip.isHidden = true

        let hiddenViews: [NSView] = [
            tabBar, statusLabel, targetLabel, terminalTitleLabel,
            directoryPopup, modelPopup, modelRefreshButton, thinkingPopup, pidLabel, sessionIcon, sessionLabel,
            sessionPopup, newSessionButton, syncThreadsButton, autoInvestigateButton,
            parallelSessionsButton, headerDivider,
            responseButton, responseDivider, queryPopup, thinkingButton, responseWebView,
            responseCopyButton, responseDownloadButton, responseExpandButton,
            footerView, terminalButton, panelButton, hideButton, compactButton,
            minimizeButton, maximizeButton, closeButton, topDivider,
        ]
        for view in hiddenViews { view.isHidden = true }
        for tab in rpcTabs { tab.webView.isHidden = true }

        compactRestoreButton.frame = NSRect(
            x: width - 44,
            y: capsuleHeight + 2,
            width: 26,
            height: 26
        )
        compactRestoreButton.isHidden = false
        compactHideButton.frame = NSRect(
            x: compactRestoreButton.frame.minX - 6 - 26,
            y: compactRestoreButton.frame.minY,
            width: 26,
            height: 26
        )
        compactHideButton.isHidden = false

        if mode == .selfHost {
            let tabName = activeRpcTab?.displayName ?? "New Tab"
            compactContextLabel.stringValue = "\(activeProfileName) · \(tabName)"
            compactContextLabel.isHidden = false
        } else {
            compactContextLabel.stringValue = ""
            compactContextLabel.isHidden = true
        }
        compactContextLabel.frame = NSRect(
            x: keyTape.frame.minX + 4,
            y: capsuleHeight + 4,
            width: max(
                80,
                compactHideButton.frame.minX - 8 - (keyTape.frame.minX + 4)
            ),
            height: 20
        )

        keyTape.needsDisplay = true
        keyTape.needsLayout = true
    }

    @objc func toggleResponse() {
        guard !responseText.isEmpty else { return }
        responseExpanded.toggle()
        debugLog("response panel toggled expanded=\(responseExpanded)")
        responseUserCollapsed = !responseExpanded
        if mode == .selfHost, let tab = activeRpcTab {
            tab.responseExpanded = responseExpanded
            tab.responseUserCollapsed = responseUserCollapsed
        }
        updateResponseButton()
        layoutViews()
    }

    private static let responsePanelHeight: CGFloat = 180

    /// Height the key tape keeps while the response panel is open. Extra
    /// window height from scaling the overlay goes to the response panel
    /// instead of stretching the textbox.
    /// Single-line prompt card: one line of text plus the bottom action band.
    /// The response panel takes all remaining vertical space instead of the
    /// prompt card growing to fill the window.
    private static let promptCardHeight: CGFloat = 96

    /// Height at which the key tape keeps its normal size with the response
    /// panel open. Growing to this once (instead of on every toggle) keeps the
    /// window size predictable and avoids drift between launches.
    private var comfortableHeight: CGFloat {
        (mode == .selfHost ? 430 : 360) + Self.responsePanelHeight
    }

    /// Height reserved under the header row for the saved-session list.
    private static let sessionRowHeight: CGFloat = 34
    private var sessionRowExtra: CGFloat { mode == .selfHost ? 44 : 0 }

    /// Smallest window height the resize handles may produce in the current
    /// response state. Lives in `window.minSize` because that is what the
    /// handles clamp against: enforcing it only by snapping the frame made the
    /// drag loop and the snap fight over the frame on every drag event (the
    /// handle pinned one edge, the snap another) and the window jumped unevenly.
    private var responseRoomFloor: CGFloat {
        responseExpanded ? max(baseMinSize.height, comfortableHeight) : baseMinSize.height
    }

    /// The user owns the window height. The only adjustment made here is to make
    /// room for the response panel when the window is too short for it — and
    /// even that is expressed as a `minSize` floor the handles respect, so a
    /// live drag is never fought mid-event.
    private func syncResponsePanelHeight() {
        guard !isMinimized, !isCompact else { return }
        let floor = responseRoomFloor
        if abs(window.minSize.height - floor) > 0.5 {
            window.minSize = NSSize(width: window.minSize.width, height: floor)
        }
        guard responseExpanded else { return }
        var frame = window.frame
        guard frame.height < floor else { return }

        let delta = floor - frame.height
        frame.size.height = floor
        frame.origin.y -= delta          // keep the top edge pinned
        window.setFrame(frame, display: true)
    }

    /// Lays out against the window's *current* size. The window height is owned
    /// by the user (resize handles), so nothing here resizes it except making
    /// room for the response panel.
    private func layoutViews() {
        guard let container = window.contentView else { return }
        syncResponsePanelHeight()

        let width = container.bounds.width
        let height = container.bounds.height

        if isCompact {
            hideCommandPalette()
            layoutCompact(width: width, height: height)
            if inlinePickerPanel.isVisible {
                if isMinimized {
                    hideInlinePicker(clearText: false)
                } else {
                    positionInlinePicker()
                }
            }
            window.invalidateCursorRects(for: container)
            updateResponseButton()
            updateSendButton()
            return
        }

        compactRestoreButton.isHidden = true
        compactHideButton.isHidden = true
        compactPidLabel.isHidden = true
        compactContextLabel.isHidden = true
        compactBackdrop.isHidden = true
        keyTape.isCompact = false
        voiceButton.layer?.cornerRadius = 10

        let tabBarExtra: CGFloat = mode == .selfHost ? Theme.tabStripHeight : 0
        let headerBase = height - tabBarExtra
        // Compact view hides the folder/model and sessions rows so the answer panel
        // starts right under the top bar; their info moves to the footer and the
        // slash commands replace their controls.
        let compactChrome = isCompactView && !isMinimized
        // In RPC mode the collapsed window shows only the tab strip, so the
        // header contents go away. The window controls stay in the tab strip.
        let collapseHeader = (isMinimized && mode == .selfHost) || compactChrome

        let textY: CGFloat = Theme.footerHeight + 8
        let sessionRow = compactChrome ? 0 : sessionRowExtra
        let responseVisible = responseExpanded && !isMinimized
        if responseVisible != responsePanelShown {
            responsePanelShown = responseVisible
            debugLog(
                "response panel visible=\(responseVisible) expanded=\(responseExpanded) "
                    + "tabExpanded=\(activeRpcTab?.responseExpanded ?? false) "
                    + "minimized=\(isMinimized) compact=\(isCompact) "
                    + "tab=\(activeRpcTab?.displayName ?? "-")"
            )
        }
        let headerRowHeight: CGFloat = 34
        let headerRowY = headerBase - 10 - headerRowHeight
        let sessionRowHeight: CGFloat = 34
        let sessionRowY = headerRowY - 10 - sessionRowHeight
        let inputTop = compactChrome
            ? headerBase - 12
            : (sessionRow > 0 ? sessionRowY - 12 : headerRowY - 12)
        let responseRowHeight: CGFloat = 34

        let keyY = textY
        let keyHeight = Self.promptCardHeight
        var textHeight: CGFloat = 0
        if responseVisible {
            let available = max(0, inputTop - keyY - keyHeight - responseRowHeight - 16)
            textHeight = max(Self.responsePanelHeight, available)
        }
        // The response area hangs down from the session row and its action row
        // sits directly beneath the panel; the single-line input card is pinned
        // above the footer (textbox at the bottom, response at the top).
        let panelY = inputTop - textHeight
        let responseRowY = responseVisible
            ? panelY - responseRowHeight - 8
            : keyY + keyHeight + 8

        // MARK: Top bar (profile + tabs + window controls)

        tabBar.frame = NSRect(
            x: 0,
            y: height - Theme.tabStripHeight,
            width: width,
            height: Theme.tabStripHeight
        )
        tabBar.isHidden = mode != .selfHost
        tabSeparator.frame = NSRect(x: 0, y: 0, width: width, height: 1)

        let iconSize: CGFloat = 30
        let iconGap: CGFloat = 4
        let iconCount = 8
        let clusterWidth = CGFloat(iconCount) * iconSize + CGFloat(iconCount - 1) * iconGap
        var iconX = width - 14 - clusterWidth
        let iconY = height - Theme.tabStripHeight + (Theme.tabStripHeight - iconSize) / 2
        for button in [terminalButton, panelButton, settingsButton, hideButton, compactButton, minimizeButton, maximizeButton, closeButton] {
            button.frame = NSRect(x: iconX, y: iconY, width: iconSize, height: iconSize)
            iconX += iconSize + iconGap
        }
        panelButton.isHidden = mode != .selfHost
        settingsButton.isHidden = mode != .selfHost
        terminalButton.isHidden = false
        compactButton.isHidden = false
        topDivider.isHidden = mode != .selfHost
        topDivider.frame = NSRect(
            x: minimizeButton.frame.minX - 8,
            y: iconY + 6,
            width: 1,
            height: iconSize - 12
        )

        // These live inside tabBar, so their y coordinates are relative to it.
        let topControlY: CGFloat = 11
        profilePopup.frame = NSRect(x: 14, y: topControlY, width: 168, height: 34)
        profilePopup.isHidden = mode != .selfHost

        let rightmostPlusX = width - 14 - clusterWidth - 10 - 30
        let plusX = min(rightmostPlusX, 190 + tabContentWidth + 8)
        newTabButton.frame = NSRect(x: plusX, y: topControlY + 2, width: 30, height: 30)
        newTabButton.isHidden = mode != .selfHost
        tabScrollView.frame = NSRect(
            x: 190,
            y: topControlY,
            width: max(40, plusX - 8 - 190),
            height: 34
        )

        // MARK: Header row (status, folder, model, pid)

        statusLabel.frame = NSRect(x: 16, y: headerRowY + 3, width: 132, height: 28)
        let dividerX: CGFloat = 16 + 132 + 12
        headerDivider.frame = NSRect(x: dividerX, y: headerRowY + 6, width: 1, height: 22)
        let contentX: CGFloat = dividerX + 15
        let pidWidth: CGFloat = 100
        let pidX = width - 16 - pidWidth
        let refreshWidth: CGFloat = 30
        let refreshGap: CGFloat = 6
        let reasoningWidth: CGFloat = Theme.thinkingPopupWidth
        let reasoningGap: CGFloat = 8
        let available: CGFloat = max(180, pidX - 10 - contentX)
        let directoryWidth: CGFloat = max(
            150,
            min(available * 0.46, available - 140 - 8 - reasoningWidth - reasoningGap)
        )
        let modelNaturalWidth: CGFloat = available - directoryWidth - 8
            - refreshWidth - refreshGap - reasoningWidth - reasoningGap
        let modelWidth: CGFloat = max(120, modelNaturalWidth)
        // A narrow window cannot fit the reasoning control, so it drops out instead
        // of squeezing the model name down to a couple of characters.
        let showReasoning = modelNaturalWidth >= 120

        if isSelfMode {
            directoryPopup.frame = NSRect(
                x: contentX,
                y: headerRowY,
                width: directoryWidth,
                height: headerRowHeight
            )
            modelPopup.frame = NSRect(
                x: contentX + directoryWidth + 8,
                y: headerRowY,
                width: modelWidth,
                height: headerRowHeight
            )
            modelRefreshButton.frame = NSRect(
                x: modelPopup.frame.maxX + refreshGap,
                y: headerRowY + 2,
                width: refreshWidth,
                height: headerRowHeight - 4
            )
            if showReasoning {
                thinkingPopup.frame = NSRect(
                    x: modelRefreshButton.frame.maxX + reasoningGap,
                    y: headerRowY,
                    width: reasoningWidth,
                    height: headerRowHeight
                )
            }
            pidLabel.frame = NSRect(x: pidX, y: headerRowY + 8, width: pidWidth, height: 20)
        } else {
            targetLabel.frame = NSRect(x: contentX - 8, y: headerRowY + 10, width: 150, height: 18)
            let titleX: CGFloat = contentX + 142
            let titleMaxX = width - 14 - clusterWidth - 8 - reasoningWidth - reasoningGap
            terminalTitleLabel.frame = NSRect(
                x: titleX,
                y: headerRowY + 11,
                width: max(60, titleMaxX - titleX),
                height: 16
            )
            if showReasoning {
                thinkingPopup.frame = NSRect(
                    x: titleMaxX + reasoningGap,
                    y: headerRowY,
                    width: reasoningWidth,
                    height: headerRowHeight
                )
            }
        }
        targetLabel.isHidden = isSelfMode || collapseHeader
        terminalTitleLabel.isHidden = isSelfMode || collapseHeader
        directoryPopup.isHidden = !isSelfMode || collapseHeader
        modelPopup.isHidden = mode != .selfHost || collapseHeader
        thinkingPopup.isHidden = collapseHeader || !showReasoning
            || !(mode == .selfHost || mode == .tty)
        modelRefreshButton.isHidden = mode != .selfHost || collapseHeader
        pidLabel.isHidden = mode != .selfHost || collapseHeader
        headerDivider.isHidden = !isSelfMode || collapseHeader
        statusLabel.isHidden = collapseHeader
        closeButton.isHidden = false
        hideButton.isHidden = false
        minimizeButton.isHidden = false

        // The textbox is never visible while collapsed, but it stays in the
        // window (transparent, not hidden) so it remains first responder and
        // the Option/Ctrl/Cmd chords keep working.
        keyTape.alphaValue = isMinimized ? 0 : 1

        // MARK: Sessions row

        let showSessionRow = sessionRow > 0 && !collapseHeader
        sessionIcon.isHidden = !showSessionRow
        sessionLabel.isHidden = !showSessionRow
        sessionPopup.isHidden = !showSessionRow
        newSessionButton.isHidden = !showSessionRow
        parallelSessionsButton.isHidden = !showSessionRow
        if showSessionRow {
            sessionIcon.frame = NSRect(x: 18, y: sessionRowY + 9, width: 18, height: 18)
            sessionLabel.frame = NSRect(x: 42, y: sessionRowY + 9, width: 70, height: 18)
            let plusSize: CGFloat = 34
            // Order after the Sessions popup: "+", then the per-tab parallel toggle, then
            // the IM-only buttons. Hidden ones give their space back.
            syncThreadsButton.isHidden = !activeProfileIsIm
            autoInvestigateButton.isHidden = !activeProfileIsIm
            applyAutoInvestigateButton()
            applyParallelSessionsButton()
            var rightEdge = width - 16
            if activeProfileIsIm {
                autoInvestigateButton.frame = NSRect(
                    x: rightEdge - plusSize,
                    y: sessionRowY,
                    width: plusSize,
                    height: plusSize
                )
                rightEdge = autoInvestigateButton.frame.minX - 6
                syncThreadsButton.frame = NSRect(
                    x: rightEdge - plusSize,
                    y: sessionRowY,
                    width: plusSize,
                    height: plusSize
                )
                rightEdge = syncThreadsButton.frame.minX - 6
            }
            parallelSessionsButton.frame = NSRect(
                x: rightEdge - plusSize,
                y: sessionRowY,
                width: plusSize,
                height: plusSize
            )
            rightEdge = parallelSessionsButton.frame.minX - 6
            newSessionButton.frame = NSRect(
                x: rightEdge - plusSize,
                y: sessionRowY,
                width: plusSize,
                height: plusSize
            )
            let popupX: CGFloat = 116
            sessionPopup.frame = NSRect(
                x: popupX,
                y: sessionRowY,
                width: max(120, newSessionButton.frame.minX - 8 - popupX),
                height: sessionRowHeight
            )
        }

        // MARK: Input card

        keyTape.frame = NSRect(x: 16, y: keyY, width: width - 32, height: keyHeight)

        let buttonSize: CGFloat = 34
        let bottomY = keyTape.bounds.height - buttonSize - 12
        voiceButton.frame = NSRect(x: 16, y: bottomY, width: buttonSize, height: buttonSize)
        imageButton.frame = NSRect(x: 58, y: bottomY, width: buttonSize, height: buttonSize)
        attachButton.frame = NSRect(x: 100, y: bottomY, width: buttonSize, height: buttonSize)
        imageButton.isHidden = mode != .selfHost
        attachButton.isHidden = mode != .selfHost

        let chipAttrs: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .medium)]
        let chipWidth = pendingImages.isEmpty
            ? 0
            : (attachmentChip.title as NSString).size(withAttributes: chipAttrs).width + 24
        attachmentChip.frame = NSRect(x: 144, y: bottomY + 7, width: chipWidth, height: 20)
        attachmentChip.isHidden = pendingImages.isEmpty || mode != .selfHost

        let sendWidth: CGFloat = 108
        sendButton.frame = NSRect(
            x: keyTape.bounds.width - 16 - sendWidth,
            y: bottomY,
            width: sendWidth,
            height: buttonSize
        )
        keyTape.statusRightInset = 16 + sendWidth + 12
        keyTape.needsDisplay = true

        // MARK: Response row

        // Compact view widens the answer panel and its action row to the window edges.
        let responseInset: CGFloat = compactChrome ? 6 : 16
        responseButton.frame = NSRect(x: responseInset, y: responseRowY + 4, width: 118, height: 26)
        responseDivider.frame = NSRect(x: responseInset + 124, y: responseRowY + 8, width: 1, height: 18)

        let responseIcon: CGFloat = 28
        var responseIconX = width - responseInset - responseIcon
        responseExpandButton.frame = NSRect(
            x: responseIconX,
            y: responseRowY + 3,
            width: responseIcon,
            height: responseIcon
        )
        responseIconX -= responseIcon + 4
        responseDownloadButton.frame = NSRect(
            x: responseIconX,
            y: responseRowY + 3,
            width: responseIcon,
            height: responseIcon
        )
        responseIconX -= responseIcon + 4
        responseCopyButton.frame = NSRect(
            x: responseIconX,
            y: responseRowY + 3,
            width: responseIcon,
            height: responseIcon
        )

        let thinkingWidth: CGFloat = 30
        let thinkingX = responseIconX - 12 - thinkingWidth
        thinkingButton.frame = NSRect(
            x: thinkingX,
            y: responseRowY + 3,
            width: thinkingWidth,
            height: 28
        )

        let queryX: CGFloat = responseInset + 136
        let queryWidth = max(120, thinkingX - 8 - queryX)
        queryPopup.frame = NSRect(x: queryX, y: responseRowY, width: queryWidth, height: 34)
        queryPopup.isHidden = isMinimized || isCompact || sessionQueries.isEmpty

        if mode == .selfHost {
            responseWebView.isHidden = true
            for tab in rpcTabs {
                tab.webView.frame = NSRect(
                    x: responseInset,
                    y: panelY,
                    width: width - 2 * responseInset,
                    height: textHeight
                )
                tab.webView.isHidden = isMinimized || !(tab.id == activeRpcTabID && responseExpanded)
            }
        } else {
            responseWebView.frame = NSRect(
                x: responseInset,
                y: panelY,
                width: width - 2 * responseInset,
                height: textHeight
            )
            responseWebView.isHidden = isMinimized || !responseExpanded
        }

        // MARK: Footer (context usage + token rate)

        footerView.isHidden = isMinimized
        footerView.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: Theme.footerHeight
        )

        window.invalidateCursorRects(for: container)
        updateResponseButton()
        updateSendButton()
        updateFooter()

        if commandPalettePanel.isVisible {
            if isMinimized {
                hideCommandPalette()
            } else {
                positionCommandPalette()
            }
        }
        if inlinePickerPanel.isVisible {
            if isMinimized {
                hideInlinePicker(clearText: false)
            } else {
                positionInlinePicker()
            }
        }
    }

    /// Dev-only: inject a prompt into the active tab (PI_OVERLAY_TEST_PROMPT).
    /// Dev-only: trigger the model refresh button (PI_OVERLAY_TEST_REFRESH).
    func refreshModelsForTesting() {
        refreshModels()
    }

    /// Dev-only: exercise the response copy path (PI_OVERLAY_TEST_COPY).
    func copyResponseForTesting() {
        let webView: WKWebView?
        if mode == .selfHost {
            webView = activeRpcTab?.webView
        } else {
            webView = responseWebView
        }
        guard let webView else { return }
        copySelectionFromResponse(webView)
    }

    /// Dev-only: press the thread-sync button, triggered by PI_OVERLAY_TEST_SYNC.
    func syncThreadsForTesting() {
        syncChatThreads()
    }

    /// Switches away from the active profile and back, which is what a first
    /// selection of an IM profile looks like. Dev-only, triggered by
    /// PI_OVERLAY_TEST_PROFILE_SWITCH.
    func switchProfileForTesting(away name: String) {
        let active = activeProfileName
        switchProfile(to: name)
        switchProfile(to: active)
    }

    func sendPromptForTesting(_ text: String) {
        if ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_THINKING"] == "1",
           let tab = activeRpcTab {
            tab.showThinking = true
            applyThinkingButtonState()
            ensureThinkingPanelOpen(tab)
        }
        keyTape.setText(text)
        rawText = text
        sendPrompt()
    }

    /// Dev-only: render the window to a PNG so the theme can be checked
    /// without screen-recording permission. Triggered by PI_OVERLAY_PREVIEW.
    func renderPreview(to path: String) {
        // PI_OVERLAY_PREVIEW_DUMP_HTML writes the generated page (both styles) into
        // the given directory, so a headless harness can drive the real renderer
        // in a real WKWebView — the window bitmap cache does not capture webviews.
        if let dumpDir = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_DUMP_HTML"] {
            try? FileManager.default.createDirectory(
                atPath: dumpDir, withIntermediateDirectories: true
            )
            for style in [ResponseStyle.classic, ResponseStyle.terminal] {
                let html = Self.markdownHTML(style: style)
                try? html.write(
                    to: URL(fileURLWithPath: dumpDir)
                        .appendingPathComponent("page-\(style.rawValue).html"),
                    atomically: true,
                    encoding: .utf8
                )
            }
        }
        let minimized = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_MIN"] == "1"
        isMinimized = minimized
        isCompactView = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_COMPACT_VIEW"] == "1"
        // A tty overlay is already compact by the time the preview runs; resizing
        // it to the full height would render the capsule inside a tall window.
        if !isCompact {
            window.setFrame(
                NSRect(
                    x: 0,
                    y: 0,
                    width: 900,
                    height: minimized ? Theme.tabStripHeight : 695
                ),
                display: true
            )
        }

        rpcTabs = []
        let tab = makeBlankTab()
        tab.directory = URL(fileURLWithPath: NSHomeDirectory() + "/code/pi-overlay-native")
        tab.currentModel = [
            "provider": "ollama-cloud",
            "id": "deepseek-v4.1-flash",
            "name": "DeepSeek V4.1 Flash",
            "contextWindow": 1000000,
        ]
        tab.models = [tab.currentModel!]
        tab.status = .done
        tab.latestAnswerText = """
        The power stage uses a two-phase buck with a 48 V input and a 0.9 V core rail.         Keep the inductor ripple below 30% and give the feedback divider a dedicated         kelvin return.
        """
        tab.responseText = tab.latestAnswerText
        tab.queries = [SessionQuery(
            id: "preview-1",
            prompt: "Lets discuss power supply in this session for our board",
            answer: tab.latestAnswerText
        )]
        tab.rawText = ""
        tab.contextTokens = 60124
        tab.contextWindow = 200000
        tab.tokensPerSecond = 14.2
        // Seed a measured first-token time so the footer's clock is exercised too.
        tab.timeToFirstThinking = 1.24
        tab.timeToFirstText = 3.6
        // Seed a compaction result so the footer's `↓` marker is exercised too.
        tab.compactedBefore = 118000
        tab.compactedAfter = 60124
        // Seed the streamed estimate too, otherwise the processing preview shows
        // the reported rate and never exercises the `≈` path.
        tab.estimatedTokensPerSecond = 11.3
        tab.thinkingLevel = "high"
        tab.thinkingLevels = ["off", "low", "medium", "high"]
        rpcTabs = [tab]
        activeRpcTabID = tab.id
        activeDirectory = tab.directory!
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_MODEL_CHOOSER"] == "1" {
            tab.models = [
                tab.currentModel!,
                [
                    "provider": "ollama-cloud",
                    "id": "glm-5.3",
                    "name": "GLM 5.3",
                    "contextWindow": 131072,
                ],
                [
                    "provider": "alibabacloud-token-plan",
                    "id": "qwen3.8-max",
                    "name": "Qwen3.8 Max",
                    "contextWindow": 1000000,
                ],
            ]
            presentModelChooser()
        }

        let processing = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_PROCESSING"] == "1"
        tab.status = processing ? .processing : .done
        keyTape.setText("")
        keyTape.agentStatus = processing ? .processing : .done
        keyTape.needsDisplay = true

        statusLabel.stringValue = "READY"
        statusLabel.textColor = .systemGreen

        sessionInfos = [PiSessionInfo(
            path: "/preview/session.jsonl",
            name: "Lets discuss power supply in this session for our board",
            preview: nil,
            modified: Date()
        )]
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_SESSION_CHOOSER"] == "1" {
            sessionInfos = [
                PiSessionInfo(
                    path: "/preview/power-stage.jsonl",
                    name: "Power stage review",
                    preview: nil,
                    modified: Date()
                ),
                PiSessionInfo(
                    path: "/preview/parser-refactor.jsonl",
                    name: "Parser refactor",
                    preview: nil,
                    modified: Date().addingTimeInterval(-3600)
                ),
                PiSessionInfo(
                    path: "/preview/lark-thread.jsonl",
                    name: "Lark thread · power supply",
                    preview: nil,
                    modified: Date().addingTimeInterval(-86400)
                ),
            ]
            tab.sessionFile = "/preview/power-stage.jsonl"
            presentSessionChooser()
        }
        sessionQueries = tab.queries
        selectedQueryID = nil

        profiles = [
            OverlayProfile(name: "localllm", tabs: []),
            OverlayProfile(
                name: "Lark · jr · Abdul Mateen",
                tabs: [],
                im: ImAccount(
                    provider: "lark",
                    cliPath: "/opt/homebrew/bin/lark-cli",
                    userID: "ou_9c918415b28295dbb9fe6bf12a098722",
                    userLabel: "Abdul Mateen",
                    appID: "cli_aa0cc4d0a539deef",
                    appName: "jr"
                )
            ),
        ]
        // PI_OVERLAY_PREVIEW_IM=1 renders the IM profile as the active one, which is
        // the only way to see the session row's thread-sync button.
        activeProfileName = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_IM"] == "1"
            ? "Lark · jr · Abdul Mateen"
            : "localllm"
        if activeProfileIsIm {
            previewImStatus = ("Lark 2/2 · 27 ev", true)
        }
        rebuildProfileMenu()
        responseText = tab.responseText
        responseExpanded = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_RESPONSE"] == "1"
        responseUserCollapsed = !responseExpanded
        directoryPopup.title = "📁 pi-overlay-native"
        directoryPopup.toolTip = tab.directory?.path
        pidLabel.stringValue = "pi 6288"
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_ERROR"] == "1" {
            showAssistantFailure(
                "Request timed out after 120s while waiting for the provider.",
                title: "Request failed",
                tab: tab,
                isActive: true
            )
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_COMMANDS"] == "1" {
            tab.commands = [
                PiCommand(json: [
                    "name": "skill:ascii-diagram",
                    "description": "Render ASCII box-drawing diagrams to PNG.",
                    "source": "skill",
                ]),
                PiCommand(json: [
                    "name": "skill:explainer-video",
                    "description": "Write a script and storyboard for a short explainer.",
                    "source": "skill",
                ]),
                PiCommand(json: [
                    "name": "skill:wrapped-video",
                    "description": "Build a Spotify Wrapped style data video.",
                    "source": "skill",
                ]),
                PiCommand(json: [
                    "name": "mcp",
                    "description": "Manage MCP servers: sign in, reconnect, enable or disable.",
                    "source": "extension",
                ]),
            ].compactMap { $0 }
            keyTape.setText("/")
            updateCommandPalette()
            commandPalette.layoutSubtreeIfNeeded()
            if let content = commandPalettePanel.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: path + ".palette.png"))
                }
            }
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_TOOL"] == "1" {
            // A tool call in flight: the response row caption and the thinking
            // panel's tool line are the only places it shows up.
            tab.turnSegments = [
                .thinking("Proxy died at 13:13:52 and restarted at 13:22:10 — an exact match. Checking the journal in that window:"),
                .tool(TurnTool(
                    callID: "preview-1",
                    name: "bash",
                    summary: "ssh -o BatchMode=yes p1965-stg-master 'sudo -n journalctl --since \"2026-12-12 13:13:30\" …'",
                    output: "Dec 12 13:21:35 master-1-1 sshd[1084297]: Accepted publickey for francis from 10.4.0.28 port 46484\nDec 12 13:21:35 master-1-1 systemd[1]: Created slice User Slice of UID 1029.",
                    isError: false,
                    duration: 2.2,
                    startedAt: Date().addingTimeInterval(-30)
                )),
                .thinking("The journal window didn't show the SIGTERM. Search for the stop/kill commands next."),
            ]
            tab.activeTool = ToolActivity(
                callID: "preview",
                name: "bash",
                summary: "ssh -o ConnectTimeout=90 p1965-stg-gw 'bash -s'",
                startedAt: Date().addingTimeInterval(-12)
            )
            tab.turnSegments.append(.tool(TurnTool(
                callID: "preview",
                name: "bash",
                summary: tab.activeTool?.summary ?? "",
                output: "",
                isError: false,
                duration: nil,
                startedAt: Date().addingTimeInterval(-12)
            )))
            tab.status = .processing
            tab.showThinking = true
            keyTape.agentStatus = .processing
            responseExpanded = true
            responseUserCollapsed = false
            tab.responseExpanded = true
            tab.responseUserCollapsed = false
            showIdleStatus()
            updateResponseButton()
            renderTabResponse(tab)
            debugLog("preview tool display=\(displayText(for: tab))")
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_THINKING"] == "1" {
            tab.showThinking = true
            tab.thinkingText = "The user is asking about the power stage. I should cover the two-phase buck, inductor ripple and the feedback divider return."
            tab.queries[0].thinking = tab.thinkingText
            debugLog("preview thinking display=\(displayText(for: tab).prefix(300))")
            responseExpanded = true
            responseUserCollapsed = false
            tab.responseExpanded = true
            tab.responseUserCollapsed = false
            renderTabResponse(tab)
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_COMPACT"] == "1" {
            enterCompact()
        } else if ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW_COMPACT_EXIT"] == "1" {
            enterCompact()
            exitCompact()
        }
        rebuildDirectoryMenu()
        rebuildModelMenu()
        rebuildThinkingMenu()
        rebuildSessionMenu()
        rebuildQueryMenu()
        rebuildTabBar()
        layoutViews()
        updateResponseButton()
        modelPopup.isEnabled = true
        sessionPopup.isEnabled = true
        newSessionButton.isEnabled = true

        let previewEnvironment = ProcessInfo.processInfo.environment
        let previewPickerSuffix: String?
        if previewEnvironment["PI_OVERLAY_PREVIEW_MODEL_CHOOSER"] == "1" {
            previewPickerSuffix = ".model"
        } else if previewEnvironment["PI_OVERLAY_PREVIEW_SESSION_CHOOSER"] == "1" {
            previewPickerSuffix = ".session"
        } else {
            previewPickerSuffix = nil
        }
        if let previewPickerSuffix,
           inlinePickerPanel.isVisible,
           let content = inlinePickerPanel.contentView {
            content.layoutSubtreeIfNeeded()
            if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: path + previewPickerSuffix + ".png"))
                }
            }
        }

        guard let content = window.contentView,
              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            return
        }
        content.cacheDisplay(in: content.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        debugLog("preview rendered to \(path) size=\(rep.pixelsWide)x\(rep.pixelsHigh)")
    }

    private static func appendText(_ base: String, _ addition: String) -> String {
        let add = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        if add.isEmpty { return base }
        if base.isEmpty { return add }
        if add.hasPrefix(base) { return add }
        return base + " " + add
    }

    @objc func toggleVoice() {
        if speech.isListening {
            stopVoice()
            return
        }
        startVoice()
    }

    private func startVoice() {
        if isMinimized { toggleMinimize() }
        statusLabel.stringValue = "MIC PERMISSION"
        statusLabel.textColor = .systemOrange
        updateVoiceButton(listening: true)

        speech.onTranscript = { [weak self] text, final in
            guard let self else { return }

            if final {
                self.voiceBase = Self.appendText(self.voiceBase, text)
                self.voicePartial = ""
                self.rawText = self.voiceBase
                self.keyTape.needsDisplay = true
                self.stopVoice()
                return
            }

            // Keep partial transcription append-only. If the recognizer
            // starts a new chunk instead of extending the current one,
            // commit the previous partial before showing the new chunk.
            if self.voicePartial.isEmpty || text.hasPrefix(self.voicePartial) {
                self.voicePartial = text
            } else {
                self.voiceBase = Self.appendText(self.voiceBase, self.voicePartial)
                self.voicePartial = text
            }

            self.rawText = Self.appendText(self.voiceBase, self.voicePartial)
            self.keyTape.needsDisplay = true
        }

        speech.onError = { [weak self] message in
            guard let self else { return }
            debugLog("speech error: \(message)")
            self.statusLabel.stringValue = "VOICE ERROR"
            self.statusLabel.textColor = .systemRed
            self.stopVoice()
        }

        speech.requestPermissions { [weak self] granted in
            guard let self else { return }
            if !granted {
                self.statusLabel.stringValue = "MIC DENIED"
                self.statusLabel.textColor = .systemRed
                self.updateVoiceButton(listening: false)
                return
            }

            self.voiceBase = self.rawText
            self.voicePartial = ""
            if !self.voiceBase.isEmpty && !self.voiceBase.hasSuffix(" ") {
                self.voiceBase += " "
            }

            self.statusLabel.stringValue = "LISTENING"
            self.statusLabel.textColor = .systemRed
            self.updateVoiceButton(listening: true)
            self.speech.start()
            if !self.speech.isListening {
                self.stopVoice()
            }
        }
    }

    private func stopVoice() {
        speech.stop()
        voicePartial = ""
        updateVoiceButton(listening: false)
        showIdleStatus()
        keyTape.needsDisplay = true
    }

    func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.isEmpty else { return }
        // Insert at the caret, replacing any selection.
        keyTape.insert(cleaned)
        keyTape.needsDisplay = true
    }

    @objc func closeApp() {
        shutdown()
        NSApp.terminate(nil)
    }

    func windowWillClose(_ notification: Notification) {
        shutdown()
    }

    func windowDidResize(_ notification: Notification) {
        // A drag while maximized un-maximizes: the frame no longer matches the
        // rect we set, so the button must stop offering "restore".
        if isMaximized, let rect = maximizedRect, rect != window.frame {
            isMaximized = false
            preMaximizeFrame = nil
            updateMaximizeButton()
        }
        if !isMinimized, !isCompact { expandedHeight = window.frame.height }
        layoutViews()
    }

    func windowDidMove(_ notification: Notification) {
        if commandPalettePanel.isVisible {
            positionCommandPalette()
        }
        if inlinePickerPanel.isVisible {
            positionInlinePicker()
        }
    }

    // MARK: - Prompt box key handling

    /// Cmd chords the overlay owns. Returns true when the chord was consumed;
    /// anything else falls through to the text view (copy, select all, undo…).
    func handlePromptKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        let chars = event.charactersIgnoringModifiers?.lowercased()

        if chars == "q" {
            closeApp()
            return true
        }

        // Cmd+M: collapse to the tab strip / restore.
        if chars == "m" {
            toggleMinimize()
            return true
        }

        // Cmd+V: paste through the clipboard cleaner, at the caret.
        if event.keyCode == 9 {
            pasteFromClipboard()
            return true
        }

        // Cmd+1…9: jump to the Nth tab (RPC self mode).
        if mode == .selfHost, let number = Self.tabNumber(for: event.keyCode) {
            if number <= rpcTabs.count {
                activateRpcTab(rpcTabs[number - 1])
            }
            return true
        }

        return false
    }

    /// Window-level keys for the prompt box. Returns true when the key was
    /// consumed, false to let the text view handle it natively (typing, arrows,
    /// selection, undo, …).
    func handlePromptKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command), handlePromptKeyEquivalent(event) { return true }

        if inlinePickerPanel.isVisible,
           !mods.contains(.command),
           !mods.contains(.control),
           !mods.contains(.option) {
            switch event.keyCode {
            case 126:                       // up
                inlinePicker.moveSelection(-1)
                return true
            case 125:                       // down
                inlinePicker.moveSelection(1)
                return true
            case 48:                        // tab
                if let row = inlinePicker.selectedRow() {
                    acceptInlinePickerRow(row)
                }
                return true
            case 36, 76:                    // return / keypad enter
                if mods.contains(.shift) {
                    hideInlinePicker()
                    return true
                }
                if let row = inlinePicker.selectedRow() {
                    acceptInlinePickerRow(row)
                }
                return true
            case 53:                        // escape
                hideInlinePicker()
                return true
            default:
                break
            }
        }

        if commandPalettePanel.isVisible,
           !mods.contains(.command),
           !mods.contains(.control),
           !mods.contains(.option) {
            switch event.keyCode {
            case 126:                       // up
                commandPalette.moveSelection(-1)
                return true
            case 125:                       // down
                commandPalette.moveSelection(1)
                return true
            case 48:                        // tab
                if let command = commandPalette.selectedCommand() {
                    acceptCommand(command)
                }
                return true
            case 36, 76:                    // return / keypad enter
                if mods.contains(.shift) {
                    hideCommandPalette()
                    return false
                }
                if let command = commandPalette.selectedCommand() {
                    acceptCommand(command)
                }
                return true
            case 53:                        // escape
                hideCommandPalette()
                return true
            default:
                break
            }
        }

        // Ctrl chords.
        if mods.contains(.control) {
            // Ctrl+N: choose a working directory for a pi session (self mode).
            if event.keyCode == 45 || event.charactersIgnoringModifiers?.lowercased() == "n" {
                chooseDirectory()
                return true
            }
            // Ctrl+T / Ctrl+W: new tab / close tab (RPC self mode).
            if mode == .selfHost {
                let chars = event.charactersIgnoringModifiers?.lowercased()
                if event.keyCode == 17 || chars == "t" {
                    openNewTab()
                    return true
                }
                if event.keyCode == 13 || chars == "w" {
                    closeActiveTab()
                    return true
                }
            }
            return false
        }

        // Option+V: start/stop voice input.
        if mods.contains(.option), event.keyCode == 9 {
            toggleVoice()
            return true
        }

        // Escape cancels the running turn (RPC abort, or Escape in a TTY).
        if event.keyCode == 53 {
            if isProcessingActive {
                cancelActiveTurn()
                return true
            }
            return false
        }

        // While collapsed there is no visible textbox, so plain keys are
        // swallowed; the chords above keep working.
        if isMinimized { return true }

        // Return sends the prompt; Shift+Return is a real line break.
        guard event.keyCode == 36 || event.keyCode == 52 || event.keyCode == 76 else {
            return false
        }
        if mods.contains(.shift) { return false }
        sendPrompt()
        return true
    }

    private static func tabNumber(for keyCode: UInt16) -> Int? {
        [
            18: 1, 19: 2, 20: 3, 21: 4, 23: 5,
            22: 6, 26: 7, 28: 8, 25: 9,
        ][Int(keyCode)]
    }

    /// Called by the text box whenever the user edits the prompt.
    func promptTextChanged(_ text: String) {
        if rawText != text { rawText = text }
        if inlinePickerPanel.isVisible {
            updateInlinePickerFilter()
            return
        }
        // Space after `/model` or `/session` is the shortcut for picking the
        // command, so open the inline picker immediately instead of waiting for
        // another Enter.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == .selfHost,
           text.last == " ",
           (trimmed == "/model" || trimmed == "/session" || trimmed == "/sessions") {
            sendPrompt()
            return
        }
        updateCommandPalette()
    }

    /// Sends the pending prompt through the active backend and clears the box
    /// when the send succeeded.
    private func sendPrompt() {
        if speech.isListening {
            stopVoice()
        }
        if inlinePickerPanel.isVisible {
            if let row = inlinePicker.selectedRow() {
                acceptInlinePickerRow(row)
            } else {
                hideInlinePicker()
            }
            return
        }

        // The text view is authoritative for what the user typed.
        let chunk = keyTape.text
        if rawText != chunk { rawText = chunk }

        if isSelfMode, chunk == "/mcp" || chunk.hasPrefix("/mcp ") {
            startMCPCapture()
        }
        if handleSessionNameCommand(chunk) { return }
        if handleReloadCommand(chunk) { return }
        if handleTrustCommand(chunk) { return }
        if handleCompactCommand(chunk) { return }
        if handleSessionCommand(chunk) { return }
        if handleModelCommand(chunk) { return }
        if handleRefreshModelsCommand(chunk) { return }
        if handleThinkingCommand(chunk) { return }
        if handleParallelCommand(chunk) { return }
        if handleNewCommand(chunk) { return }

        // The command handlers above still run while compacting, but nothing else may
        // be sent: pi would abort the summary to take the prompt.
        if mode == .selfHost, let tab = activeRpcTab, tab.isCompacting {
            flashStatus("COMPACTING — CANNOT SEND", tone: .warn)
            return
        }

        var sentOk = true
        if isSelfMode {
            sentOk = sendToActiveSession(chunk)
        } else if mode == .tty, let inj = injector {
            sentOk = inj.inject(chunk + "\r")
        } else if mode == .terminal, let inj = terminalInjector {
            sentOk = inj.sendTerminalScript(chunk)
        } else if mode == .apple, let inj = appleInjector {
            sentOk = inj.sendText(chunk) && inj.sendKey(36)
        }

        if sentOk {
            sentBytes += chunk.utf8.count
            tape.removeAll()
            rawText.removeAll()
        } else {
            statusLabel.stringValue = "SEND ERROR"
            statusLabel.textColor = .systemRed
        }

        keyTape.needsDisplay = true
    }
}

// ---------------------------------------------------------------------------
// App
// ---------------------------------------------------------------------------

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller: OverlayController
    init(controller: OverlayController) { self.controller = controller }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.keyTape.focusTextView()
        controller.keyTape.needsDisplay = true
        controller.startInitialSelfSession()
        controller.prepareInput()
        if let prompt = ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_PROMPT"],
           !prompt.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.controller.sendPromptForTesting(prompt)
            }
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_REFRESH"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.controller.refreshModelsForTesting()
            }
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_COPY"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.controller.copyResponseForTesting()
            }
        }
        if ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_SYNC"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                self.controller.syncThreadsForTesting()
            }
        }
        if let away = ProcessInfo.processInfo.environment["PI_OVERLAY_TEST_PROFILE_SWITCH"],
           !away.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.controller.switchProfileForTesting(away: away)
            }
        }
        controller.installStatusItem()
        controller.setupNotifications()

        // App-level key/flag monitor so we can see if any input actually lands
        // in the overlay even when it’s not first responder.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged], handler: { (event) -> NSEvent? in
            debugLog("monitor event type=\(event.type) code=\(event.keyCode) chars='\(event.characters ?? "")' mods=\(event.modifierFlags)")

            return event
        })
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }
}

func controllingTTY() -> String? {
    let tty = String(cString: ctermid(nil))
    return tty.isEmpty ? nil : tty
}

/// A file shipped with the overlay: `PiOverlay.app/Contents/Resources` when it
/// runs from an app bundle, next to the executable for a bare `make` build.
/// A bare build keeps markdown-it.min.js, the notifier and extension.ts beside
/// the binary, so both layouts have to resolve.
func overlayResourceURL(_ name: String) -> URL? {
    var candidates: [URL] = []
    if let resources = Bundle.main.resourceURL {
        candidates.append(resources.appendingPathComponent(name))
    }
    let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    candidates.append(exeDir.appendingPathComponent(name))
    candidates.append(
        exeDir.deletingLastPathComponent()
            .appendingPathComponent("Resources")
            .appendingPathComponent(name)
    )
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
}

/// `--install-extension` writes only pi's extension entry point; the app stays
/// where it is (normally Applications) and the extension resolves it from there.
enum ExtensionInstaller {
    static func run(extDirOverride: String?) -> Int32 {
        guard let source = overlayResourceURL("extension.ts") else {
            FileHandle.standardError.write(Data(
                "pi-overlay-native: extension.ts not found in the app bundle\n".utf8
            ))
            return 1
        }

        let raw = extDirOverride ?? ProcessInfo.processInfo.environment["PI_OVERLAY_EXT_DIR"]
        let dir: URL
        if let raw, !raw.isEmpty {
            dir = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        } else {
            dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".pi/agent/extensions/tty-overlay")
        }

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let entry = dir.appendingPathComponent("index.ts")
            // removeItem also removes a dangling symlink that fileExists misses.
            try? FileManager.default.removeItem(at: entry)
            do {
                // A symlink keeps the entry point in step with app updates.
                try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: source)
            } catch {
                try FileManager.default.copyItem(at: source, to: entry)
            }
            print("installed pi extension: \(entry.path)")
            print("source: \(source.path)")
            print("next: restart pi (or /reload), then run /overlay")
            return 0
        } catch {
            FileHandle.standardError.write(Data(
                "pi-overlay-native: could not install the extension: \(error.localizedDescription)\n".utf8
            ))
            return 1
        }
    }
}

func parseArgs() -> (Mode, String?, String?, Bool, String?) {
    var mode: Mode = .selfHost
    var ttyPath: String? = nil
    var directory: String? = nil
    var installExtension = false
    var extDir: String? = nil
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg == "-m" || arg == "--mode" {
            if i + 1 < args.count {
                let v = args[i + 1].lowercased()
                if v == "tty" { mode = .tty }
                else if v == "apple" { mode = .apple }
                else if v == "terminal" { mode = .terminal }
                else if v == "self" || v == "self-host" || v == "rpc" { mode = .selfHost }
                else if v == "self-tui" || v == "self-terminal" { mode = .selfTerminal }
                else if v == "dry" { mode = .dry }
                i += 1
            }
        } else if arg == "--tty" {
            if i + 1 < args.count { ttyPath = args[i + 1]; i += 1 }
        } else if arg.hasPrefix("--tty=") {
            ttyPath = String(arg.dropFirst("--tty=".count))
        } else if arg == "--dir" {
            if i + 1 < args.count { directory = args[i + 1]; i += 1 }
        } else if arg.hasPrefix("--dir=") {
            directory = String(arg.dropFirst("--dir=".count))
        } else if arg == "--install-extension" {
            installExtension = true
        } else if arg == "--ext-dir" {
            if i + 1 < args.count { extDir = args[i + 1]; i += 1 }
        } else if arg.hasPrefix("--ext-dir=") {
            extDir = String(arg.dropFirst("--ext-dir=".count))
        }
        i += 1
    }
    return (mode, ttyPath, directory, installExtension, extDir)
}

var (mode, ttyPath, directory, installExtension, extDir) = parseArgs()
if installExtension {
    exit(ExtensionInstaller.run(extDirOverride: extDir))
}
if mode == .tty && (ttyPath == nil || ttyPath?.isEmpty == true) {
    ttyPath = controllingTTY()
}
debugLog("launch mode=\(mode) tty=\(ttyPath ?? "nil") dir=\(directory ?? "nil")")
let app = NSApplication.shared
let controller = OverlayController(mode: mode, ttyPath: ttyPath, directory: directory)
if let preview = ProcessInfo.processInfo.environment["PI_OVERLAY_PREVIEW"], !preview.isEmpty {
    app.setActivationPolicy(.accessory)
    controller.renderPreview(to: preview)
    exit(0)
}
let appDelegate = AppDelegate(controller: controller)
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()