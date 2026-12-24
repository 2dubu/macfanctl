import ArgumentParser

@main
struct MacFanCtl: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "macfanctl",
        abstract: "Control Mac fan speeds via SMC.",
        version: "0.3.1-dev",
        subcommands: [
            ListCommand.self,
            WatchCommand.self,
            SetCommand.self,
            MaxCommand.self,
            AutoCommand.self,
            PerfCommand.self,
            SetupCommand.self,
            RaycastCommand.self,
        ]
    )
}
