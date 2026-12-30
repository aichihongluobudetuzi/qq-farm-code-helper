import SwiftUI
import UIKit

struct ManualImportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var gids = ""
    @State private var errorText: String?

    private var platform: CapturePlatform { model.settings.capturePlatform }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("手动导入 · \(platform.label)")
                        .font(.system(size: 16, weight: .semibold))

                    Button {
                        if let text = UIPasteboard.general.string { code = text }
                    } label: {
                        Label("从剪贴板粘贴 Code", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(TonalButtonStyle())

                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Code 或登录链接", text: $code, axis: .vertical)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .lineLimit(1...4)
                            ManualCodeCopyButton(input: code)
                            DividerLine()
                            ZStack(alignment: .topLeading) {
                                if gids.isEmpty {
                                    Text("好友 GID（可选，逗号或换行分隔）")
                                        .font(.system(size: 15))
                                        .foregroundStyle(Color(uiColor: .placeholderText))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                                TextEditor(text: $gids)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .frame(minHeight: 110)
                                    .scrollContentBackground(.hidden)
                            }
                        }
                        .padding(16)
                    }

                    ManualFriendCopyPanel(input: gids)

                    if let errorText {
                        Text(errorText)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.danger)
                    }

                    Button {
                        do {
                            try model.manualImport(codeText: code, gidsText: gids)
                            dismiss()
                        } catch {
                            errorText = error.localizedDescription
                        }
                    } label: {
                        Label("导入到本机结果", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(FilledButtonStyle())

                    Text("手动导入只写入本机结果，仍需在结果卡片中确认后推送。只填写好友 GID 时不能新增账号。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("手动导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

private struct ManualCodeCopyButton: View {
    let input: String
    @State private var copied = false

    var body: some View {
        let empty = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                guard !empty else { return }
                UIPasteboard.general.setItems(
                    [["public.utf8-plain-text": input]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
                )
                copied = true
            } label: {
                Label("复制 Code", systemImage: "doc.on.doc")
            }
            .buttonStyle(TonalButtonStyle())
            .disabled(empty)
            .opacity(empty ? 0.45 : 1)
            Text(copied ? "复制成功 · 仅本机可用，60 秒后过期" : "原样复制输入内容，包括完整登录链接。")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
        .onChange(of: input) { _ in copied = false }
    }
}

private struct ManualFriendCopyPanel: View {
    let input: String
    @State private var nickname = ""
    @State private var feedback: String?

    private var ids: [String] {
        input.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init)
    }

    private var name: String {
        nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func copy(_ value: String, label: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true])
        feedback = "复制成功：" + label
    }

    var body: some View {
        let values = ids
        let valid = !values.isEmpty && values.allSatisfy { id in
            id.utf8.allSatisfy { (48...57).contains($0) } && id.contains(where: { $0 != "0" })
        }
        let paired = valid && values.count == 1 && !name.isEmpty
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                TextField("好友昵称（仅用于复制）", text: $nickname)
                    .autocorrectionDisabled()
                Text(valid || input.isEmpty ? "合并复制请填写昵称和一个 GID；仅复制 GID 支持多个，每行一个。" : "请在上方输入有效的数字 GID，用逗号或换行分隔。")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                Button("复制昵称＋GID") {
                    guard paired, let id = values.first else { return }
                    copy(name + " " + id, label: "昵称＋GID")
                }
                .buttonStyle(TonalButtonStyle())
                .disabled(!paired)
                .opacity(paired ? 1 : 0.45)
                Button("仅复制 GID") {
                    guard valid else { return }
                    copy(values.joined(separator: "\n"), label: "GID")
                }
                .buttonStyle(TonalButtonStyle())
                .disabled(!valid)
                .opacity(valid ? 1 : 0.45)
                if let feedback {
                    Text(feedback).font(.footnote).foregroundStyle(.green)
                }
            }
            .padding(16)
        }
        .onChange(of: input) { _ in feedback = nil }
        .onChange(of: nickname) { _ in feedback = nil }
    }
}
