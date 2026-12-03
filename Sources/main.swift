import AppKit
import Darwin

MemoryProfile.ensureApplied()

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count == 3, arguments[0] == "--probe-model", let role = ModelRole(rawValue: arguments[1]) {
  Task {
    do { try await ModelProbe.infer(role, folder: URL(fileURLWithPath: arguments[2])); exit(0) }
    catch { fputs(error.localizedDescription, stderr); exit(1) }
  }
  dispatchMain()
}
if arguments.count == 3,
  ["--measure-microphone", "--check-placement", "--check-codex-placement"].contains(arguments[0])
{
  Task { @MainActor in
    do {
      if arguments[0] == "--measure-microphone" {
        try await SystemChecks.microphone(arguments[1], rounds: Int(arguments[2]) ?? 1)
      } else {
        try await SystemChecks.place(
          arguments[1], arguments[2], codex: arguments[0] == "--check-codex-placement")
      }
      exit(0)
    } catch {
      fputs(error.localizedDescription, stderr)
      exit(1)
    }
  }
  dispatchMain()
}
if arguments.count == 2, ["--evaluate", "--evaluate-drafts"].contains(arguments[0]) {
  Task {
    do {
      if arguments[0] == "--evaluate-drafts" { try await Evaluation.drafts(arguments[1]) }
      else { try await Evaluation.run([arguments[1]]) }
      exit(0)
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
  dispatchMain()
}
if arguments.first == "--benchmark-comprehensive", arguments.count == 2 {
  Task {
    do {
      try await ComprehensiveBenchmark.run(arguments[1])
      exit(0)
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
  dispatchMain()
}
if arguments.first == "--check-skill-matching", arguments.count == 2 {
  Task {
    do {
      try await SkillMatchingCheck.run(arguments[1])
      exit(0)
    } catch {
      fputs(error.localizedDescription + "\n", stderr)
      exit(1)
    }
  }
  dispatchMain()
}
if arguments.first == "--check-learning", arguments.count == 2 {
  do {
    try PersonalizationCheck.run(arguments[1])
    exit(0)
  } catch {
    fputs(error.localizedDescription, stderr)
    exit(1)
  }
}
if arguments.first == "--check-pipeline", arguments.count == 1 {
  do {
    try PipelineCheck.run()
    exit(0)
  } catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
  }
}
if arguments.first == "--install-model", arguments.count == 2 {
  Task {
    do {
      try await PipelineCheck.installModel(arguments[1])
      exit(0)
    } catch {
      fputs(error.localizedDescription + "\n", stderr)
      exit(1)
    }
  }
  dispatchMain()
}
if arguments.first == "--overlay-replay", arguments.count == 3 {
  MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    do {
      let replay = try OverlayReplay(arguments[1], arguments[2])
      app.delegate = replay
      withExtendedLifetime(replay) { app.run() }
    } catch { fputs(error.localizedDescription, stderr) }
  }
  exit(0)
}
MainActor.assumeIsolated {
  let application = NSApplication.shared
  let delegate = VoiceApp()
  application.setActivationPolicy(.accessory)
  application.delegate = delegate
  withExtendedLifetime(delegate) { application.run() }
}
