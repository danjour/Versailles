import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Test func fakeGeneratorStreamsEventsAndRecordsRequest() async throws {
    let usage = GenerationUsage(model: "fake", inputTokens: 1, outputTokens: 2, total: .milliseconds(1))
    let provider = FakeGeneratorProvider(events: [.textDelta("click"), .finished(usage)])
    let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("abrir o Mail")])])

    var events: [GenerationEvent] = []
    for try await event in provider.generate(request) {
        events.append(event)
    }

    #expect(events == [.textDelta("click"), .finished(usage)])
    #expect(provider.recordedRequests() == [request])
}

@Test func fakeSpeechToTextEmitsPartialsOnAppendAndFinalsOnFinish() async throws {
    let id = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
    let started = Date(timeIntervalSince1970: 1_800_000_000)
    let partial = Transcript(id: id, text: "abrir", isFinal: false, locale: "pt-BR", startedAt: started, updatedAt: started, providerID: "fake")
    let final = Transcript(id: id, text: "abrir o Mail", isFinal: true, locale: "pt-BR", confidence: 0.9, startedAt: started, updatedAt: started, providerID: "fake")
    let provider = FakeSpeechToText(script: [partial, final])
    let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    let session = try await provider.makeSession(locale: "pt-BR", format: format)
    let chunk = AudioChunk(format: format, data: Data([0, 0]), hostTimeNanos: 1)

    var iterator = session.transcripts.makeAsyncIterator()
    try await session.append(chunk)
    try await session.finishInput()

    var transcripts: [Transcript] = []
    if let first = try await iterator.next() { transcripts.append(first) }
    if let second = try await iterator.next() { transcripts.append(second) }
    await session.cancel()

    #expect(transcripts == [partial, final])
    #expect(await provider.recordedSessionRequests() == [FakeSpeechSessionRequest(locale: "pt-BR", format: format)])
    #expect(await provider.supportedLocales().contains("pt-BR"))
}


@Test func fakeSpeechToTextCanStartNextUtteranceAfterFinishInput() async throws {
    let id = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
    let started = Date(timeIntervalSince1970: 1_800_000_000)
    let partial = Transcript(id: id, text: "abrir", isFinal: false, locale: "pt-BR", startedAt: started, updatedAt: started, providerID: "fake")
    let final = Transcript(id: id, text: "abrir o Mail", isFinal: true, locale: "pt-BR", startedAt: started, updatedAt: started, providerID: "fake")
    let provider = FakeSpeechToText(script: [partial, final])
    let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    let session = try await provider.makeSession(locale: "pt-BR", format: format)
    let chunk = AudioChunk(format: format, data: Data([0, 0]), hostTimeNanos: 1)
    var iterator = session.transcripts.makeAsyncIterator()

    try await session.append(chunk)
    #expect(try await iterator.next() == partial)
    try await session.finishInput()
    #expect(try await iterator.next() == final)

    try await session.append(chunk)
    await session.cancel()
    #expect(try await iterator.next() == nil)
}

@Test func fakeTextToSpeechStreamsScriptedAudio() async throws {
    let format = AudioFormat(sampleRate: 24_000, channelCount: 1, encoding: .pcmFloat32)
    let chunk = AudioChunk(format: format, data: Data([0, 0, 0, 0]), hostTimeNanos: 1)
    let provider = FakeTextToSpeech(chunks: [chunk])

    var chunks: [AudioChunk] = []
    for try await item in provider.synthesize("Olá", voice: "voz", locale: "pt-BR") {
        chunks.append(item)
    }

    #expect(chunks == [chunk])
    #expect(provider.recordedRequests() == [FakeTextToSpeechRequest(text: "Olá", voice: "voz", locale: "pt-BR")])
}
