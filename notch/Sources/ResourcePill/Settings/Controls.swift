import SwiftUI

// Drawn here because macOS greys its own controls out in a window that is not active, and the notch never is.

struct NotchToggle: ToggleStyle {
    @Environment(\.theme) private var theme
    @Environment(\.plainMotion) private var plain
    func makeBody(configuration c: Configuration) -> some View {
        Button { withAnimation(plain ? nil : .spring(duration: 0.28, bounce: 0.25)) { c.isOn.toggle() } } label: {
            HStack(spacing: 10) {
                c.label
                Spacer(minLength: 8)
                Capsule().fill(c.isOn ? theme.accent : theme.text.opacity(0.18))
                    .frame(width: 36, height: 21)
                    .overlay(alignment: c.isOn ? .trailing : .leading) {
                        Circle().fill(c.isOn ? theme.onAccent : .white).shadow(color: .black.opacity(0.2), radius: 1.5, y: 1).padding(2.5)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(c.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Segments with a sliding highlight.
struct PillPicker<V: Hashable>: View {
    var options: [(V, String)]
    @Binding var value: V
    @Namespace private var space
    @Environment(\.theme) private var theme
    @Environment(\.plainMotion) private var plain
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { v, title in
                Button { withAnimation(plain ? nil : .spring(duration: 0.32, bounce: 0.2)) { value = v } } label: {
                    Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(value == v ? theme.onAccent : theme.secondary)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background { if value == v { Capsule().fill(theme.accent).matchedGeometryEffect(id: "pill", in: space) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == v ? .isSelected : [])
            }
        }
        .padding(2)
        .background(theme.text.opacity(0.08), in: Capsule())
    }
}

struct NotchSlider: View {
    var label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var text: (Double) -> String
    @State private var dragging = false
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 12) {
            GeometryReader { g in
                let w = g.size.width - 16, t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.text.opacity(0.13)).frame(height: 5)
                    Capsule().fill(theme.accent).frame(width: 8 + w * t, height: 5)
                    Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .overlay(Circle().strokeBorder(.black.opacity(0.08)))
                        .frame(width: 16, height: 16).scaleEffect(dragging ? 1.15 : 1).offset(x: w * t)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { d in
                        dragging = true
                        let raw = range.lowerBound + (range.upperBound - range.lowerBound) * min(max((d.location.x - 8) / w, 0), 1)
                        let v = (raw / step).rounded() * step
                        if v != value { value = min(max(v, range.lowerBound), range.upperBound) }
                    }
                    .onEnded { _ in dragging = false })
            }
            .frame(height: 22)
            Text(text(value)).font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(theme.secondary).frame(width: 52, alignment: .trailing)
        }
        .animation(.snappy(duration: 0.15), value: dragging)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(text(value))
        .accessibilityAdjustableAction { d in value = min(max(value + (d == .increment ? step : -step), range.lowerBound), range.upperBound) }
    }
}

/// A card of rows.
struct SettingsCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty { Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary).padding(.leading, 4).padding(.bottom, 6).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 11) { content }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity).tile()
        }
    }
}

struct SettingsRow<Content: View>: View {
    var title: String
    var note = ""
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 12) {
            RowText(title: title, note: note)
            Spacer(minLength: 8)
            content
        }
        .frame(minHeight: 26)
    }
}

struct RowText: View {
    var title: String
    var note = ""
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(theme.text)
            if !note.isEmpty { Text(note).font(.system(size: 10.5)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct ToggleRow: View {
    var title: String
    var note = ""
    @Binding var on: Bool
    var body: some View {
        Toggle(isOn: $on) { RowText(title: title, note: note) }.toggleStyle(NotchToggle()).frame(minHeight: 26)
    }
}
