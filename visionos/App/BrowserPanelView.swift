// The browser panel's SwiftUI content, shown as a RealityView attachment: a slim title bar (Back, the page
// title, Keyboard, Reload, Close) over the live web view, sized to `state.browser` (width × height metres).
// Tapping the title types a new address or search on the panel's keyboard (BrowserKeyboardView, shown under
// the page); the Keyboard button shows or hides that keyboard, which also comes up by itself for page fields.

import RoomCore
import SwiftUI
import WebKit

struct BrowserPanelView: View {
    @Environment(AppModel.self) private var model
    @PhysicalMetric(from: .meters) private var pointsPerMetre = 1.0

    var body: some View {
        let b = model.state?.browser
        let web = model.browserWeb
        let w = (b?.width ?? Browser.defaultWidth) * pointsPerMetre
        let h = (b?.height ?? Browser.defaultHeight) * pointsPerMetre
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { web.goBack() } label: { Image(systemName: "chevron.backward") }
                    .disabled(!web.canGoBack)
                    .accessibilityLabel("Back")
                Button { web.editAddress() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: web.address == nil ? "globe" : "magnifyingglass").foregroundStyle(.secondary)
                        addressText(web)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(web.address == nil ? "Address: \(title(web)). Tap to type an address or search"
                                                       : "Typing an address or search; tap to cancel")
                if web.isLoading { ProgressView().controlSize(.small) }
                Button { web.toggleKeyboard() } label: {
                    Label(web.keyboardShown ? "Hide keyboard" : "Keyboard",
                          systemImage: web.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard")
                }
                .accessibilityLabel(web.keyboardShown ? "Hide keyboard" : "Show keyboard")
                Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload")
                Button(role: .destructive) { model.send(.browserClose) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Close browser")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 20)
            .frame(height: 56)
            WebViewHost(webView: web.webView)
        }
        .frame(width: w, height: h)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 24))
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .opacity(b == nil ? 0 : 1)
    }

    /// The page title, or the address being typed (its text shown selected until the first key replaces it).
    @ViewBuilder private func addressText(_ web: BrowserWebController) -> some View {
        if let d = web.address {
            HStack(spacing: 0) {
                Text(d.text.isEmpty ? " " : d.text)
                    .padding(.horizontal, d.selected ? 4 : 0)
                    .background(d.selected ? Color.blue.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 4))
                if !d.selected { Rectangle().fill(.blue).frame(width: 3, height: 28) }
                if d.text.isEmpty { Text("Search or enter address").foregroundStyle(.secondary) }
            }
            .font(.title3).lineLimit(1).truncationMode(.head)
        } else {
            Text(title(web)).font(.title3).lineLimit(1).truncationMode(.tail)
        }
    }

    private func title(_ web: BrowserWebController) -> String {
        if !web.pageTitle.isEmpty { return web.pageTitle }
        if let host = URL(string: web.pageURL)?.host { return host }
        return "Loading…"
    }
}

/// Hosts the app's single web view (moved between hosts, never recreated, so the page survives).
private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        attach(to: v)
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        if webView.superview !== v { attach(to: v) }
    }

    private func attach(to v: UIView) {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            webView.topAnchor.constraint(equalTo: v.topAnchor),
            webView.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
    }
}
