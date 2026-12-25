import AppKit
import SwiftUI

struct SessionDirectorySettings: View {
    let refresh: () -> Void
    @State private var expanded = false
    @State private var tool = "pi"
    @State private var directories: [String: [String]] = [:]
    @State private var issue: String?

    private var current: [String] { directories[tool] ?? [] }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L("额外读取本机的会话日志，计入对应卡片。移除目录会保留历史统计。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.tSecondary)
                Picker(L("自定义日志目录"), selection: $tool) {
                    Text("Pi").tag("pi")
                    Text("Qoder CLI").tag("qodercli")
                    Text("Qoder CN").tag("qodercli_cn")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: tool) { _ in issue = nil }
                ForEach(current, id: \.self) { path in
                    HStack(spacing: 6) {
                        Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).help(path)
                        Spacer(minLength: 0)
                        Button { save(current.filter { $0 != path }) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("移除目录"))
                        .help(L("移除目录"))
                    }
                }
                Button(action: select) {
                    Label(L("添加目录"), systemImage: "folder.badge.plus")
                }
                .disabled(current.count >= 8)
                if let issue {
                    Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 5)
            .onAppear { directories = SyncManager.sessionDirectories() }
        } label: {
            Label(L("自定义日志目录"), systemImage: "folder")
        }
        .font(.system(size: Theme.fontSize(10)))
        .controlSize(.small)
    }

    private func select() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = L("添加目录")
        guard panel.runModal() == .OK, let selected = panel.url, selected.isFileURL else { return }
        let path = selected.resolvingSymlinksInPath().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let known = directories.values.joined().map { ($0 as NSString).expandingTildeInPath }
        guard path != "/", path != home, !home.hasPrefix(path + "/"),
              !known.contains(path) else {
            issue = L("请选择未添加过的会话子目录。")
            return
        }
        save(current + [path])
    }

    private func save(_ paths: [String]) {
        guard SyncManager.setSessionDirectories(paths, for: tool) else {
            issue = L("无法保存日志目录，请检查本机配置文件。")
            return
        }
        directories[tool] = paths
        issue = nil
        refresh()
    }
}
