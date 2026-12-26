
import Foundation
import AppKit
import SwiftData

class VoiceInkCSVExportService {
    
    func exportTranscriptionsToCSV(transcriptions: [Transcription]) {
        let csvString = generateCSV(for: transcriptions)
        
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.commaSeparatedText]
        savePanel.nameFieldStringValue = "Siloquy-transcription.csv"
        
        savePanel.begin { result in
            if result == .OK, let url = savePanel.url {
                do {
                    try csvString.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    print("Error writing CSV file: \(error)")
                }
            }
        }
    }
    
    func generateCSV(for transcriptions: [Transcription]) -> String {
        #if SILOQUY_REDESIGN
        // Keep the v0.18 column order for scripts that import by position.
        var csvString = "Original Transcript,Enhanced Transcript,Enhancement Model,Prompt Name,Transcription Model,Power Mode,Enhancement Time,Transcription Time,Timestamp,Duration\n"
        #else
        var csvString = "Original Transcript,Enhanced Transcript,Enhancement Model,Prompt Name,Transcription Model,Enhancement Time,Transcription Time,Timestamp,Duration\n"
        #endif

        for transcription in transcriptions {
            #if SILOQUY_REDESIGN
            let originalText = escapeCSVString(transcription.historyRawText ?? "")
            let enhancedText = escapeCSVString(transcription.historyEnhancedText ?? "")
            #else
            let originalText = escapeCSVString(transcription.text)
            let enhancedText = escapeCSVString(transcription.enhancedText ?? "")
            #endif
            let enhancementModel = escapeCSVString(transcription.aiEnhancementModelName ?? "")
            let promptName = escapeCSVString(transcription.promptName ?? "")
            let transcriptionModel = escapeCSVString(transcription.transcriptionModelName ?? "")
            let enhancementTime = transcription.enhancementDuration ?? 0
            let transcriptionTime = transcription.transcriptionDuration ?? 0
            let timestamp = transcription.timestamp.ISO8601Format()
            let duration = transcription.duration

            #if SILOQUY_REDESIGN
            let legacyMode = [transcription.powerModeEmoji, transcription.powerModeName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let row = [originalText, enhancedText, enhancementModel, promptName, transcriptionModel,
                       escapeCSVString(legacyMode), String(enhancementTime), String(transcriptionTime),
                       timestamp, String(duration)].joined(separator: ",") + "\n"
            #else
            let row = "\(originalText),\(enhancedText),\(enhancementModel),\(promptName),\(transcriptionModel),\(enhancementTime),\(transcriptionTime),\(timestamp),\(duration)\n"
            #endif
            csvString.append(row)
        }

        return csvString
    }

    private func escapeCSVString(_ string: String) -> String {
        let escapedString = string.replacingOccurrences(of: "\"", with: "\"\"")
        #if SILOQUY_REDESIGN
        let needsQuotes = string.contains { $0 == "," || $0 == "\"" || $0.isNewline }
        #else
        let needsQuotes = escapedString.contains(",") || escapedString.contains("\n")
        #endif
        if needsQuotes { return "\"\(escapedString)\"" }
        return escapedString
    }
}