import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "shoot": Stage.shoot(arguments)
case "drive": Driver.main(arguments)
case "run": Stage.runApp(arguments)
default: print(Stage.catalogue.map(\.name).joined(separator: "\n"))
}
