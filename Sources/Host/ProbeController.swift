import SwiftUI
import Combine
import Foundation

@MainActor
final class ProbeController: ObservableObject {
    @Published private(set) var heading = "Проверка не начата"
    @Published private(set) var detail = "Подготовь сеанс, затем включи трансляцию."
    @Published private(set) var preview = ["ТЕСТ · без перевода", "Ожидаем расширение"]
    @Published private(set) var armed = false
    @Published private(set) var live = false
    @Published private(set) var canPrepare = true
    @Published private(set) var line = ""
    let pip = ProbePictureInPicture()
    let extensionID: String?
    private var store: ProbeStore?
    private var arm: ProbeArm?
    private var timer: AnyCancellable?
    private var lastTick = 0
    private var didReceive = false

    init() {
        extensionID = Self.broadcastID()
        do {
            let s = try ProbeStore()
            store = s
            if let a = try? s.arm(), let p = try? s.pulse(), p.isFrom(a, now: ProbeStore.now) {
                let age = ProbeStore.now - p.sent
                if p.phase == .stopped { s.clearFinished(a) }
                else if age <= ProbeStore.freshness {
                    arm = a; armed = true
                }
            }
            if extensionID == nil {
                canPrepare = false; heading = "Расширение не найдено"
                detail = "Переустанови приложение, сохранив Broadcast Extension."
            }
        } catch {
            canPrepare = false; heading = "Нет доступа к общей группе"
            detail = "Проверь установку с расширением. До исправления запуск недоступен."
        }
        timer = Timer.publish(every: 0.45, on: .main, in: .common)
            .autoconnect().sink { [weak self] _ in self?.poll() }
    }

    private static func broadcastID() -> String? {
        guard let dir = Bundle.main.builtInPlugInsURL,
              let entries = try? FileManager.default.contentsOfDirectory(at: dir,
                      includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        let ids: [String] = entries.compactMap { url in
            guard url.pathExtension == "appex", let b = Bundle(url: url),
                  let e = b.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
                  e["NSExtensionPointIdentifier"] as? String == "com.apple.broadcast-services-upload" else { return nil }
            return b.bundleIdentifier // Actual installed identifier, not the build-time constant.
        }
        return ids.count == 1 ? ids[0] : nil
    }

    func prepare() {
        guard let s = store, extensionID != nil, canPrepare else { return }
        do {
            let a = try s.prepare()
            arm = a; armed = true; canPrepare = false; lastTick = 0; didReceive = false; line = ""
            display("Сеанс подготовлен", "В течение двух минут нажми системную кнопку трансляции. Микрофон оставь выключенным.",
                    ["ТЕСТ · без перевода", "Ждём Start Broadcast"], live: false)
        } catch {
            heading = "Не удалось подготовить сеанс"
            detail = (error as? ProbeError)?.errorDescription ?? "Проверь общую группу и разблокируй iPhone."
        }
    }

    private func poll() {
        guard let s = store, let a = arm else { return }
        let now = ProbeStore.now
        guard let p = try? s.pulse(), p.isFrom(a, now: now), p.tick >= lastTick else {
            if didReceive {
                lost()
            } else if !a.isFresh(at: now) {
                arm = nil; armed = false; canPrepare = true; line = ""
                display("Срок ожидания истёк", "Подготовь новый сеанс.",
                        ["ТЕСТ · нет сеанса", "Данные не получены"], live: false)
            }
            return
        }
        let age = now - p.sent
        if p.phase == .stopped {
            s.clearFinished(a); arm = nil; armed = false; canPrepare = true; line = ""
            display("Трансляция остановлена", "Старые значения очищены. Для новой проверки подготовь новый сеанс.",
                    ["ТЕСТ · остановлено", "Нет данных"], live: false)
            return
        }
        guard age <= ProbeStore.freshness else { lost(); return }
        armed = true; canPrepare = false; lastTick = p.tick; didReceive = true
        if p.phase == .paused {
            line = ""
            display("Трансляция на паузе", "Окно закрыто. После возобновления включи PiP снова.",
                    ["ТЕСТ · пауза", "Ожидаем продолжения"], live: false)
            return
        }
        func ageText(_ t: Double?) -> String {
            guard let t, t.isFinite, t <= now, now - t < 86_400 else { return "нет" }
            return String(format: "%.1f с назад", now - t)
        }
        let stats = "Кадры: \(p.video) (последний: \(ageText(p.lastVideo))). Звуковые буферы: \(p.audio) (последний: \(ageText(p.lastAudio))). Окон с сигналом: \(p.signalWindows)."
        if line != stats { line = stats }
        display("Связь с расширением есть", "Звук приложения: \(p.audioMark.label). Наличие сигнала не доказывает, что это речь.",
                ["ТЕСТ · № \(p.tick)  •  кадры \(p.video)", "Звук: \(p.audioMark.label)"], live: true)
    }

    private func lost() {
        canPrepare = true; line = ""
        display("Сигнал потерян", "Нет свежих данных расширения. Проверь системный индикатор; при необходимости останови трансляцию.",
                ["ТЕСТ · сигнал потерян", "Нет свежих данных"], live: false)
    }

    private func display(_ h: String, _ d: String, _ lines: [String], live: Bool) {
        // A paused PiP surface may keep its old frame. Stop it entirely on invalidation.
        if !live && (self.live || preview != lines) { pip.stop() }
        if heading != h { heading = h }
        if detail != d { detail = d }
        if self.live != live { self.live = live }
        if preview != lines {
            preview = lines
            pip.render(lines)
        }
    }
}
