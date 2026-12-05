import SwiftUI

struct DiagLogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var log = DiagLog.shared
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Group {
                if log.lines.isEmpty {
                    ContentUnavailableView("暂无日志", systemImage: "doc.text.magnifyingglass",
                                           description: Text("尝试登录或收发消息后，这里会记录每一步的状态码，方便排查问题。"))
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(log.lines) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(line.date, format: .dateTime.hour().minute().second())
                                            .foregroundStyle(.secondary)
                                        Text(line.text)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .font(.caption.monospaced())
                                    .id(line.id)
                                }
                                Color.clear.frame(height: 1).id("end")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                        .onAppear { proxy.scrollTo("end") }
                        .onChange(of: log.lines.count) { _, _ in
                            withAnimation { proxy.scrollTo("end") }
                        }
                    }
                }
            }
            .navigationTitle("诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = log.plainText
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    }
                    ShareLink(item: log.plainText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button("清空", systemImage: "trash", role: .destructive) { log.clear() }
                }
            }
        }
    }
}
