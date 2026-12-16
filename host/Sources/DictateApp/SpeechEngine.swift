import Foundation
import Speech

/// Native Apple Speech.framework on-device recognizer + URLSession HTTP cleanup client.
final class SpeechEngine {
    private var language = "en"
    private var cleanupURL = ""
    private var cleanupName = ""
    private var cleanupEffort = ""
    private var cleanupEnabled = false
    private var speechAuth: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    private var activeRecognitionTask: SFSpeechRecognitionTask?
    private var activeHttpTask: URLSessionDataTask?

    func configure(_ req: Apple.SpeechConfigReq) {
        language = req.language.isEmpty ? "en" : req.language
        cleanupURL = req.cleanup_url
        cleanupName = req.cleanup_name
        cleanupEffort = req.cleanup_effort
        cleanupEnabled = req.cleanup_enabled
    }

    func requestAuthorization(_ onChange: @escaping () -> Void) {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.speechAuth = status
                onChange()
            }
        }
    }

    func cancel() {
        activeRecognitionTask?.cancel()
        activeRecognitionTask = nil
        activeHttpTask?.cancel()
        activeHttpTask = nil
    }

    func checkStatus(_ done: @escaping (_ speechState: String, _ speechDetail: String, _ cleanupState: String, _ cleanupDetail: String) -> Void) {
        let locale = Locale(identifier: language)
        let recognizer = SFSpeechRecognizer(locale: locale)
        let speechState: String
        let speechDetail: String
        switch speechAuth {
        case .authorized:
            if let recognizer, recognizer.isAvailable {
                speechState = "ready"
                speechDetail = ""
            } else {
                speechState = "failed"
                speechDetail = "Apple Speech recognizer unavailable for \(language)"
            }
        case .notDetermined:
            speechState = "loading"
            speechDetail = "Waiting for Speech Recognition permission"
        default:
            speechState = "failed"
            speechDetail = "Allow Speech Recognition in Privacy & Security"
        }

        if !cleanupEnabled || cleanupURL.isEmpty {
            let detail = cleanupEnabled ? "Local HTTP cleanup URL not set" : "Turned off in config"
            done(speechState, speechDetail, "off", detail)
            return
        }

        guard let url = URL(string: cleanupURL + "/models") else {
            done(speechState, speechDetail, "failed", "Invalid cleanup URL")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 0.6)
        request.httpMethod = "GET"
        URLSession.shared.dataTask(with: request) { _, response, error in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            DispatchQueue.main.async {
                if ok {
                    done(speechState, speechDetail, "ready", "")
                } else {
                    let msg = error?.localizedDescription ?? "Nothing is answering at \(self.cleanupURL)"
                    done(speechState, speechDetail, "unreachable", msg)
                }
            }
        }.resume()
    }

    func recognize(wavBytes: [UInt8], language lang: String, done: @escaping (_ ok: Bool, _ text: String, _ error: String) -> Void) {
        cancel()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictate-faber-\(UUID().uuidString).wav")
        do {
            try Data(wavBytes).write(to: tempURL, options: .atomic)
        } catch {
            done(false, "", "Could not write temp WAV: \(error.localizedDescription)")
            return
        }

        let locale = Locale(identifier: lang.isEmpty ? language : lang)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            try? FileManager.default.removeItem(at: tempURL)
            done(false, "", "Apple Speech recognizer unavailable")
            return
        }

        let request = SFSpeechURLRecognitionRequest(url: tempURL)
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.shouldReportPartialResults = false

        var finished = false
        activeRecognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if finished { return }
            if let error {
                finished = true
                try? FileManager.default.removeItem(at: tempURL)
                DispatchQueue.main.async {
                    self?.activeRecognitionTask = nil
                    done(false, "", error.localizedDescription)
                }
                return
            }
            if let result, result.isFinal {
                finished = true
                try? FileManager.default.removeItem(at: tempURL)
                let transcript = result.bestTranscription.formattedString
                DispatchQueue.main.async {
                    self?.activeRecognitionTask = nil
                    done(true, transcript, "")
                }
            }
        }
    }

    func completeCleanup(
        req: Apple.CleanupHttpReq,
        done: @escaping (_ ok: Bool, _ response: String, _ unreachable: Bool, _ error: String) -> Void
    ) {
        guard let endpoint = URL(string: req.url + "/chat/completions") else {
            done(false, "", false, "Invalid cleanup URL")
            return
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": req.model_name,
            "messages": req.messages.map { ["role": $0.role, "content": $0.content] },
            "max_tokens": 1024,
            "temperature": 0.0,
        ]
        if !req.reasoning_effort.isEmpty {
            body["reasoning_effort"] = req.reasoning_effort
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            done(false, "", false, "Failed to encode cleanup payload")
            return
        }
        request.httpBody = payload
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.activeHttpTask = nil
                if let error {
                    if (error as NSError).code == NSURLErrorCancelled { return }
                    done(false, "", true, error.localizedDescription)
                    return
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let content = message["content"] as? String
                else {
                    done(false, "", true, "Cleanup server did not return a valid completion")
                    return
                }
                done(true, content, false, "")
            }
        }
        activeHttpTask = task
        task.resume()
    }
}
