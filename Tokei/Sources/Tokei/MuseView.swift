import SwiftUI

struct MuseUsageHint: View {
    var enabled = false

    var body: some View {
        Group {
            if enabled {
                Label(L("已自动统计 Token 和速度，仅保存在本机"), systemImage: "checkmark.circle")
            } else {
                Text(L("在 Muse 主聊天发送一次 /usage on，即可自动统计 Token 和速度。"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: Theme.fontSize(10)))
        .foregroundStyle(Theme.tSecondary)
    }
}
