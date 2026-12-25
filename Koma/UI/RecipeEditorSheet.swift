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

    private var sheetTitle: String {
        existing == nil ? String(localized: "New Recipe") : String(localized: "Edit Recipe")
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(sheetTitle)
                    .font(.headline)
                Spacer()
                let swatch = FilmEmulsionStyle.swatch(for: filmSim)
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(swatch.color)
                        .frame(width: 3, height: 11)
                    Text(filmSim.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.komaSubtleFill, in: Capsule())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            recipeForm
                .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { saveRecipe() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 500, height: 640)
        #else
        NavigationStack {
            recipeForm
                .navigationTitle(sheetTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { saveRecipe() }
                            .fontWeight(.semibold)
                            .keyboardShortcut(.defaultAction)
                    }
                }
        }
        .presentationSizing(.page)
        #endif
    }

    private var recipeForm: some View {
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
                    intStepperRow("Kelvin", value: $kelvin, in: 2500...10000, step: 100) { "\($0)K" }
                }
                intStepperRow("Shift R", value: $wbShiftR, in: -9...9) { PhotoFormatting.signedHalf($0) }
                intStepperRow("Shift B", value: $wbShiftB, in: -9...9) { PhotoFormatting.signedHalf($0) }
            }

            Section("Tone & Detail") {
                doubleStepperRow("Highlight", value: $highlight, in: -2...4, step: 0.5)
                doubleStepperRow("Shadow", value: $shadow, in: -2...4, step: 0.5)
                intStepperRow("Color", value: $color, in: -4...4) { PhotoFormatting.signedHalf($0) }
                intStepperRow("Sharpness", value: $sharpness, in: -4...4) { PhotoFormatting.signedHalf($0) }
                intStepperRow("Noise Reduction", value: $noiseReduction, in: -4...4) { PhotoFormatting.signedHalf($0) }
                intStepperRow("Clarity", value: $clarity, in: -5...5) { PhotoFormatting.signedHalf($0) }
            }
        }
    }

    private func intStepperRow(
        _ title: LocalizedStringKey,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int = 1,
        formatted: (Int) -> String
    ) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text(formatted(value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func doubleStepperRow(
        _ title: LocalizedStringKey,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double = 0.5
    ) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text(String(format: "%+.1f", value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func saveRecipe() {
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
}
