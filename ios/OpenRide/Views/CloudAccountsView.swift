import OpenRideCore
import SwiftUI

struct CloudAccountsView: View {
    @Environment(AppStore.self) private var store
    let onBindVehicle: (String) -> Void

    @State private var selectedBrand: VehicleBrand = .aima
    @State private var showLoginSheet = false
    @State private var showLogoutConfirm = false
    @State private var showBindingSheet = false

    private var account: CloudAccountState {
        store.cloudAccounts[selectedBrand] ?? CloudAccountState()
    }

    var body: some View {
        Form {
            Section {
                Picker("官方账号", selection: $selectedBrand) {
                    ForEach(VehicleBrand.allCases) { brand in
                        Text(brand.cloudTitle).tag(brand)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                RideSummary(symbol: account.loggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                            title: selectedBrand.cloudTitle,
                            detail: account.loggedIn ? account.accountDisplay : "登录后自动同步车辆与蓝牙钥匙",
                            color: account.loggedIn ? .rideGreen : .rideBlue)
                if account.loggedIn {
                    Button {
                        Task { await store.syncCloudVehicles(brand: selectedBrand, refresh: true) }
                    } label: {
                        HStack {
                            Label("同步车辆与钥匙", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if account.busy { ProgressView() }
                        }
                    }
                    .disabled(account.busy)

                    Button {
                        store.cancelCloudBinding(brand: selectedBrand)
                        showBindingSheet = true
                    } label: {
                        Label("查询新车辆绑定信息", systemImage: "plus.circle")
                    }
                    .disabled(account.busy)
                } else {
                    Button {
                        showLoginSheet = true
                    } label: {
                        HStack {
                            Text("登录或注册").fontWeight(.semibold)
                            if account.busy { ProgressView() }
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(account.busy)
                }

                if let error = account.errorMessage {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else if let info = account.infoMessage {
                    Label(info, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Color.rideDetail)
                }
            }

            if !account.vehicles.isEmpty {
                Section("已同步车辆（\(account.vehicles.count)）") {
                    ForEach(account.vehicles) { grant in
                        CloudVehicleRow(
                            brand: selectedBrand,
                            grant: grant,
                            selectedProtocol: account.selectedProtocols[grant.id] ?? grant.credentials?.vehicleProtocol,
                            onChooseProtocol: { proto in
                                store.chooseCloudProtocol(brand: selectedBrand, grantId: grant.id, protocol: proto)
                            },
                            onSelectOrPair: {
                                if let saved = store.vehicles.first(where: { $0.id == grant.macAddress || $0.macAddress == grant.macAddress }) {
                                    store.selectVehicle(saved.id)
                                    if saved.peripheralIdentifier == nil {
                                        onBindVehicle(saved.id)
                                    } else {
                                        store.showToast("已切换到「\(saved.name)」")
                                    }
                                }
                            }
                        )
                    }
                }
            }
            if account.loggedIn {
                Section {
                    Button(role: .destructive) { showLogoutConfirm = true } label: {
                        Label("退出\(selectedBrand.cloudTitle)", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(account.busy)
                } footer: {
                    Text("退出账号后，仍可离线使用已保存的本机钥匙。")
                }
            } else {
                Section {
                    RideSummary(symbol: "lock.shield", title: "离线使用",
                                detail: "同步后，钥匙加密保存在本机。退出账号也能继续使用。")
                }
            }
        }
        .navigationTitle("官方账号同步")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLoginSheet) {
            CloudLoginSheet(brand: selectedBrand)
        }
        .sheet(isPresented: $showBindingSheet) {
            CloudBindingQuerySheet(brand: selectedBrand)
        }
        .confirmationDialog("退出\(selectedBrand.cloudTitle)？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出账号", role: .destructive) {
                store.logoutCloud(brand: selectedBrand)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后将清除本机保存的登录令牌，已同步的车辆钥匙仍可继续离线使用。")
        }
    }
}

private struct CloudVehicleRow: View {
    @Environment(AppStore.self) private var store
    let brand: VehicleBrand
    let grant: CloudVehicleGrant
    let selectedProtocol: VehicleProtocol?
    let onChooseProtocol: (VehicleProtocol) -> Void
    let onSelectOrPair: () -> Void

    private var localVehicle: SavedVehicle? {
        store.vehicles.first { $0.id == grant.macAddress || $0.macAddress == grant.macAddress }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(grant.name)
                        .font(.headline)
                    if !grant.macAddress.isEmpty {
                        Text(grant.macAddress)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color.rideDetail)
                    }
                }
                Spacer()
                if localVehicle?.id == store.settings.selectedVehicleId && localVehicle?.peripheralIdentifier != nil {
                    Text("当前车辆")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            if let reason = grant.unavailableReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Label("钥匙已加密保存在本机", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(Color.rideGreen)
            }

            if grant.availableProtocols.count > 1 {
                Picker("蓝牙协议", selection: Binding(
                    get: { selectedProtocol ?? grant.availableProtocols[0] },
                    set: { onChooseProtocol($0) }
                )) {
                    ForEach(grant.availableProtocols) { proto in
                        Text(proto.displayName).tag(proto)
                    }
                }
                .pickerStyle(.menu)
            } else if let proto = selectedProtocol {
                Text("协议：\(proto.displayName)")
                    .font(.caption)
                    .foregroundStyle(Color.rideDetail)
            }

            if !grant.macAddress.isEmpty && grant.unavailableReason == nil {
                Button(action: onSelectOrPair) {
                    Text(localVehicle?.peripheralIdentifier == nil ? "关联蓝牙并设为当前车辆" : "切换到此车辆")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CloudLoginSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let brand: VehicleBrand

    private enum Field: Hashable {
        case phone
        case code
        case password
    }

    @State private var phone: String = ""
    @State private var code: String = ""
    @State private var password: String = ""
    @State private var isRegistration: Bool = false
    @State private var countdownSeconds: Int = 0
    @FocusState private var focusedField: Field?

    private var account: CloudAccountState {
        store.cloudAccounts[brand] ?? CloudAccountState()
    }

    private var normalizedPhone: String {
        CloudMacNormalizer.normalizeChinaPhone(phone)
    }

    private var trimmedCode: String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSendCode: Bool {
        !account.busy && countdownSeconds == 0 && CloudMacNormalizer.isValidChinaPhone(normalizedPhone)
    }

    private var canSubmit: Bool {
        !account.busy
            && CloudMacNormalizer.isValidChinaPhone(normalizedPhone)
            && !trimmedCode.isEmpty
            && (!isRegistration || !password.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("操作", selection: $isRegistration) {
                        Text("登录").tag(false)
                        Text("注册").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(account.busy)
                }
                Section {
                    TextField("11 位中国大陆手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .focused($focusedField, equals: .phone)
                        .onChange(of: phone) { _, newValue in
                            let cleaned = CloudMacNormalizer.normalizeChinaPhone(newValue)
                            let limited = cleaned.count > 11 ? String(cleaned.prefix(11)) : cleaned
                            if limited != newValue {
                                phone = limited
                            }
                        }

                    HStack {
                        TextField("短信验证码", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focusedField, equals: .code)
                            .onChange(of: code) { _, newValue in
                                let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                if cleaned != newValue {
                                    code = cleaned
                                }
                            }

                        Button(countdownSeconds > 0 ? "\(countdownSeconds)s" : "获取验证码") {
                            let targetPhone = normalizedPhone
                            focusedField = .code
                            Task {
                                await store.sendCloudCode(brand: brand, phone: targetPhone, isRegistration: isRegistration)
                                if store.cloudAccounts[brand]?.captchaChallenge != nil {
                                    focusedField = nil
                                } else {
                                    try? await Task.sleep(for: .milliseconds(50))
                                    focusedField = .code
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canSendCode)
                    }

                    if isRegistration {
                        SecureField("设置账号密码（仅用于本次注册）", text: $password)
                            .textContentType(.newPassword)
                            .focused($focusedField, equals: .password)
                    }
                } header: {
                    Text(isRegistration ? "注册\(brand.cloudTitle)账号" : "短信验证码登录")
                } footer: {
                    Text("不保存短信验证码与注册密码，登录令牌将加密保存在系统钥匙串中。")
                }

                if let error = account.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } else if let info = account.infoMessage {
                    Section {
                        Text(info)
                            .font(.footnote)
                            .foregroundStyle(Color.rideDetail)
                    }
                }

                Section {
                    Button {
                        let targetPhone = normalizedPhone
                        let targetCode = trimmedCode
                        focusedField = nil
                        Task {
                            if isRegistration {
                                await store.registerCloud(brand: brand, phone: targetPhone, code: targetCode, password: password)
                            } else {
                                await store.loginCloud(brand: brand, phone: targetPhone, code: targetCode)
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if account.busy {
                                ProgressView()
                            } else {
                                Text(isRegistration ? "提交注册" : "登录并同步车辆")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canSubmit)
                }
            }
            .navigationTitle(brand.cloudTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .sheet(item: Binding(
                get: { store.cloudAccounts[brand]?.captchaChallenge },
                set: { if $0 == nil { store.cancelCloudCaptcha(brand: brand) } }
            )) { _ in
                NavigationStack {
                    CaptchaWebView { verifyParam, done in
                        Task {
                            let ok = await store.submitCloudCaptcha(brand: brand, verifyParam: verifyParam)
                            done(ok)
                            if ok {
                                focusedField = .code
                            }
                        }
                    }
                    .navigationTitle("安全验证")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("取消") { store.cancelCloudCaptcha(brand: brand) }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .onChange(of: account.loggedIn) { _, loggedIn in
                if loggedIn { dismiss() }
            }
            .onChange(of: account.registrationCompleted) { _, completed in
                if completed {
                    isRegistration = false
                    password = ""
                    code = ""
                }
            }
            .task(id: account.codeRetryAt) {
                while !Task.isCancelled, let retryAt = account.codeRetryAt {
                    let remain = Int(ceil(retryAt.timeIntervalSinceNow))
                    if remain <= 0 { break }
                    countdownSeconds = remain
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
                if !Task.isCancelled { countdownSeconds = 0 }
            }
        }
    }
}

private struct CloudBindingQuerySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let brand: VehicleBrand
    @State private var code: String = ""

    private var account: CloudAccountState {
        store.cloudAccounts[brand] ?? CloudAccountState()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(brand == .yadea ? "车辆蓝牙 MAC 地址（AA:BB:CC:DD:EE:FF）" : "车辆激活码", text: $code)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)

                    Button {
                        Task { await store.prepareCloudBinding(brand: brand, code: code) }
                    } label: {
                        HStack {
                            Text("查询车辆信息")
                            Spacer()
                            if account.busy { ProgressView() }
                        }
                    }
                    .disabled(account.busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if let plan = account.bindingPlan {
                    Section("查询结果") {
                        LabeledContent("车辆名称", value: plan.name)
                        if !plan.macAddress.isEmpty {
                            LabeledContent("蓝牙地址", value: plan.macAddress)
                        }
                        if let vin = plan.vin {
                            LabeledContent("车架号", value: vin)
                        }
                        if plan.credentials != nil {
                            Label("已获取出厂密钥 K0，可在车辆旁完成蓝牙配对", systemImage: "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(Color.rideGreen)
                        }
                    }
                }

                if let error = account.errorMessage {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("查询车辆绑定信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        store.cancelCloudBinding(brand: brand)
                        dismiss()
                    }
                }
            }
        }
    }
}
