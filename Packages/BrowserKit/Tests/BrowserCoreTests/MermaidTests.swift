import BrowserCore
import Testing

struct MermaidTests {
    @Test func aFlowchartWithShapesAndWords() throws {
        let d = try #require(BoxDiagram(mermaid: """
        flowchart LR
            %% a comment
            A[Start] --> B{Ready?}
            B -->|Yes| C([Ship it])
            B -- No --> A
            C -.-> D((Done)); C --- E
        """))
        #expect(d.isAcross)
        #expect(d.boxes == [.init("Start"), .init("Ready?", .diamond), .init("Ship it", .rounded), .init("Done", .circle), .init("E")])
        #expect(d.lines == [.init(0, 1), .init(1, 2, text: "Yes"), .init(1, 0, text: "No"), .init(2, 3, isDashed: true), .init(2, 4, hasHead: false)])
    }

    @Test func severalInOneRow() throws {
        let d = try #require(BoxDiagram(mermaid: "graph TD\nA & B --> C --> D"))
        #expect(d.boxes.map(\.text) == ["A", "B", "C", "D"])
        #expect(d.lines == [.init(0, 2), .init(1, 2), .init(2, 3)])
    }

    @Test func aMindMapByItsIndents() throws {
        let d = try #require(BoxDiagram(mermaid: "mindmap\n  root((Kitchen))\n    Colours\n      Green\n    Lights"))
        #expect(d.boxes.map(\.text) == ["Kitchen", "Colours", "Green", "Lights"])
        #expect(d.lines.map { [$0.from, $0.to] } == [[0, 1], [1, 2], [0, 3]])
    }

    @Test func otherKindsAndNonsenseGiveNothing() {
        #expect(BoxDiagram(mermaid: "sequenceDiagram\nA->>B: Hi") == nil)
        #expect(BoxDiagram(mermaid: "hello") == nil)
        #expect(BoxDiagram(mermaid: "") == nil)
        #expect(BoxDiagram(mermaid: "graph TD\n") == nil)
        _ = BoxDiagram(mermaid: "graph TD\nA[never closed --> B\n--> -->\n&&&")
    }

    @Test func whatItWritesItCanRead() {
        let d = BoxDiagram(boxes: [.init("One \"two\"\nthree"), .init("Sure?", .diamond), .init("O", .circle), .init("H", .hexagon)],
                           lines: [.init(0, 1), .init(1, 2, text: "yes", isDashed: true), .init(2, 3, hasHead: false)])
        #expect(BoxDiagram(mermaid: d.mermaid) == d)
    }

    @Test func inATreeEachIsInTheMiddleOfWhatComesFromIt() {
        let d = BoxDiagram(boxes: (0..<8).map { .init("\($0)") }, lines: [.init(0, 1), .init(0, 2), .init(1, 3), .init(1, 4), .init(1, 5), .init(2, 6), .init(2, 7)], isAcross: true)
        let p = d.places(width: 100, height: 50)
        #expect(p[1].y == p[4].y && p[2].y == (p[6].y + p[7].y) / 2 && p[0].y == (p[1].y + p[2].y) / 2)
        #expect(p.map(\.x) == [0, 184, 184, 368, 368, 368, 368, 368])
        for i in p.indices { for j in p.indices where i < j { #expect(abs(p[i].x - p[j].x) >= 100 || abs(p[i].y - p[j].y) >= 50) } }
    }

    @Test func boxesNeverLandOnEachOtherEvenInACircle() {
        let d = BoxDiagram(boxes: (0..<6).map { .init("\($0)") }, lines: [.init(0, 1), .init(0, 2), .init(1, 3), .init(3, 0), .init(4, 5), .init(5, 4)])
        let p = d.places(width: 100, height: 50)
        for i in p.indices { for j in p.indices where i < j { #expect(abs(p[i].x - p[j].x) >= 100 || abs(p[i].y - p[j].y) >= 50) } }
    }
}
