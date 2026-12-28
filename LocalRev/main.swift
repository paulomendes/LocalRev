import SwiftUI

// One binary, two faces: Claude Code runs it with a subcommand, Finder runs it as the app.
let arguments = Array(CommandLine.arguments.dropFirst())
if let name = arguments.first, let command = CommandLineTool.Command(rawValue: name) {
    exit(CommandLineTool.run(command, arguments: Array(arguments.dropFirst())))
}
LocalRevApp.main()
