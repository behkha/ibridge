import SwiftUI

/// Approved "Status first" widget (design/mockups/F4-Features.html, section 5): the small one is the status column alone;
/// the medium one adds the three newest feed items. Margins and background come from WidgetKit (or the in-app demo frame).
struct StatusWidgetView: View {
    var snapshot: WidgetSnapshot?
    var medium: Bool
    var now: Date

    var body: some View {
        if let s = snapshot {
            if medium {
                HStack(spacing: 14) {
                    StatusColumn(s: s, now: now).frame(width: 118)
                    VStack(alignment: .leading, spacing: Font.isPersian ? 5 : 7) {
                        ForEach(Array(s.items.prefix(3).enumerated()), id: \.offset) { _, item in WidgetRow(item: item) }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                StatusColumn(s: s, now: now)
            }
        } else {
            // No shared container, or not paired: nothing to show that would be true.
            VStack(alignment: .leading, spacing: 6) {
                LinkGlyph(linked: false, color: Palette.secondary)
                Spacer(minLength: 0)
                Text("Open iBridge").font(.app(16, .semibold)).foregroundStyle(Palette.ink)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

/// Link glyph, the phone's name, linked or out of reach, battery with a thin meter.
private struct StatusColumn: View {
    var s: WidgetSnapshot
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LinkGlyph(linked: s.linked, color: s.linked ? Palette.linked : Palette.secondary)
                Spacer(minLength: 0)
                if s.stale(at: now) {
                    Text("as of \(Fmt.time(s.written))").font(.app(11)).foregroundStyle(Palette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(s.name).font(.app(16, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text(state).font(.app(13, .semibold)).foregroundStyle(s.linked ? Palette.linked : Palette.away).lineLimit(2)
            }
            if let b = s.battery {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        Text(Fmt.battery(b))
                        if s.linked && s.charging { Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold)) }
                    }
                    .font(.app(13, .semibold)).foregroundStyle(Palette.ink)
                    ProgressFill(value: min(max(Double(b) / 100, 0), 1), color: s.linked ? Palette.linked : Palette.secondary, round: 2)
                        .frame(height: 4)
                        .background((s.linked ? Palette.linkedCardInk : Palette.ink).opacity(0.16))
                        .clipShape(Capsule())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var state: String {
        if s.linked { return String(localized: "Linked") }
        guard let since = s.since else { return String(localized: "Out of reach") }
        return String(localized: "Out of reach since \(Fmt.when(since))")
    }
}

/// One feed item: tinted glyph circle, name, one line, time; a missed call's name in red.
private struct WidgetRow: View {
    var item: WidgetSnapshot.Item

    var body: some View {
        HStack(spacing: 8) {
            ActivityGlyph(kind: item.kind, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).font(.app(13, .semibold)).foregroundStyle(item.kind == .missed ? Palette.missed : Palette.ink)
                Text(item.line).font(.app(12)).foregroundStyle(Palette.preview)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Fmt.when(item.ts)).tabularDigits().font(.app(12)).foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
