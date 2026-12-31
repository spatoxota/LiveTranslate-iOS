import SwiftUI
import ReplayKit

@main
struct LiveTranslateProbeApp: App {
    @StateObject private var model = ProbeController()
    var body: some Scene {
        WindowGroup { ProbeHome(model: model) }
    }
}

private struct BroadcastButton: UIViewRepresentable {
    let installedExtension: String
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
        v.preferredExtension = installedExtension
        // Do not offer or request microphone capture. iOS owns the sheet and
        // its last selection; microphone samples are discarded unconditionally.
        v.showsMicrophoneButton = false
        v.accessibilityLabel = "Системный выбор трансляции"
        return v
    }
    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {}
}

private struct ProbePreview: UIViewRepresentable {
    let engine: ProbePictureInPicture
    func makeUIView(context: Context) -> ProbeSurface {
        let v = ProbeSurface()
        v.backgroundColor = .black
        engine.attach(v)
        return v
    }
    func updateUIView(_ v: ProbeSurface, context: Context) {}
}

private struct PiPControls: View {
    @ObservedObject var pip: ProbePictureInPicture
    let allowStart: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProbePreview(engine: pip)
                .frame(maxWidth: .infinity)
                .aspectRatio(640.0 / 150.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Тестовая карточка для окна PiP")
            Button(pip.active ? "Закрыть окно PiP" : "Включить окно PiP") {
                if pip.active { pip.stop() } else { pip.start() }
            }
            .disabled(!allowStart && !pip.active)
            .buttonStyle(.bordered)
            Text(pip.status).font(.footnote)
        }
    }
}

private struct ProbeHome: View {
    @ObservedObject var model: ProbeController
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Диагностика, не переводчик").font(.title2.bold())
                    Text("Проверяем, передаёт ли iOS кадры и звук приложения. Не сохраняем ролик, не читаем текст и не отправляем содержимое в сеть. Микрофон не используем.")
                    Text("1. Подготовь проверку").font(.headline)
                    Button("Подготовить сеанс") { model.prepare() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canPrepare)
                    if model.armed, let id = model.extensionID {
                        Text("2. Нажми системную кнопку и подтверди «Начать трансляцию». В Пункте управления микрофон должен быть выключен.")
                        HStack {
                            BroadcastButton(installedExtension: id)
                                .frame(width: 52, height: 52)
                                .background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                            Text("Трансляция экрана").font(.headline)
                        }
                    }
                    Divider()
                    Text(model.heading).font(.headline)
                    Text(model.detail)
                    if !model.line.isEmpty { Text(model.line).font(.footnote.monospacedDigit()) }
                    Divider()
                    Text("3. Открой PiP и переключись на ролик").font(.headline)
                    PiPControls(pip: model.pip, allowStart: model.live)
                    Text("Номер карточки должен меняться прямо поверх ролика. Проверь, что звук не пропал. Буфер с тишиной не означает, что речь удалось получить.")
                        .font(.footnote)
                    Text("Остановка").font(.headline)
                    Text("Нажми системный индикатор трансляции и выбери «Остановить» или используй кнопку записи экрана в Пункте управления. Одно только закрытие окна PiP не останавливает системную трансляцию.")
                }
                .padding()
                .frame(maxWidth: 680)
            }
            .navigationTitle("Проверка перевода")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
