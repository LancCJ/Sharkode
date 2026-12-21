import Foundation
import SwiftUI

struct CloudGatewayEndpoint: Equatable {
    let host: String
    let port: UInt16
    let address: String
}

enum CloudGatewaySettings {
    static let storageKey = "cloudGatewayAddress"
    static let defaultAddress = "https://cloud.lanccyan.cn:8443"

    static var address: String {
        get { UserDefaults.standard.string(forKey: storageKey) ?? defaultAddress }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }

    static var endpoint: CloudGatewayEndpoint {
        (try? parse(address)) ?? (try! parse(defaultAddress))
    }

    static func parse(_ value: String) throws -> CloudGatewayEndpoint {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = raw.contains("://") ? raw : "https://" + raw
        guard var parts = URLComponents(string: candidate),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.query == nil, parts.fragment == nil,
              let port = UInt16(exactly: parts.port ?? 443), port > 0 else {
            throw LinkError("请输入 HTTPS 网关域名，可包含端口，例如 https://cloud.example.com:8443。")
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.port = port == 443 ? nil : Int(port)
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        guard let address = parts.string else { throw LinkError("网关地址无效。") }
        return CloudGatewayEndpoint(host: host, port: port, address: address)
    }

    @discardableResult
    static func save(_ value: String) throws -> CloudGatewayEndpoint {
        let endpoint = try parse(value)
        address = endpoint.address
        return endpoint
    }

    static func check(_ value: String) async throws -> Int {
        let endpoint = try parse(value)
        guard let url = URL(string: endpoint.address + "/health") else {
            throw LinkError("网关地址无效。")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpMethod = "GET"
        let session = URLSession(configuration: .ephemeral, delegate: CloudGatewayNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LinkError("网关未返回有效响应。")
        }
        return http.statusCode
    }
}

private final class CloudGatewayNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudGatewayInlineEditor: View {
    @Environment(\.locale) private var locale
    @State private var draft = CloudGatewaySettings.address
    @State private var checking = false
    @State private var message = ""
    @State private var succeeded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $draft)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
                #endif
                .accessibilityIdentifier("cloud-gateway-address")
            Text(locale.interfaceText("作为此客户端的默认网关。已有账号和配对码继续使用各自保存的网关地址。"))
                .font(.footnote).foregroundStyle(.secondary)
            if !message.isEmpty {
                Text(locale.interfaceText(message))
                    .font(.footnote)
                    .foregroundStyle(succeeded ? .green : .red)
                    .accessibilityIdentifier("cloud-gateway-check-result")
            }
            HStack {
                Spacer(minLength: 0)
                Button {
                    Task { await checkGateway() }
                } label: {
                    if checking { ProgressView().controlSize(.small) }
                    else { Text(locale.interfaceText("检测")) }
                }
                .disabled(checking)
                .accessibilityIdentifier("test-cloud-gateway")
                Button(locale.interfaceText("保存"), action: saveGateway)
                    .accessibilityIdentifier("save-cloud-gateway")
            }
        }
        .padding(.vertical, 4)
        .onChange(of: draft) { _, _ in message = "" }
    }

    @MainActor private func checkGateway() async {
        guard !checking else { return }
        checking = true
        message = ""
        defer { checking = false }
        do {
            let status = try await CloudGatewaySettings.check(draft)
            succeeded = status == 204
            message = succeeded
                ? locale.interfaceText("连接正常。")
                : locale.interfaceText("检测失败（HTTP %@）。", String(status))
        } catch {
            succeeded = false
            message = locale.interfaceText(error.localizedDescription)
        }
    }

    private func saveGateway() {
        do {
            let endpoint = try CloudGatewaySettings.save(draft)
            draft = endpoint.address
            message = ""
        } catch {
            succeeded = false
            message = locale.interfaceText(error.localizedDescription)
        }
    }
}
