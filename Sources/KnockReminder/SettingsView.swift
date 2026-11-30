import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 快捷预设模板
private struct ReminderPreset: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let intervalMin: Int
}

private let kPresets: [ReminderPreset] = [
    ReminderPreset(title: "喝水", message: "起来喝口水吧,一次 200ml 就够!", intervalMin: 45),
    ReminderPreset(title: "提肛", message: "提肛运动:收紧 3 秒,放松 3 秒,做 10 次~", intervalMin: 60),
    ReminderPreset(title: "起身活动", message: "坐太久啦,站起来伸个懒腰。", intervalMin: 90),
    ReminderPreset(title: "护眼", message: "看看 6 米外的地方,20 秒。", intervalMin: 20),
    ReminderPreset(title: "坐直", message: "背挺直,肩膀放松!", intervalMin: 30),
]

/// 主设置界面（原生 SwiftUI）
struct SettingsView: View {
    @ObservedObject var store: ConfigStore
    var onTestReminder: (ReminderItem) -> Void

    @State private var editingDraft: ReminderItem?
    @State private var isCreatingNew = false

    private let accent = Color(red: 1.0, green: 0.48, blue: 0.18)

    var body: some View {
        VStack(spacing: 0) {
            // 顶部品牌栏
            HStack(spacing: 12) {
                if let url = store.builtinCharacters.first?.thumbURL, let img = NSImage(contentsOf: url) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 40, height: 40)
                        .background(Color(red: 0.90, green: 0.95, blue: 1.0))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Text("👊")
                        .font(.system(size: 32))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("敲屏提醒")
                        .font(.system(size: 20, weight: .bold))
                    Text("到点了，它会来敲你的屏幕（macOS 原生版）")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Toggle("暂停所有提醒", isOn: Binding(
                    get: { store.settings.paused },
                    set: { newVal in
                        let old = store.settings.paused
                        store.settings.paused = newVal
                        store.save(previousPaused: old)
                    }
                ))
                .toggleStyle(.switch)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // 提醒事项区
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("提醒事项")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                            Button("+ 新建提醒") {
                                isCreatingNew = true
                                editingDraft = ReminderItem(
                                    id: "", title: "", message: "",
                                    character: ConfigStore.defaultCharacterID,
                                    mode: .interval, intervalMin: 45, times: [], enabled: true
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accent)
                        }

                        if store.reminders.isEmpty {
                            Text("还没有提醒，点右上角「新建提醒」")
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                                .background(Color(nsColor: .controlBackgroundColor))
                                .cornerRadius(12)
                        } else {
                            VStack(spacing: 8) {
                                ForEach(store.reminders) { item in
                                    ReminderCardRow(
                                        item: item,
                                        thumbImage: thumbnailImage(for: item.character),
                                        onTest: { onTestReminder(item) },
                                        onEdit: {
                                            isCreatingNew = false
                                            editingDraft = item
                                        },
                                        onToggle: { enabled in
                                            let oldList = store.reminders
                                            if let idx = store.reminders.firstIndex(where: { $0.id == item.id }) {
                                                store.reminders[idx].enabled = enabled
                                                store.save(previousReminders: oldList)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }

                    // 通用设置区
                    VStack(alignment: .leading, spacing: 10) {
                        Text("通用设置")
                            .font(.system(size: 15, weight: .semibold))

                        VStack(spacing: 0) {
                            settingRow(title: "活跃时段", subtitle: "间隔型提醒只在这个时段内敲") {
                                HStack(spacing: 6) {
                                    TimePickerField(hmText: bindingSetting(\.activeStart))
                                    Text("至").foregroundColor(.secondary)
                                    TimePickerField(hmText: bindingSetting(\.activeEnd))
                                }
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "只在工作日提醒", subtitle: nil) {
                                Toggle("", isOn: bindingSetting(\.weekdaysOnly))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "敲击声音", subtitle: nil) {
                                HStack(spacing: 12) {
                                    Toggle("", isOn: bindingSetting(\.sound))
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                    Slider(value: bindingSetting(\.volume), in: 0...1, step: 0.05)
                                        .frame(width: 120)
                                        .disabled(!store.settings.sound)
                                }
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "提醒时压暗背景", subtitle: "更醒目") {
                                Toggle("", isOn: bindingSetting(\.dim))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "形象大小", subtitle: "调小更精致清晰") {
                                HStack(spacing: 10) {
                                    Slider(value: bindingSetting(\.scale), in: 0.3...1.2, step: 0.05)
                                        .frame(width: 140)
                                    Text("\(Int((store.settings.scale * 100).rounded()))%")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundColor(.secondary)
                                        .frame(width: 38, alignment: .trailing)
                                }
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "自动收起", subtitle: "0 表示一直敲到你点掉为止") {
                                HStack(spacing: 6) {
                                    TextField("", value: bindingSetting(\.autoCloseSec), format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 68)
                                        .multilineTextAlignment(.trailing)
                                    Text("秒").foregroundColor(.secondary)
                                }
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "「稍后再敲」间隔", subtitle: nil) {
                                HStack(spacing: 6) {
                                    TextField("", value: bindingSetting(\.snoozeMin), format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 68)
                                        .multilineTextAlignment(.trailing)
                                    Text("分钟").foregroundColor(.secondary)
                                }
                            }
                            Divider().padding(.leading, 14)

                            settingRow(title: "开机自动启动", subtitle: nil) {
                                Toggle("", isOn: Binding(
                                    get: { store.settings.openAtLogin },
                                    set: { newVal in
                                        let old = store.settings.openAtLogin
                                        store.settings.openAtLogin = newVal
                                        store.save(previousOpenAtLogin: old)
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                        }
                        .background(Color(nsColor: .controlBackgroundColor))
                        .cornerRadius(12)

                        Text("关掉这个窗口后程序仍在后台运行，可从顶部菜单栏的橙色小圆点重新打开或退出。")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(.top, 2)
                    }
                }
                .padding(24)
            }
        }
        .frame(minWidth: 640, minHeight: 560)
        .sheet(item: $editingDraft) { draft in
            ReminderEditorSheet(
                store: store,
                initialItem: draft,
                isNew: isCreatingNew,
                onTest: onTestReminder,
                onSave: { saved in
                    let oldList = store.reminders
                    if isCreatingNew {
                        store.reminders.append(saved)
                    } else if let idx = store.reminders.firstIndex(where: { $0.id == saved.id }) {
                        store.reminders[idx] = saved
                    }
                    store.save(previousReminders: oldList)
                    editingDraft = nil
                },
                onDelete: { id in
                    let oldList = store.reminders
                    store.reminders.removeAll { $0.id == id }
                    store.save(previousReminders: oldList)
                    editingDraft = nil
                },
                onCancel: {
                    editingDraft = nil
                }
            )
        }
    }

    private func bindingSetting<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { store.settings[keyPath: keyPath] },
            set: { newVal in
                store.settings[keyPath: keyPath] = newVal
                store.save()
            }
        )
    }

    private func settingRow<Content: View>(title: String, subtitle: String?, @ViewBuilder control: () -> Content) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                if let sub = subtitle {
                    Text(sub).font(.system(size: 11.5)).foregroundColor(.secondary)
                }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func thumbnailImage(for charID: String) -> NSImage? {
        if let custom = store.customCharacters.first(where: { $0.id == charID }) {
            return NSImage(contentsOfFile: custom.file)
        }
        if let builtin = store.builtinCharacters.first(where: { $0.id == charID }) ?? store.builtinCharacters.first {
            return NSImage(contentsOf: builtin.thumbURL)
        }
        return nil
    }
}

/// 单条提醒卡片
private struct ReminderCardRow: View {
    let item: ReminderItem
    let thumbImage: NSImage?
    let onTest: () -> Void
    let onEdit: () -> Void
    let onToggle: (Bool) -> Void

    private var scheduleText: String {
        if item.mode == .times {
            return item.times.isEmpty ? "还没设时间" : "每天 " + item.times.joined(separator: "、")
        }
        return "每 \(item.intervalMin) 分钟"
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let img = thumbImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Text("👊").font(.system(size: 22))
                }
            }
            .frame(width: 44, height: 44)
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 14.5, weight: .semibold))
                Text(item.message.isEmpty ? scheduleText : "\(scheduleText) · \(item.message)")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("试一下", action: onTest)
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button("编辑", action: onEdit)
                .buttonStyle(.bordered)
                .controlSize(.small)

            Toggle("", isOn: Binding(get: { item.enabled }, set: onToggle))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(12)
        .opacity(item.enabled ? 1.0 : 0.58)
    }
}

/// 简易 HH:mm 时间输入组件
private struct TimePickerField: View {
    @Binding var hmText: String

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                let parts = hmText.split(separator: ":").compactMap { Int($0) }
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                comps.hour = parts.count == 2 ? parts[0] : 9
                comps.minute = parts.count == 2 ? parts[1] : 0
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { newDate in
                let cal = Calendar.current
                hmText = String(format: "%02d:%02d", cal.component(.hour, from: newDate), cal.component(.minute, from: newDate))
            }
        )
    }

    var body: some View {
        DatePicker("", selection: dateBinding, displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.field)
            .frame(width: 78)
    }
}

/// 新建 / 编辑提醒弹窗
private struct ReminderEditorSheet: View {
    @ObservedObject var store: ConfigStore
    @State var draft: ReminderItem
    let isNew: Bool
    let onTest: (ReminderItem) -> Void
    let onSave: (ReminderItem) -> Void
    let onDelete: (String) -> Void
    let onCancel: () -> Void

    @State private var newTimeText = "12:00"
    @State private var deleteArmed = false

    private let accent = Color(red: 1.0, green: 0.48, blue: 0.18)

    init(
        store: ConfigStore,
        initialItem: ReminderItem,
        isNew: Bool,
        onTest: @escaping (ReminderItem) -> Void,
        onSave: @escaping (ReminderItem) -> Void,
        onDelete: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.store = store
        self._draft = State(initialValue: initialItem)
        self.isNew = isNew
        self.onTest = onTest
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "新建提醒" : "编辑提醒")
                .font(.system(size: 18, weight: .bold))

            if isNew {
                HStack(spacing: 6) {
                    ForEach(kPresets) { preset in
                        Button(preset.title) {
                            draft.title = preset.title
                            draft.message = preset.message
                            draft.intervalMin = preset.intervalMin
                            draft.mode = .interval
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("名称").font(.system(size: 12.5, weight: .medium)).foregroundColor(.secondary)
                TextField("比如：喝水", text: $draft.title)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("提醒语").font(.system(size: 12.5, weight: .medium)).foregroundColor(.secondary)
                TextField("形象敲屏时说的话", text: $draft.message)
                    .textFieldStyle(.roundedBorder)
            }

            // 形象选择
            VStack(alignment: .leading, spacing: 6) {
                Text("形象").font(.system(size: 12.5, weight: .medium)).foregroundColor(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.builtinCharacters, id: \.id) { c in
                            characterTile(id: c.id, name: c.name, image: NSImage(contentsOf: c.thumbURL), removable: false)
                        }
                        ForEach(store.customCharacters) { c in
                            characterTile(id: c.id, name: c.name, image: NSImage(contentsOfFile: c.file), removable: true)
                        }
                        Button(action: pickCustomImage) {
                            VStack(spacing: 4) {
                                Text("＋").font(.system(size: 20, weight: .medium))
                                Text("上传图片").font(.system(size: 11))
                            }
                            .frame(width: 68, height: 72)
                            .background(Color.secondary.opacity(0.08))
                            .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 提醒方式
            VStack(alignment: .leading, spacing: 8) {
                Text("提醒方式").font(.system(size: 12.5, weight: .medium)).foregroundColor(.secondary)
                Picker("", selection: $draft.mode) {
                    Text("每隔一段时间").tag(ReminderMode.interval)
                    Text("每天固定时间").tag(ReminderMode.times)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if draft.mode == .interval {
                    HStack(spacing: 8) {
                        Text("每")
                        TextField("", value: $draft.intervalMin, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                        Text("分钟")
                        Spacer()
                        ForEach([20, 30, 45, 60, 90], id: \.self) { m in
                            Button("\(m)") { draft.intervalMin = m }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if draft.times.isEmpty {
                            Text("还没有时间点").font(.system(size: 12)).foregroundColor(.secondary)
                        } else {
                            HStack(spacing: 6) {
                                ForEach(draft.times, id: \.self) { t in
                                    HStack(spacing: 4) {
                                        Text(t).font(.system(size: 12).monospacedDigit())
                                        Button("×") {
                                            draft.times.removeAll { $0 == t }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.secondary.opacity(0.14))
                                    .cornerRadius(6)
                                }
                            }
                        }
                        HStack {
                            TimePickerField(hmText: $newTimeText)
                            Button("添加") {
                                if !draft.times.contains(newTimeText) {
                                    draft.times = (draft.times + [newTimeText]).sorted()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

            Divider()

            HStack {
                if !isNew {
                    Button(deleteArmed ? "再点一次确认删除" : "删除", role: .destructive) {
                        if deleteArmed {
                            onDelete(draft.id)
                        } else {
                            deleteArmed = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { deleteArmed = false }
                        }
                    }
                    .foregroundColor(.red)
                }
                Spacer()
                Button("试一下") { onTest(draft) }
                Button("取消", action: onCancel)
                Button("保存") {
                    var toSave = draft
                    if toSave.mode == .times && toSave.times.isEmpty {
                        toSave.times = [newTimeText]
                    }
                    onSave(ConfigStore.sanitizeReminder(toSave))
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func characterTile(id: String, name: String, image: NSImage?, removable: Bool) -> some View {
        let selected = draft.character == id
        return ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                if let img = image {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Text(name)
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .frame(width: 68, height: 72)
            .background(selected ? accent.opacity(0.14) : Color.secondary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(selected ? accent : Color.clear, lineWidth: 2)
            )
            .cornerRadius(10)
            .onTapGesture { draft.character = id }

            if removable {
                Button("×") {
                    store.removeCustomCharacter(id: id)
                    if draft.character == id { draft.character = ConfigStore.defaultCharacterID }
                }
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)
                .background(Color.black.opacity(0.55))
                .clipShape(Circle())
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
            }
        }
    }

    private func pickCustomImage() {
        let panel = NSOpenPanel()
        panel.title = "选择形象图片（推荐透明背景 PNG / GIF）"
        panel.allowedContentTypes = [.png, .gif, .webP, .jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            if let imported = store.importCustomCharacter(from: url) {
                draft.character = imported.id
            }
        }
    }
}
