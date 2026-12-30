import SwiftUI
import UIKit
import Combine
import Security
import TDLibFramework

// MARK: - SAMGRAM APP

@main
struct SamGramApp: App {
    @StateObject private var engine = TelegramEngine()
    @StateObject private var style = SGStyle()

    var body: some Scene {
        WindowGroup {
            SGRootView()
                .environmentObject(engine)
                .environmentObject(style)
                .preferredColorScheme(.dark)
        }
    }
}

// MARK: - APPEARANCE STORAGE

@MainActor
final class SGStyle: ObservableObject {
    @Published var accent = UserDefaults.standard.string(forKey: "sg.accent") ?? "Blue" {
        didSet { UserDefaults.standard.set(accent, forKey: "sg.accent") }
    }

    @Published var font = UserDefaults.standard.string(forKey: "sg.font") ?? "Rounded" {
        didSet { UserDefaults.standard.set(font, forKey: "sg.font") }
    }

    @Published var fontSize = UserDefaults.standard.double(forKey: "sg.fontSize") == 0 ? 16.0 : UserDefaults.standard.double(forKey: "sg.fontSize") {
        didSet { UserDefaults.standard.set(fontSize, forKey: "sg.fontSize") }
    }

    @Published var glass = UserDefaults.standard.object(forKey: "sg.glass") as? Bool ?? true {
        didSet { UserDefaults.standard.set(glass, forKey: "sg.glass") }
    }

    @Published var blur = UserDefaults.standard.double(forKey: "sg.blur") == 0 ? 0.75 : UserDefaults.standard.double(forKey: "sg.blur") {
        didSet { UserDefaults.standard.set(blur, forKey: "sg.blur") }
    }

    @Published var radius = UserDefaults.standard.double(forKey: "sg.radius") == 0 ? 25.0 : UserDefaults.standard.double(forKey: "sg.radius") {
        didSet { UserDefaults.standard.set(radius, forKey: "sg.radius") }
    }

    @Published var compact = UserDefaults.standard.bool(forKey: "sg.compact") {
        didSet { UserDefaults.standard.set(compact, forKey: "sg.compact") }
    }

    @Published var animations = UserDefaults.standard.object(forKey: "sg.animations") as? Bool ?? true {
        didSet { UserDefaults.standard.set(animations, forKey: "sg.animations") }
    }

    @Published var bubbles = UserDefaults.standard.object(forKey: "sg.bubbles") as? Bool ?? true {
        didSet { UserDefaults.standard.set(bubbles, forKey: "sg.bubbles") }
    }

    var color: Color {
        switch accent {
        case "Purple": return Color(red: 0.60, green: 0.38, blue: 1)
        case "Pink": return Color(red: 1, green: 0.30, blue: 0.60)
        case "Green": return Color(red: 0.20, green: 0.80, blue: 0.55)
        case "Orange": return Color(red: 1, green: 0.55, blue: 0.20)
        case "Red": return Color(red: 1, green: 0.25, blue: 0.30)
        case "Cyan": return Color(red: 0.20, green: 0.80, blue: 1)
        default: return Color(red: 0.20, green: 0.50, blue: 1)
        }
    }

    var fontDesign: Font.Design {
        switch font {
        case "Serif": return .serif
        case "Monospaced": return .monospaced
        case "Default": return .default
        default: return .rounded
        }
    }

    func reset() {
        accent = "Blue"
        font = "Rounded"
        fontSize = 16
        glass = true
        blur = 0.75
        radius = 25
        compact = false
        animations = true
        bubbles = true
    }
}

// MARK: - TELEGRAM ENGINE

struct SGChat: Identifiable {
    let id: Int64
    var title: String
    var preview: String
    var unread: Int
}

struct SGMessage: Identifiable {
    let id: Int64
    let chatID: Int64
    let text: String
    let outgoing: Bool
}

@MainActor
final class TelegramEngine: ObservableObject {
    @Published var chats: [SGChat] = []
    @Published var messages: [SGMessage] = []
    @Published var authStep = "credentials"
    @Published var status = "Введите API ID и API HASH"
    @Published var ready = false

    private var clientID: Int32 = 0
    private var running = false
    private var apiID: Int32 = 0
    private var apiHash = ""
    private var databasePath = ""
    private var filesPath = ""
    private var activeChat: Int64?

    private let receiver = DispatchQueue(
        label: "com.samgram.tdlib.receiver"
    )

    func sendRequest(_ object: [String: Any]) {
        guard clientID != 0,
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        td_send(clientID, json)
    }

    func start(id: String, hash: String) {
        guard let parsedID = Int32(id), parsedID > 0,
              !hash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status = "Проверь API ID и HASH"
            return
        }

        guard !running else { return }

        apiID = parsedID
        apiHash = hash

        let root = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("SamGram")

        let database = root.appendingPathComponent("database")
        let files = root.appendingPathComponent("files")

        do {
            try FileManager.default.createDirectory(
                at: database,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: files,
                withIntermediateDirectories: true
            )
        } catch {
            status = error.localizedDescription
            return
        }

        databasePath = database.path
        filesPath = files.path

        clientID = td_create_client_id()

        guard clientID != 0 else {
            status = "TDLib client error"
            return
        }

        running = true
        status = "Подключение к Telegram..."

        receiver.async { [weak self] in
            while true {
                guard let self else { return }
                if !self.running { return }

                if let result = td_receive(0.5) {
                    let json = String(cString: result)

                    Task { @MainActor [weak self] in
                        self?.handle(json)
                    }
                }
            }
        }

        sendRequest([
            "@type": "getOption",
            "name": "version"
        ])
    }

    private func databaseKey() -> String {
        let keyName = "SamGramDatabaseKey"

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: keyName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?

        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let value = String(data: data, encoding: .utf8) {
            return value
        }

        let value = UUID().uuidString + UUID().uuidString

        let save: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: keyName,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        SecItemAdd(save as CFDictionary, nil)
        return value
    }

    private func handle(_ json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        switch object["@type"] as? String ?? "" {
        case "updateAuthorizationState":
            if let state = object["authorization_state"] as? [String: Any] {
                handleAuth(state)
            }

        case "updateNewChat":
            if let chat = object["chat"] as? [String: Any] {
                updateChat(chat)
            }

        case "updateChatTitle":
            if let id = object["chat_id"] as? Int64,
               let title = object["title"] as? String,
               let index = chats.firstIndex(where: { $0.id == id }) {
                chats[index].title = title
            }

        case "updateChatLastMessage":
            if let id = object["chat_id"] as? Int64,
               let message = object["last_message"] as? [String: Any],
               let index = chats.firstIndex(where: { $0.id == id }) {
                chats[index].preview = textOf(message)
            }

        case "updateNewMessage":
            if let message = object["message"] as? [String: Any] {
                addMessage(message)
            }

        case "messages":
            if let list = object["messages"] as? [[String: Any]] {
                for item in list.reversed() {
                    addMessage(item)
                }
            }

        case "error":
            status = object["message"] as? String ?? "Telegram error"

        default:
            break
        }
    }

    private func handleAuth(_ state: [String: Any]) {
        switch state["@type"] as? String ?? "" {
        case "authorizationStateWaitTdlibParameters":
            sendRequest([
                "@type": "setTdlibParameters",
                "database_directory": databasePath,
                "files_directory": filesPath,
                "database_encryption_key": databaseKey(),
                "use_file_database": true,
                "use_chat_info_database": true,
                "use_message_database": true,
                "use_secret_chats": true,
                "api_id": apiID,
                "api_hash": apiHash,
                "system_language_code": "en",
                "device_model": "iPhone",
                "system_version": UIDevice.current.systemVersion,
                "application_version": "1.0",
                "enable_storage_optimizer": true,
                "ignore_file_names": false,
                "use_test_dc": false
            ])

        case "authorizationStateWaitEncryptionKey":
            sendRequest([
                "@type": "checkDatabaseEncryptionKey",
                "encryption_key": databaseKey()
            ])

        case "authorizationStateWaitPhoneNumber":
            authStep = "phone"
            status = "Введите номер телефона"

        case "authorizationStateWaitCode":
            authStep = "code"
            status = "Введите код Telegram"

        case "authorizationStateWaitPassword":
            authStep = "password"
            status = "Введите пароль 2FA"

        case "authorizationStateWaitRegistration":
            authStep = "registration"
            status = "Завершите регистрацию"

        case "authorizationStateReady":
            ready = true
            authStep = "ready"
            status = "Подключено"
            loadChats()

        default:
            break
        }
    }

    func submitPhone(_ value: String) {
        sendRequest([
            "@type": "setAuthenticationPhoneNumber",
            "phone_number": value,
            "settings": [
                "@type": "phoneNumberAuthenticationSettings",
                "allow_flash_call": false,
                "is_current_phone_number": true,
                "allow_missed_call": false,
                "allow_sms_retriever_api": false
            ]
        ])
    }

    func submitCode(_ value: String) {
        sendRequest([
            "@type": "checkAuthenticationCode",
            "code": value
        ])
    }

    func submitPassword(_ value: String) {
        sendRequest([
            "@type": "checkAuthenticationPassword",
            "password": value
        ])
    }

    func loadChats() {
        sendRequest([
            "@type": "loadChats",
            "chat_list": ["@type": "chatListMain"],
            "limit": 100
        ])
    }

    private func updateChat(_ object: [String: Any]) {
        guard let id = object["id"] as? Int64 else { return }

        let title = object["title"] as? String ?? "Telegram"
        let preview = (object["last_message"] as? [String: Any]).map(textOf) ?? "Нет сообщений"

        if let index = chats.firstIndex(where: { $0.id == id }) {
            chats[index].title = title
            chats[index].preview = preview
        } else {
            chats.append(
                SGChat(id: id, title: title, preview: preview, unread: 0)
            )
        }
    }

    private func textOf(_ message: [String: Any]) -> String {
        guard let content = message["content"] as? [String: Any] else {
            return "Сообщение"
        }

        switch content["@type"] as? String ?? "" {
        case "messageText":
            let formatted = content["text"] as? [String: Any]
            return formatted?["text"] as? String ?? ""
        case "messagePhoto": return "Фото"
        case "messageVideo": return "Видео"
        case "messageDocument": return "Файл"
        case "messageSticker": return "Стикер"
        case "messageVoiceNote": return "Голосовое сообщение"
        default: return "Медиа"
        }
    }

    private func addMessage(_ object: [String: Any]) {
        guard let id = object["id"] as? Int64,
              let chatID = object["chat_id"] as? Int64 else { return }

        let text = textOf(object)
        let outgoing = object["is_outgoing"] as? Bool ?? false

        if let index = chats.firstIndex(where: { $0.id == chatID }) {
            chats[index].preview = text
        }

        guard activeChat == chatID,
              !messages.contains(where: { $0.id == id }) else { return }

        messages.append(
            SGMessage(
                id: id,
                chatID: chatID,
                text: text,
                outgoing: outgoing
            )
        )
    }

    func openChat(_ id: Int64) {
        activeChat = id
        messages = []

        sendRequest([
            "@type": "getChatHistory",
            "chat_id": id,
            "from_message_id": 0,
            "offset": 0,
            "limit": 50,
            "only_local": false
        ])
    }

    func sendMessage(_ id: Int64, text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        sendRequest([
            "@type": "sendMessage",
            "chat_id": id,
            "input_message_content": [
                "@type": "inputMessageText",
                "text": [
                    "@type": "formattedText",
                    "text": text,
                    "entities": []
                ],
                "clear_draft": false
            ]
        ])
    }
}

// MARK: - ROOT

struct SGRootView: View {
    @EnvironmentObject var engine: TelegramEngine
    @EnvironmentObject var style: SGStyle

    var body: some View {
        ZStack {
            SGBackground()

            if engine.ready {
                SGMainView()
            } else {
                SGLoginView()
            }
        }
        .animation(
            style.animations ? .spring(response: 0.4, dampingFraction: 0.82) : nil,
            value: engine.ready
        )
    }
}

// MARK: - BACKGROUND

struct SGBackground: View {
    @EnvironmentObject var style: SGStyle

    var body: some View {
        ZStack {
            Color(red: 0.025, green: 0.035, blue: 0.075)

            Circle()
                .fill(style.color.opacity(0.24))
                .frame(width: 300, height: 300)
                .blur(radius: 100)
                .offset(x: 150, y: -300)

            Circle()
                .fill(Color.purple.opacity(0.16))
                .frame(width: 280, height: 280)
                .blur(radius: 110)
                .offset(x: -160, y: 250)
        }
        .ignoresSafeArea()
    }
}

// MARK: - GLASS CARD

struct SGGlass<Content: View>: View {
    @EnvironmentObject var style: SGStyle
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background {
                Group {
                    if style.glass {
                        Rectangle().fill(.ultraThinMaterial)
                    } else {
                        Color.white.opacity(0.07)
                    }
                }
                .opacity(style.blur)
            }
            .clipShape(RoundedRectangle(cornerRadius: style.radius))
            .overlay {
                RoundedRectangle(cornerRadius: style.radius)
                    .stroke(.white.opacity(0.12), lineWidth: 1)
            }
    }
}

// MARK: - LOGIN

struct SGLoginView: View {
    @EnvironmentObject var engine: TelegramEngine
    @EnvironmentObject var style: SGStyle

    @State private var apiID = ""
    @State private var apiHash = ""
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 25) {
                Spacer(minLength: 45)

                Image(systemName: "paperplane.fill")
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 105, height: 105)
                    .background(
                        LinearGradient(
                            colors: [style.color, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 32)
                    )
                    .shadow(color: style.color.opacity(0.35), radius: 25)

                VStack(spacing: 7) {
                    Text("SamGram")
                        .font(.system(size: 38, weight: .bold, design: style.fontDesign))

                    Text("A new way to message.")
                        .foregroundStyle(.secondary)
                }

                SGGlass {
                    VStack(spacing: 15) {
                        if engine.authStep == "credentials" {
                            SGInput(title: "Telegram API ID", text: $apiID)
                                .keyboardType(.numberPad)

                            SGInput(title: "Telegram API HASH", text: $apiHash, secure: true)
                        }

                        if engine.authStep == "phone" {
                            SGInput(title: "Номер телефона", text: $phone)
                                .keyboardType(.phonePad)
                        }

                        if engine.authStep == "code" {
                            SGInput(title: "Код Telegram", text: $code)
                                .keyboardType(.numberPad)
                        }

                        if engine.authStep == "password" {
                            SGInput(title: "Пароль 2FA", text: $password, secure: true)
                        }

                        Button(action: submit) {
                            HStack {
                                Text(buttonTitle)
                                Spacer()
                                Image(systemName: "arrow.right")
                            }
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(17)
                            .background(style.color, in: RoundedRectangle(cornerRadius: 17))
                        }
                    }
                    .padding(19)
                }

                Text(engine.status)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Spacer(minLength: 35)
            }
            .padding(.horizontal, 22)
        }
    }

    private var buttonTitle: String {
        switch engine.authStep {
        case "credentials": return "Подключить Telegram"
        case "phone": return "Продолжить"
        case "code": return "Подтвердить код"
        case "password": return "Войти"
        default: return "Продолжить"
        }
    }

    private func submit() {
        switch engine.authStep {
        case "credentials":
            engine.start(id: apiID, hash: apiHash)
        case "phone":
            engine.submitPhone(phone)
        case "code":
            engine.submitCode(code)
        case "password":
            engine.submitPassword(password)
        default:
            break
        }
    }
}

// MARK: - INPUT

struct SGInput: View {
    let title: String
    @Binding var text: String
    var secure = false

    var body: some View {
        Group {
            if secure {
                SecureField(title, text: $text)
            } else {
                TextField(title, text: $text)
            }
        }
        .padding(16)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 15))
        .foregroundStyle(.white)
        .autocorrectionDisabled()
    }
}

// MARK: - MAIN TABS

struct SGMainView: View {
    @EnvironmentObject var style: SGStyle
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            SGChatListView()
                .tabItem {
                    Label("Чаты", systemImage: "bubble.left.and.bubble.right.fill")
                }
                .tag(0)

            SGSettingsView()
                .tabItem {
                    Label("Настройки", systemImage: "slider.horizontal.3")
                }
                .tag(1)
        }
        .tint(style.color)
    }
}

// MARK: - CHAT LIST

struct SGChatListView: View {
    @EnvironmentObject var engine: TelegramEngine
    @EnvironmentObject var style: SGStyle
    @State private var search = ""

    private var filtered: [SGChat] {
        search.isEmpty ? engine.chats :
        engine.chats.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SGBackground()

                VStack(spacing: 18) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("SamGram")
                                .font(.system(size: 34, weight: .bold, design: style.fontDesign))

                            Text("Ваши сообщения")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            engine.loadChats()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 17, weight: .semibold))
                                .padding(14)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)

                        TextField("Поиск чатов", text: $search)
                            .font(.system(size: style.fontSize, design: style.fontDesign))
                    }
                    .padding(15)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))

                    ScrollView {
                        LazyVStack(spacing: style.compact ? 5 : 11) {
                            ForEach(filtered) { chat in
                                NavigationLink {
                                    SGConversationView(chat: chat)
                                } label: {
                                    SGChatRow(chat: chat)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if filtered.isEmpty {
                        Spacer()
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 42))
                            .foregroundStyle(.secondary)

                        Text("Чатов пока нет")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .padding(.horizontal, 17)
                .padding(.top, 12)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

// MARK: - CHAT ROW

struct SGChatRow: View {
    @EnvironmentObject var style: SGStyle
    let chat: SGChat

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [style.color, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 54, height: 54)

                Text(String(chat.title.prefix(1)).uppercased())
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(chat.title)
                    .font(.system(size: style.fontSize, weight: .semibold, design: style.fontDesign))
                    .foregroundStyle(.white)

                Text(chat.preview)
                    .font(.system(size: style.fontSize - 2, design: style.fontDesign))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.35))
        }
        .padding(style.compact ? 9 : 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: style.radius))
        .overlay {
            RoundedRectangle(cornerRadius: style.radius)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
    }
}

// MARK: - CONVERSATION

struct SGConversationView: View {
    @EnvironmentObject var engine: TelegramEngine
    @EnvironmentObject var style: SGStyle

    let chat: SGChat
    @State private var draft = ""

    private var messages: [SGMessage] {
        engine.messages.filter { $0.chatID == chat.id }
    }

    var body: some View {
        ZStack {
            SGBackground()

            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(messages) { message in
                                SGMessageBubble(message: message)
                                    .id(message.id)
                            }
                        }
                        .padding()
                    }
                    .onChange(of: messages.count) {
                        if let last = messages.last {
                            withAnimation {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    TextField("Сообщение...", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.system(size: style.fontSize, design: style.fontDesign))
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))

                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(style.color, in: Circle())
                    }
                }
                .padding(12)
                .background(.ultraThinMaterial)
            }
        }
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            engine.openChat(chat.id)
        }
    }

    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        engine.sendMessage(chat.id, text: text)
        draft = ""
    }
}

// MARK: - MESSAGE BUBBLE

struct SGMessageBubble: View {
    @EnvironmentObject var style: SGStyle
    let message: SGMessage

    var body: some View {
        HStack {
            if message.outgoing { Spacer(minLength: 50) }

            Text(message.text)
                .font(.system(size: style.fontSize, design: style.fontDesign))
                .foregroundStyle(.white)
                .padding(.horizontal, 15)
                .padding(.vertical, 11)
                .background {
                    if style.bubbles {
                        RoundedRectangle(cornerRadius: style.radius)
                            .fill(
                                message.outgoing
                                ? style.color
                                : Color.white.opacity(0.12)
                            )
                    } else {
                        Rectangle()
                            .fill(
                                message.outgoing
                                ? style.color
                                : Color.white.opacity(0.12)
                            )
                    }
                }

            if !message.outgoing { Spacer(minLength: 50) }
        }
    }
}

// MARK: - SETTINGS

struct SGSettingsView: View {
    @EnvironmentObject var style: SGStyle

    var body: some View {
        NavigationStack {
            ZStack {
                SGBackground()

                ScrollView {
                    VStack(spacing: 17) {
                        profileCard
                        appearanceSection
                        fontSection
                        chatSection
                        animationSection
                        resetButton
                    }
                    .padding(17)
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private var profileCard: some View {
        SGGlass {
            HStack(spacing: 15) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 62)
                    .background(
                        LinearGradient(
                            colors: [style.color, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 21)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    Text("SamGram")
                        .font(.system(size: 21, weight: .bold, design: style.fontDesign))

                    Text("Personalization Center")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "sparkles")
                    .foregroundStyle(style.color)
                    .font(.title2)
            }
            .padding(17)
        }
    }

    private var appearanceSection: some View {
        SGSettingsGroup(title: "ОФОРМЛЕНИЕ", icon: "paintbrush.pointed.fill") {
            SGToggleRow(title: "Liquid Glass", subtitle: "Стеклянные поверхности", value: $style.glass)

            VStack(alignment: .leading, spacing: 10) {
                SGRowTitle(title: "Прозрачность", value: "\(Int(style.blur * 100))%")
                Slider(value: $style.blur, in: 0.2...1)
                    .tint(style.color)
            }
            .padding(.vertical, 8)

            VStack(alignment: .leading, spacing: 10) {
                SGRowTitle(title: "Скругление", value: "\(Int(style.radius)) pt")
                Slider(value: $style.radius, in: 8...36)
                    .tint(style.color)
            }
            .padding(.vertical, 8)

            VStack(alignment: .leading, spacing: 11) {
                Text("Акцентный цвет")
                    .font(.system(size: 14, weight: .medium))

                HStack(spacing: 12) {
                    ForEach(["Blue", "Purple", "Pink", "Green", "Orange", "Red", "Cyan"], id: \.self) { name in
                        Button {
                            style.accent = name
                        } label: {
                            Circle()
                                .fill(colorFor(name))
                                .frame(width: 29, height: 29)
                                .overlay {
                                    if style.accent == name {
                                        Circle().stroke(.white, lineWidth: 2).padding(4)
                                    }
                                }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    private var fontSection: some View {
        SGSettingsGroup(title: "ТИПОГРАФИКА", icon: "textformat") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Стиль шрифта")
                    .font(.system(size: 14, weight: .medium))

                Picker("Шрифт", selection: $style.font) {
                    Text("Rounded").tag("Rounded")
                    Text("Default").tag("Default")
                    Text("Serif").tag("Serif")
                    Text("Monospaced").tag("Monospaced")
                }
                .pickerStyle(.menu)
                .tint(style.color)
            }
            .padding(.vertical, 7)

            VStack(alignment: .leading, spacing: 10) {
                SGRowTitle(title: "Размер текста", value: "\(Int(style.fontSize)) pt")
                Slider(value: $style.fontSize, in: 12...24, step: 1)
                    .tint(style.color)
            }
            .padding(.vertical, 7)

            SGGlass {
                Text("Пример оформления SamGram")
                    .font(.system(size: style.fontSize, weight: .medium, design: style.fontDesign))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
    }

    private var chatSection: some View {
        SGSettingsGroup(title: "ЧАТЫ И СООБЩЕНИЯ", icon: "bubble.left.and.bubble.right.fill") {
            SGToggleRow(title: "Компактные чаты", subtitle: "Уменьшить расстояние между строками", value: $style.compact)

            SGToggleRow(title: "Закруглённые сообщения", subtitle: "Скруглённые пузыри", value: $style.bubbles)
        }
    }

    private var animationSection: some View {
        SGSettingsGroup(title: "АНИМАЦИИ", icon: "wand.and.stars") {
            SGToggleRow(title: "Анимации интерфейса", subtitle: "Плавные переходы и эффекты", value: $style.animations)
        }
    }

    private var resetButton: some View {
        Button {
            withAnimation {
                style.reset()
            }
        } label: {
            HStack {
                Image(systemName: "arrow.counterclockwise")
                Text("Сбросить настройки SamGram")
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
            .padding(17)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func colorFor(_ name: String) -> Color {
        switch name {
        case "Purple": return .purple
        case "Pink": return .pink
        case "Green": return .green
        case "Orange": return .orange
        case "Red": return .red
        case "Cyan": return .cyan
        default: return .blue
        }
    }
}

// MARK: - SETTINGS COMPONENTS

struct SGSettingsGroup<Content: View>: View {
    let title: String
    let icon: String
    let content: Content

    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        SGGlass {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 9) {
                    Image(systemName: icon)
                        .foregroundStyle(.white)
                    Text(title)
                        .font(.system(size: 12, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.65))
                }

                Divider().overlay(.white.opacity(0.12))

                content
            }
            .padding(16)
        }
    }
}

struct SGToggleRow: View {
    @EnvironmentObject var style: SGStyle

    let title: String
    let subtitle: String
    @Binding var value: Bool

    var body: some View {
        Toggle(isOn: $value) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .tint(style.color)
    }
}

struct SGRowTitle: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 14, weight: .medium))
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
