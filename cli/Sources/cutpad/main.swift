// cutpad: CLI and MCP server for CutPad.app (spec/SPEC.md §9).
import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

func fail(_ msg: String, code: Int32, json: Bool, error: JSON? = nil) -> Never {
    if json, let e = error {
        Out.write(JSON.object([("error", e)]).serialized(pretty: true) + "\n")
    }
    Out.write("cutpad: " + msg + "\n", fd: STDERR_FILENO)
    exit(code)
}

var argv = Array(CommandLine.arguments.dropFirst())
let wantsJSON = argv.contains("--json")

if argv.isEmpty || argv == ["--help"] || argv == ["-h"] || argv == ["help"] {
    print(Commands.mainHelp())
    exit(argv.isEmpty ? 2 : 0)
}
if argv == ["--version"] { print("cutpad \(cliVersion)"); exit(0) }
if argv.first == "help" { argv.removeFirst(); argv.append("--help") }

// Longest command path that matches the leading words.
let words = argv.prefix { !$0.hasPrefix("-") }
var command = Commands.all
    .filter { $0.path.count <= words.count && Array(words.prefix($0.path.count)) == $0.path }
    .max { $0.path.count < $1.path.count }
// `cutpad profile <id>` is short for `cutpad profile show <id>`.
if command == nil, words.first == "profile", words.count == 2,
   !Commands.all.contains(where: { $0.path == ["profile", words[1]] }) {
    argv.insert("show", at: 1)
    command = Commands.all.first { $0.path == ["profile", "show"] }
}
guard let cmd = command else {
    let first = words.first ?? argv[0]
    if Commands.all.contains(where: { $0.path.first == first }) {
        let isHelp = argv.contains("--help") || argv.contains("-h")
        print(Commands.groupHelp(first))
        exit(isHelp ? 0 : 2)
    }
    fail("unknown command '\(first)'. Run `cutpad --help`.", code: 2, json: wantsJSON,
         error: .object([("code", JSON(ControlError.usage)), ("message", JSON("unknown command '\(first)'"))]))
}

do {
    let args = try cmd.parse(Array(argv.dropFirst(cmd.path.count)))
    if args.has("help") { print(cmd.help()); exit(0) }
    let ctx = Context(json: args.has("json"))
    try cmd.run(args, ctx)
    exit(0)
} catch let e as UsageError {
    fail(e.message + (e.message.hasPrefix("usage:") ? "" : "\nRun `cutpad \(cmd.name) --help` for usage."), code: 2, json: wantsJSON,
         error: .object([("code", JSON(ControlError.usage)), ("message", JSON(e.message))]))
} catch let e as ControlError {
    if e.code == ControlError.badParams || e.code == ControlError.unknownMethod {
        fail(e.fullMessage, code: 2, json: wantsJSON, error: e.json)
    }
    fail(e.fullMessage, code: 1, json: wantsJSON, error: e.json)
} catch let e as ExitCode {
    exit(e.code)
} catch {
    fail("\(error)", code: 1, json: wantsJSON, error: .object([("code", JSON(1)), ("message", JSON("\(error)"))]))
}
