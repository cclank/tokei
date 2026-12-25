import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Clipboard and system share sheet only. Never write a temporary file, include
/// the caption, or give a service a handle to the view or its underlying data.
enum AnnualImageTransfer {
    static func png(_ image: CGImage) -> Data? {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? bytes as Data : nil
    }

    @MainActor
    static func copy(_ png: Data, to board: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard !png.isEmpty, item.setData(png, forType: .png) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }
}

@MainActor
private final class AnnualSharePresenter: NSObject, ObservableObject, NSSharingServicePickerDelegate {
    weak var anchor: NSView?
    private var picker: NSSharingServicePicker?

    func show(_ image: CGImage) -> Bool {
        guard let view = anchor, view.window?.isVisible == true else { return false }
        let sheet = NSSharingServicePicker(items: [NSImage(cgImage: image, size: .zero)])
        picker = sheet
        sheet.delegate = self
        sheet.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        return true
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                                          didChoose service: NSSharingService?) {
        let id = ObjectIdentifier(sharingServicePicker)
        Task { @MainActor in
            if let picker, ObjectIdentifier(picker) == id { self.picker = nil }
        }
    }
}

private struct AnnualShareAnchor: NSViewRepresentable {
    let presenter: AnnualSharePresenter
    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> NSView {
        let view = Anchor()
        presenter.anchor = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { presenter.anchor = nsView }
}

/// Each pair has one image scope. Its trailing button opens the system
/// share picker for exactly the same PNG as the adjacent copy button.
struct AnnualShareActions<More: View>: View {
    var offscreen = false
    let pause: () -> Void
    let report: (String) -> Void
    // Single receipts also publish a TIFF representation for native editors.
    var copyPage: (@MainActor () -> Bool)? = nil
    @ViewBuilder let more: () -> More
    let render: @MainActor (_ wholeYear: Bool) async -> CGImage?

    private enum Action {
        case copyPage, sharePage, copyLong, shareLong
        var wholeYear: Bool { self == .copyLong || self == .shareLong }
        var copies: Bool { self == .copyPage || self == .copyLong }
    }
    @State private var work: Task<Void, Never>?
    @State private var pending: Action?
    @StateObject private var presenter = AnnualSharePresenter()

    var body: some View {
        HStack(spacing: 8) {
            pair(long: false)
            pair(long: true)
            if offscreen {
                moreIcon
            } else {
                Menu(content: more) { moreIcon }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("更多操作")).help(L("更多操作"))
            }
        }
        .frame(height: 30)
        .background { if !offscreen { AnnualShareAnchor(presenter: presenter) } }
        .disabled(work != nil)
        .onDisappear {
            work?.cancel()
            work = nil
            pending = nil
        }
    }

    @ViewBuilder private func glyph(_ symbol: String, for action: Action) -> some View {
        if pending == action {
            ProgressView().controlSize(.small).frame(width: 14, height: 14)
        } else {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
        }
    }

    private var moreIcon: some View {
        Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white.opacity(0.83)).frame(width: 32, height: 30)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
    }

    private func pair(long: Bool) -> some View {
        let copy: Action = long ? .copyLong : .copyPage
        let share: Action = long ? .shareLong : .sharePage
        let title = long ? L("复制长图") : L("复制单图")
        let shareTitle = long ? L("分享长图") : L("分享此页")
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 0) {
            Button { start(copy) } label: {
                HStack(spacing: 5) {
                    glyph(long ? "rectangle.portrait.on.rectangle.portrait" : "doc.on.doc", for: copy)
                    Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.72)
                }
                .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle())
            }
            .keyboardShortcut("c", modifiers: long ? [.command, .shift] : .command)
            .help(title)
            Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 14)
            Button { start(share) } label: {
                glyph("square.and.arrow.up", for: share).frame(width: 34, height: 30).contentShape(Rectangle())
            }
            .accessibilityLabel(shareTitle).help(shareTitle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(long ? Color(red: 0.16, green: 0.10, blue: 0.06) : Color.white)
        .background(shape.fill(long ? Color(red: 1, green: 0.83, blue: 0.65) : .white.opacity(0.09)))
        .overlay(shape.stroke(.white.opacity(0.14), lineWidth: 0.7).allowsHitTesting(false))
    }

    private func start(_ action: Action) {
        guard work == nil, !offscreen else { return }
        pause()
        pending = action
        work = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    pending = nil
                    work = nil
                }
            }
            guard !Task.isCancelled else { return }
            if action == .copyPage, let copyPage {
                report(copyPage() ? L("已复制图片") : L("图片没能复制"))
                return
            }
            let image = await render(action.wholeYear)
            guard !Task.isCancelled else { return }
            guard let image else { report(L("图片生成失败")); return }
            if action.copies {
                let png = await Task.detached(priority: .userInitiated) { AnnualImageTransfer.png(image) }.value
                guard !Task.isCancelled else { return }
                let success = action.wholeYear ? L("已复制长图") : L("已复制图片")
                report(png.map { AnnualImageTransfer.copy($0) } == true ? success : L("图片没能复制"))
            } else if !presenter.show(image) {
                report(L("分享失败"))
            }
        }
    }
}
