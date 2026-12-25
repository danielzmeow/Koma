//
//  RecipeModels.swift
//  Koma
//
//  Shared persisted recipe notes and pending camera-slot changes used by both
//  the iOS app and the macOS Studio workspaces.
//

import Foundation
import FujiKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct RecipeNote: Codable, Equatable, Sendable {
    var favorite = false
    var category = ""
    var cover: Data?
}

struct RecipeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let recipes: [Recipe]

    init(_ recipes: [Recipe]) { self.recipes = recipes }

    init(configuration: ReadConfiguration) throws {
        recipes = try JSONDecoder().decode([Recipe].self, from: configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try FileWrapper(regularFileWithContents: encoder.encode(recipes))
    }
}

struct SlotChange: Identifiable {
    enum Operation {
        case write(Recipe, Int)
        case restore(SlotBackup)
    }
    let id = UUID()
    let operation: Operation

    var targets: [SlotFields] {
        switch operation {
        case .write(let recipe, let slot): [SlotFields(slot: slot, recipe: recipe)]
        case .restore(let backup): backup.slots.map(SlotFields.init(snapshot:))
        }
    }
}
