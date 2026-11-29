import SwiftUI

@main
struct ParentApp: App {
    var body: some Scene {
        Window("Батя · Родительский контроль", id: "family") {
            FamilyView()
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 900, height: 640)
    }
}

// Use the property wrapper on standalone Command Line Tools, which may omit SwiftUI macro plug-ins.
private typealias ViewState<Value> = SwiftUI.State<Value>

private struct FamilyView: View {
    @AppStorage("projectID") private var project = ""
    @AppStorage("databaseURL") private var databaseURL = ""
    @AppStorage("apiKey") private var apiKey = ""
    @ViewState private var email = ""
    @ViewState private var password = ""
    @ViewState private var connection: Firebase?
    @ViewState private var busy = false
    @ViewState private var failure: String?
    @ViewState private var settingsLoaded = false
    @ViewState private var patterns = ""
    @ViewState private var debug = false
    @ViewState private var saved = FamilySettings()
    @ViewState private var devices: [Device] = []
    @ViewState private var visits: [Visit] = []
    @ViewState private var lastSync: Date?
    @ViewState private var childID = ""
    @ViewState private var childName = ""
    @ViewState private var approval: Device?
    @ViewState private var query = ""

    private var edited: FamilySettings {
        let lines = patterns.components(separatedBy: .newlines).filter { !$0.isEmpty }
        return FamilySettings(patterns: lines, debug: debug)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let connection {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Семейный контроль").font(.title.bold())
                        Text("UID родителя  " + connection.uid).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Обновить") {
                        perform { try await reload(connection) }
                    }
                    Button("Выйти") { signOut() }
                }
                TabView {
                    activity.tabItem { Label("Журнал", systemImage: "clock") }
                    filters(connection).tabItem { Label("Фильтры", systemImage: "line.3.horizontal.decrease.circle") }
                    deviceList(connection).tabItem { Label("Устройства", systemImage: "desktopcomputer") }
                }
                if let lastSync {
                    Text("Обновлено " + lastSync.formatted(date: .abbreviated, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else { signIn }
        }
        .padding(22)
        .disabled(busy)
        .alert("Не удалось выполнить действие", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Закрыть") { failure = nil }
        } message: { Text(failure ?? "") }
        .confirmationDialog("Одобрить удаление расширения?", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }),
                            titleVisibility: .visible, presenting: approval) { device in
            Button("Одобрить для «" + device.name + "»") {
                guard let connection else { return }
                perform {
                    try await connection.approve(device)
                    devices = try await connection.devices()
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("После одобрения администратору нужно вручную снять политику принудительной установки Chrome.")
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Батя", systemImage: "person.2").font(.largeTitle.bold())
            Text("Вход для родителя").font(.title2)
            Form {
                TextField("ID проекта Firebase", text: $project)
                TextField("Web API Key", text: $apiKey)
                TextField("URL Realtime Database", text: $databaseURL, prompt: Text("Из Firebase Console"))
                TextField("Почта родителя", text: $email)
                SecureField("Пароль", text: $password)
            }
            Text("Для региональной базы укажите полный URL. По умолчанию используется база PROJECT-default-rtdb в США.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Войти") {
                    perform {
                        let client = try Firebase(project: trimmed(project), databaseURL: trimmed(databaseURL), apiKey: trimmed(apiKey))
                        try await client.signIn(email: trimmed(email), password: password)
                        password = ""
                        connection = client
                        try await reload(client)
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled([project, apiKey, email, password].contains(where: { $0.isEmpty }))
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .frame(maxWidth: 490)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Поиск по адресу или устройству", text: $query).textFieldStyle(.roundedBorder)
            if visits.isEmpty {
                Text("В журнале пока нет записей. После посещения сайта нажмите «Обновить».")
                    .foregroundStyle(.secondary)
            }
            Table(visits.filter { query.isEmpty || $0.url.localizedCaseInsensitiveContains(query) || $0.device.localizedCaseInsensitiveContains(query) }) {
                TableColumn("Время") { Text($0.date.formatted(date: .abbreviated, time: .standard)) }.width(min: 120, ideal: 155)
                TableColumn("Устройство", value: \.device).width(min: 90, ideal: 120)
                TableColumn("Адрес") { Text($0.url).textSelection(.enabled).help($0.url) }
                TableColumn("Доступ") { Text($0.blocked ? "Заблокирован" : "Разрешён") }.width(110)
            }
            Text("Последние 200 записей каждого устройства.").font(.caption).foregroundStyle(.secondary)
        }.padding()
    }

    private func filters(_ client: Firebase) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Блокировать совпадающие адреса").font(.headline)
            Text("До 100 выражений RE2, по одному на строку. Например, ^https://example\\.org/").foregroundStyle(.secondary)
            TextEditor(text: $patterns).font(.system(.body, design: .monospaced))
                .border(.secondary.opacity(0.4))
            Text("Chrome проверит синтаксис при синхронизации. Если выражение отклонено, подробности появятся в окне расширения.").font(.caption).foregroundStyle(.secondary)
            Toggle("Режим отладки расширения", isOn: $debug)
            HStack {
                Button("Сохранить настройки") {
                    perform {
                        let value = edited
                        guard value.patterns.count <= 100 else { throw AppError("Максимум 100 выражений.") }
                        if let index = value.patterns.firstIndex(where: { !$0.utf8.allSatisfy({ $0 < 128 }) }) {
                            throw AppError("Выражение №\(index + 1) должно состоять из символов ASCII. Для международных доменных имён используйте Punycode.")
                        }
                        try await client.save(settings: value, replacing: saved)
                        saved = value
                    }
                }.disabled(edited == saved)
                if edited != saved {
                    Button("Загрузить из Firebase") {
                        perform { try await loadSettings(client) }
                    }
                    Text("Есть несохранённые изменения").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding().disabled(!settingsLoaded)
    }

    private func deviceList(_ client: Firebase) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Подключить устройство").font(.headline)
            HStack {
                TextField("Firebase UID ребёнка", text: $childID)
                TextField("Имя устройства", text: $childName)
                Button("Добавить") {
                    perform {
                        try await client.register(id: trimmed(childID), name: trimmed(childName))
                        childID = ""
                        childName = ""
                        devices = try await client.devices()
                    }
                }.disabled(trimmed(childID).isEmpty || trimmed(childName).isEmpty)
            }
            if devices.isEmpty { Text("Пока нет подключённых устройств.").foregroundStyle(.secondary) }
            List(devices) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name).font(.headline)
                        Text(device.id).font(.caption.monospaced()).textSelection(.enabled)
                        if device.needsApproval {
                            Text("Запрос на удаление от " + dateString(device.requested))
                        } else if device.approved > 0 {
                            Text("Удаление одобрено " + dateString(device.approved) + ". Администратор может снять политику Chrome.")
                        }
                    }
                    Spacer()
                    if device.needsApproval { Button("Рассмотреть") { approval = device } }
                }.padding(.vertical, 4)
            }
        }.padding()
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch { failure = error.localizedDescription }
        }
    }

    @MainActor private func loadSettings(_ client: Firebase) async throws {
        let remote = try await client.settings()
        saved = remote
        patterns = remote.patterns.joined(separator: "\n")
        debug = remote.debug
        settingsLoaded = true
    }

    @MainActor private func reload(_ client: Firebase) async throws {
        // Keep a parent's unsaved edits when they refresh the activity log.
        if !settingsLoaded || edited == saved {
            try await loadSettings(client)
        }
        devices = try await client.devices()
        var records: [Visit] = []
        for device in devices { records += try await client.visits(device: device) }
        visits = records.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        lastSync = Date()
    }

    private func signOut() {
        connection = nil
        devices = []
        visits = []
        lastSync = nil
        settingsLoaded = false
        patterns = ""
        debug = false
        saved = FamilySettings()
        query = ""
        childID = ""
        childName = ""
        approval = nil
    }

    private func dateString(_ timestamp: Double) -> String {
        Date(timeIntervalSince1970: timestamp / 1000).formatted(date: .abbreviated, time: .standard)
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
