import SwiftUI

enum ReviewLinks {
    static var websiteHost: String { CloudGatewaySettings.endpoint.host }
    static var website: URL { URL(string: CloudGatewaySettings.endpoint.address + "/")! }
    static var privacy: URL { website.appendingPathComponent("privacy", isDirectory: true) }
    static var support: URL { website.appendingPathComponent("support", isDirectory: true) }
    static let terms = URL(string:"https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let subscriptions = URL(string:"https://apps.apple.com/account/subscriptions")!
}

struct LegalLinks: View {
    @Environment(\.locale) private var locale
    var compact = false
    var body: some View {
        if compact {
            ViewThatFits {
                HStack(spacing:18) { links }
                VStack(spacing:4) { links }
            }.font(.footnote).foregroundStyle(.secondary)
        } else {links}
    }
    @ViewBuilder private var links: some View {
        item("隐私政策","hand.raised",ReviewLinks.privacy)
        item("使用条款","doc.text",ReviewLinks.terms)
        item("支持与联系","questionmark.circle",ReviewLinks.support)
    }
    private func item(_ key:String,_ icon:String,_ url:URL)->some View {
        Link(destination:url){if compact {Text(locale.interfaceText(key)).padding(.vertical,8)} else {Label(locale.interfaceText(key),systemImage:icon)}}
    }
}

struct CloudVoiceConsent:View {
    let account:CloudAccount
    @Environment(\.locale) private var locale
    @AppStorage private var allowed:Bool
    @State private var confirming=false
    static func key(_ account: CloudAccount) -> String {
        // Keep the existing consent preference for the original production account.
        let migrated = account.port == 443 && account.serviceHost == SharkodeService.activeHost
        let endpoint = migrated ? SharkodeService.previousHost : account.serviceAuthority
        return "liveAliyunSpeechConsent.v1." + SentHistory.digest(endpoint + "/" + account.username)
    }
    init(account:CloudAccount){self.account=account;_allowed=AppStorage(wrappedValue:false,Self.key(account))}
    var body:some View {
        Toggle(isOn:Binding(get:{allowed},set:{if $0 {confirming=true}else{allowed=false}})){
            Label(locale.interfaceText("AI语音转文字"),systemImage:"waveform")
        }.alert(locale.interfaceText("AI语音转文字"),isPresented:$confirming){
            Button(locale.interfaceText("允许")){allowed=true}
            Button(locale.interfaceText("取消"),role:.cancel){}
        } message:{Text(locale.interfaceText("按住说话时，录音会通过 Sharkode 实时发送给阿里云（北京）并转换成文字。关闭可撤回同意，仍可使用键盘。"))}
    }
}
