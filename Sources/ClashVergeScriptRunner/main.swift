import Foundation
import JavaScriptCore

// A tiny isolated JavaScriptCore host for profile extension scripts.
// The parent app launches it per validation / render and kills it after a timeout,
// so a runaway script (`while (true) {}`) can never freeze the UI or core restart.

struct Request: Decodable {
    let action: String
    let script: String
    let config: AnyJSON?
    let profileName: String?
}

struct AnyJSON: Decodable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyJSON].self) {
            value = array.map(\.value)
        } else if let dictionary = try? container.decode([String: AnyJSON].self) {
            value = dictionary.mapValues(\.value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }
}

struct LogEntry {
    let level: String
    let message: String
    var bytes: Int { level.utf8.count + message.utf8.count }
}

func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { exit(1) }
    FileHandle.standardOutput.write(data)
}

func logsJSON(_ logs: [LogEntry]) -> [[String: String]] {
    logs.map { ["level": $0.level, "message": $0.message] }
}

let input = FileHandle.standardInput.readDataToEndOfFile()
let request: Request
do {
    request = try JSONDecoder().decode(Request.self, from: input)
} catch {
    emit(["ok": false, "error": "Invalid script runner request"])
    exit(0)
}

let consoleSetup = """
var console = Object.freeze((function() {
  function format(v) {
    if (typeof v === 'string') return v;
    if (typeof v === 'undefined') return 'undefined';
    if (typeof v === 'function') return String(v);
    try {
      var s = JSON.stringify(v, null, 2);
      return s === undefined ? String(v) : s;
    } catch (e) { return String(v); }
  }
  function emit(level, args) {
    var parts = [];
    for (var i = 0; i < args.length; i++) parts.push(format(args[i]));
    __verge_log__(level, parts.join(' '));
  }
  return {
    log: function() { emit('log', arguments); },
    info: function() { emit('info', arguments); },
    warn: function() { emit('warn', arguments); },
    error: function() { emit('error', arguments); },
    debug: function() { emit('debug', arguments); },
    table: function() { emit('table', arguments); }
  };
})());
"""

var logs: [LogEntry] = []
var totalLogBytes = 0
guard let context = JSContext() else {
    emit(["ok": false, "error": "Unable to create JavaScript context", "logs": []])
    exit(0)
}

let logBlock: @convention(block) (JSValue?, JSValue?) -> Void = { levelValue, messageValue in
    guard logs.count < 1000 else { return }
    let level = levelValue?.toString() ?? "log"
    let message = messageValue?.toString() ?? ""
    let bytes = level.utf8.count + message.utf8.count
    guard totalLogBytes + bytes <= 1_048_576 else { return }
    totalLogBytes += bytes
    logs.append(LogEntry(level: level, message: message))
}
context.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "__verge_log__" as NSString)

func takeException() -> String? {
    guard let exception = context.exception else { return nil }
    context.exception = nil
    let text = exception.toString() ?? ""
    return text.isEmpty ? "Script execution failed" : text
}

// Exit if the parent app dies while a script is looping forever; this prevents orphaned helpers.
let parentPID = getppid()
let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
watchdog.schedule(deadline: .now() + 0.5, repeating: 0.5)
watchdog.setEventHandler {
    if getppid() != parentPID || kill(parentPID, 0) != 0 && errno == ESRCH {
        exit(1)
    }
}
watchdog.resume()

withExtendedLifetime((logBlock, watchdog)) {
    _ = context.evaluateScript(consoleSetup)
    if let error = takeException() {
        emit(["ok": false, "error": error, "logs": logsJSON(logs)])
        exit(0)
    }

    if request.action == "validate" {
        _ = context.evaluateScript(request.script)
        if let error = takeException() {
            emit(["ok": false, "error": error, "logs": logsJSON(logs)])
            exit(0)
        }
        let hasMain = context.evaluateScript("typeof main === 'function'")?.toBool() ?? false
        emit(["ok": true, "hasMain": hasMain, "logs": logsJSON(logs)])
        exit(0)
    }

    let configObject = request.config?.value ?? [String: Any]()
    let configData = (try? JSONSerialization.data(withJSONObject: configObject)) ?? Data("{}".utf8)
    let configJSON = String(data: configData, encoding: .utf8) ?? "{}"
    context.setObject(configJSON as NSString, forKeyedSubscript: "__verge_config_json__" as NSString)
    context.setObject((request.profileName ?? "") as NSString, forKeyedSubscript: "__verge_profile_name__" as NSString)
    _ = context.evaluateScript("var __verge_config__ = JSON.parse(__verge_config_json__);")
    if let error = takeException() {
        emit(["ok": false, "error": error, "logs": logsJSON(logs)])
        exit(0)
    }
    _ = context.evaluateScript(request.script)
    if let error = takeException() {
        emit(["ok": false, "error": error, "logs": logsJSON(logs)])
        exit(0)
    }
    guard context.evaluateScript("typeof main === 'function'")?.toBool() == true else {
        emit(["ok": false, "error": "main function not found", "logs": logsJSON(logs)])
        exit(0)
    }
    let resultValue = context.evaluateScript("JSON.stringify(main(__verge_config__, __verge_profile_name__))")
    if let error = takeException() {
        emit(["ok": false, "error": error, "logs": logsJSON(logs)])
        exit(0)
    }
    guard let resultValue, resultValue.isString, let resultJSON = resultValue.toString(),
          let data = resultJSON.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        emit(["ok": false, "error": "main function should return object", "logs": logsJSON(logs)])
        exit(0)
    }
    emit(["ok": true, "config": object, "logs": logsJSON(logs)])
}
