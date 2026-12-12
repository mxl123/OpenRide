import SwiftUI

struct ActivityView: View {
    @Environment(AppStore.self) private var store

    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if store.events.isEmpty {
                    ContentUnavailableView(
                        "暂无活动记录",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("车辆控制与蓝牙感应记录会保存在本机并显示在这里。")
                    )
                } else {
                    List {
                        Section {
                            ForEach(store.events) { event in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: event.symbolName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 30, height: 30)
                                        .background(
                                            Color.accentColor.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(event.title)
                                                .font(.body.weight(.medium))
                                            Spacer()
                                            Text(event.timestamp, style: .time)
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(event.detail)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        Text(event.timestamp.formatted(date: .abbreviated, time: .omitted))
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("活动")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if !store.events.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清除", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog("清除全部活动记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除记录", role: .destructive) {
                    store.clearHistory()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("本机保存的活动历史将被永久删除，不影响车辆钥匙与设置。")
            }
        }
    }
}
