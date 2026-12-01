import SwiftUI

/// The drop-down under the closed notch. Always on black, like the notch it hangs from.
struct AlertView: View {
    var alert: NotchAlert
    var actions: Actions
    var plain: Bool
    @State private var hover = false
    @State private var overClose = false

    var body: some View {
        HStack(spacing: 11) {
            Button(action: actions.openAlert) {
                HStack(spacing: 11) {
                    Image(systemName: alert.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(alert.tint)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                        .background(alert.tint.opacity(0.2), in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(alert.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        if !alert.detail.isEmpty {
                            Text(alert.detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
                        }
                    }
                    .contentTransition(plain ? .identity : .opacity)
                    Spacer(minLength: 0)
                    if !alert.sticky {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(hover ? 0.85 : 0.3)).offset(x: hover ? 2 : 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(alert.tab.title)")
            if alert.sticky {
                Button(action: actions.dismissAlert) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(overClose ? 1 : 0.65))
                        .frame(width: 24, height: 24).background(.white.opacity(overClose ? 0.22 : 0.11), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { overClose = $0 }
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .frame(width: 396, height: 58)
        .padding(.bottom, 2)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(hover ? 0.07 : 0)).padding(.horizontal, 5).padding(.bottom, 6)
        }
        .onHover { h in withAnimation(.snappy(duration: 0.2)) { hover = h } }
        .animation(plain ? nil : .snappy, value: alert)
    }
}
