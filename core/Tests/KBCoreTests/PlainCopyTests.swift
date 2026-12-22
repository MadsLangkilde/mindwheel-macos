import Testing
@testable import KBCore

struct PlainCopyTests {
    @Test func aListKeepsItsMarkersWithoutTheMarks() {
        let md = """
        **Change from Error to Warning**

        1. **Door** must be `open`
        2. See [the guide](https://x.dk/g) and [https://y.dk](https://y.dk)
           - a _nested_ point
        - [x] done
        """
        #expect(PlainCopy.of(markdown: md) == """
        Change from Error to Warning

        1. Door must be open
        2. See the guide (https://x.dk/g) and https://y.dk
          - a nested point
        [x] done
        """)
    }

    @Test func aTableBecomesTabSeparatedRows() {
        let md = """
        | Code | Text |
        |---|---|
        | 12 | **Not enough** paper |
        """
        #expect(PlainCopy.of(markdown: md) == "Code\tText\n12\tNot enough paper")
    }

    @Test func codeStaysAsWritten() {
        #expect(PlainCopy.of(markdown: "```text\na **b**\n```") == "a **b**")
    }

    @Test func wordsWithUnderscoresStay() {
        #expect(PlainCopy.inline("snake_case_name and 2*3*4") == "snake_case_name and 2*3*4")
    }
}
