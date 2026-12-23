//
//  RecipeEditorSheet.swift
//  Koma
//
//  Full film-recipe editor for FujiKit Recipe values. Shared by iOS and macOS.
//

import FujiKit
import SwiftUI

// MARK: - New / Edit Recipe Sheet

struct RecipeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: Recipe?
    let onSave: (Recipe) -> Void

    @State private var name: String
    @State private var filmSim: FilmSimulation
    @State private var grain: Grain
    @State private var colorChrome: Effect
    @State private var colorChromeFxBlue: Effect
    @State private var whiteBalance: WhiteBalance
    @State private var kelvin: Int
    @State private var wbShiftR: Int
    @State private var wbShiftB: Int
    @State private var dynamicRange: DynamicRange
    @State private var highlight: Double
    @State private var shadow: Double
    @State private var color: Int
    @State private var sharpness: Int
    @State private var noiseReduction: Int
    @State private var clarity: Int
    @State private var why: String

    init(existing: Recipe? = nil, onSave: @escaping (Recipe) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "Custom Chrome")
        _filmSim = State(initialValue: existing?.filmSim ?? .classicChrome)
        _grain = State(initialValue: existing?.grain ?? .weakSmall)
        _colorChrome = State(initialValue: existing?.colorChrome ?? .weak)
        _colorChromeFxBlue = State(initialValue: existing?.colorChromeFxBlue ?? .off)
        _whiteBalance = State(initialValue: existing?.whiteBalance ?? .daylight)
        _kelvin = State(initialValue: (existing?.kelvin ?? 0) > 0 ? (existing?.kelvin ?? 5600) : 5600)
        _wbShiftR = State(initialValue: existing?.wbShiftR ?? 2)
        _wbShiftB = State(initialValue: existing?.wbShiftB ?? -2)
        _dynamicRange = State(initialValue: existing?.dynamicRange ?? .dr200)
        _highlight = State(initialValue: existing?.highlight ?? -0.5)
        _shadow = State(initialValue: existing?.shadow ?? 1.0)
        _color = State(initialValue: existing?.color ?? 1)
        _sharpness = State(initialValue: existing?.sharpness ?? 0)
        _noiseReduction = State(initialValue: existing?.noiseReduction ?? -4)
        _clarity = State(initialValue: existing?.clarity ?? 0)
        _why = State(initialValue: existing?.why ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Recipe Name", text: $name)
                    TextField("Short Note (optional)", text: $why)
                }

                Section("Film & Texture") {
                    Picker("Film Simulation", selection: $filmSim) {
                        ForEach(FilmSimulation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Dynamic Range", selection: $dynamicRange) {
                        ForEach(DynamicRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Grain", selection: $grain) {
                        ForEach(Grain.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Color Chrome", selection: $colorChrome) {
                        ForEach(Effect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Color Chrome FX Blue", selection: $colorChromeFxBlue) {
                        ForEach(Effect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }

                Section("White Balance") {
                    Picker("Mode", selection: $whiteBalance) {
                        ForEach(WhiteBalance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if whiteBalance == .kelvin {
                        Stepper("Kelvin: \(kelvin)K", value: $kelvin, in: 2500...10000, step: 100)
                    }
                    Stepper("Shift R: \(wbShiftR)", value: $wbShiftR, in: -9...9)
                    Stepper("Shift B: \(wbShiftB)", value: $wbShiftB, in: -9...9)
                }

                Section("Tone & Detail") {
                    Stepper("Highlight: \(String(format: "%+.1f", highlight))", value: $highlight, in: -2...4, step: 0.5)
                    Stepper("Shadow: \(String(format: "%+.1f", shadow))", value: $shadow, in: -2...4, step: 0.5)
                    Stepper("Color: \(color)", value: $color, in: -4...4)
                    Stepper("Sharpness: \(sharpness)", value: $sharpness, in: -4...4)
                    Stepper("Noise Reduction: \(noiseReduction)", value: $noiseReduction, in: -4...4)
                    Stepper("Clarity: \(clarity)", value: $clarity, in: -5...5)
                }
            }
            .navigationTitle(existing == nil ? String(localized: "New Recipe") : String(localized: "Edit Recipe"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let recipe = Recipe(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Untitled") : name,
                            filmSim: filmSim,
                            grain: grain,
                            colorChrome: colorChrome,
                            colorChromeFxBlue: colorChromeFxBlue,
                            whiteBalance: whiteBalance,
                            kelvin: whiteBalance == .kelvin ? kelvin : 0,
                            wbShiftR: wbShiftR,
                            wbShiftB: wbShiftB,
                            dynamicRange: dynamicRange,
                            highlight: highlight,
                            shadow: shadow,
                            color: color,
                            sharpness: sharpness,
                            noiseReduction: noiseReduction,
                            clarity: clarity,
                            why: why
                        )
                        onSave(recipe)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 560, idealHeight: 680)
        #elseif os(iOS)
        .presentationSizing(.page)
        #endif
    }
}
