import XCTest
@testable import HelmCore

final class TranscriptParserTests: XCTestCase {
    private func fixtureURL() throws -> URL {
        let url = Bundle.module.url(forResource: "sample", withExtension: "jsonl", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "sample", withExtension: "jsonl")
        return try XCTUnwrap(url, "sample.jsonl fixture not found")
    }

    func testParsesUserAndAssistantEvents() throws {
        let events = TranscriptParser.parseEvents(fileURL: try fixtureURL())
        // user, assistant, user(tool_result), assistant, summary = 5 renderable events
        XCTAssertEqual(events.count, 5)
        XCTAssertEqual(events[0].kind, .user)
        XCTAssertEqual(events[1].kind, .assistant)
        XCTAssertEqual(events[4].kind, .summary)
    }

    func testUserStringContentBecomesTextBlock() throws {
        let events = TranscriptParser.parseEvents(fileURL: try fixtureURL())
        XCTAssertEqual(events[0].plainText, "Add phone validation to the form.")
    }

    func testAssistantBlocksIncludeThinkingTextAndToolUse() throws {
        let events = TranscriptParser.parseEvents(fileURL: try fixtureURL())
        let blocks = events[1].blocks
        XCTAssertTrue(blocks.contains { if case .thinking = $0 { return true }; return false })
        XCTAssertTrue(blocks.contains { if case .text = $0 { return true }; return false })
        guard case .toolUse(_, let name, let input)? = blocks.first(where: { if case .toolUse = $0 { return true }; return false }) else {
            return XCTFail("expected a tool_use block")
        }
        XCTAssertEqual(name, "Glob")
        XCTAssertTrue(input.contains("pattern"))
    }

    func testToolResultParsed() throws {
        let events = TranscriptParser.parseEvents(fileURL: try fixtureURL())
        let block = events[2].blocks.first
        guard case .toolResult(_, let text, let isError)? = block else {
            return XCTFail("expected a tool_result block")
        }
        XCTAssertEqual(text, "src/Form.tsx")
        XCTAssertFalse(isError)
    }

    func testSkipsMalformedAndPartialLines() {
        let jsonl = """
        {"type":"user","uuid":"1","message":{"role":"user","content":"hello"}}
        {not valid json
        {"type":"user","uuid":"2","message":{"role":"user","content":"world"
        """
        let events = TranscriptParser.parseEvents(jsonl: jsonl)
        // Only the first, complete line is renderable.
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].plainText, "hello")
    }

    func testUsageSummaryAggregatesTokens() {
        let jsonl = """
        {"type":"user","message":{"role":"user","content":"hi"}}
        {"type":"assistant","message":{"model":"claude-opus-4-8","role":"assistant","content":[{"type":"text","text":"a"}],"usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":0}}}
        {"type":"assistant","message":{"model":"claude-opus-4-8","role":"assistant","content":[{"type":"text","text":"b"}],"usage":{"input_tokens":8,"output_tokens":12,"cache_creation_input_tokens":0,"cache_read_input_tokens":200}}}
        """
        let usage = TranscriptParser.usageSummary(jsonl: jsonl)
        XCTAssertEqual(usage.turns, 2)
        XCTAssertEqual(usage.inputTokens, 18)
        XCTAssertEqual(usage.outputTokens, 17)
        XCTAssertEqual(usage.cacheCreationTokens, 100)
        XCTAssertEqual(usage.cacheReadTokens, 200)
        XCTAssertEqual(usage.models, ["claude-opus-4-8"])
        // last turn context = input(8) + cacheRead(200) + cacheCreate(0)
        XCTAssertEqual(usage.lastContextTokens, 208)
        XCTAssertEqual(usage.totalTokens, 18 + 17 + 100 + 200)
    }

    func testUsageSummaryEmptyForNoAssistant() {
        let usage = TranscriptParser.usageSummary(jsonl: "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"hi\"}}")
        XCTAssertTrue(usage.isEmpty)
    }

    func testSummarizeExtractsMetadata() throws {
        let session = try XCTUnwrap(TranscriptParser.summarize(fileURL: try fixtureURL()))
        XCTAssertEqual(session.title, "Add phone validation")
        XCTAssertEqual(session.firstPrompt, "Add phone validation to the form.")
        XCTAssertEqual(session.cwd, "/Users/test/proj")
        XCTAssertEqual(session.gitBranch, "main")
        XCTAssertEqual(session.model, "claude-opus-4-8")
        // 2 user + 2 assistant
        XCTAssertEqual(session.messageCount, 4)
        XCTAssertNotNil(session.startedAt)
        XCTAssertNotNil(session.lastActivity)
        XCTAssertEqual(session.displayTitle, "Add phone validation")
    }
}
