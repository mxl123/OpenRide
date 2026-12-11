import SwiftUI

struct ActivityView: View {
    @Environment(AppStore.self) private var store

    @State private var onlyRealVehicle = false
    @State private var showClearConfirm = false

    private var visibleEvents: [RideEvent] {
        onlyRealVehicle ? store.events.filter { !$0.isDemo } : store.events
    }

    var body: some View {
        NavigationStack {
            Group {
                if visibleEvents.isEmpty {
                    ContentUnavailableView(
                        "暂无活动记录",
                        systemImage: "clock.arrow.circlepath",
                        description: Text(onlyRealVehicle ? "暂未记录实车控车或感应活动。" : "车辆控制、蓝牙感应与演示记录会保存在本机并显示在这里。")
                    )
                } else {
                    List {
                        Section {
                            Picker("筛选", selection: $onlyRealVehicle) {
                                Text("全部").tag(false)
                                Text("仅实车").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        }

                        Section {
                            ForEach(visibleEvents) { event in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: event.symbolName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(event.isDemo ? .purple : Color.accentColor)
                                        .frame(width: 30, height: 30)
                                        .background(
                                            (event.isDemo ? Color.purple : Color.accentColor).opacity(0.12),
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
                                        HStack(spacing: 6) {
                                            if event.isDemo {
                                                Text("演示")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(.purple)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1)
                                                    .background(Color.purple.opacity(0.12), in: Capsule())
                                            }
                                            Text(event.timestamp.formatted(date: .abbreviated, time: .omitted))
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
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
