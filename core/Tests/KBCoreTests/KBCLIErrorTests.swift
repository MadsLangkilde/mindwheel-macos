import Testing
@testable import KBCore

struct KBCLIErrorTests {
    let traceback = """
    Traceback (most recent call last):
      File "/Applications/MindWheel.app/Contents/Resources/python/lib/python3.13/urllib/request.py", line 1331, in do_open
        h.request(req.get_method(), req.selector, req.data, headers,
        ~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
      File "/Applications/MindWheel.app/Contents/Resources/python/lib/python3.13/http/client.py", line 1386, in request
        self._send_request(method, url, body, headers, encode_chunked)
    ConnectionResetError: [Errno 54] Connection reset by peer
    """

    @Test func aTracebackShowsOnlyItsError() {
        let e = KBCLIError(arguments: ["tracker", "mine", "--json"], status: 1, stderr: traceback)
        #expect(e.errorDescription == "No connection: ConnectionResetError: [Errno 54] Connection reset by peer")
        #expect(KBCLIError.isConnectionProblem(e.errorDescription!))
    }

    @Test func kbsOwnConnectionLineReadsPlainly() {
        let e = KBCLIError(arguments: ["tracker", "mine"], status: 1, stderr: "kb: no connection: TimeoutError: timed out\n")
        #expect(e.errorDescription == "No connection: TimeoutError: timed out")
    }

    @Test func otherErrorsKeepTheCommand() {
        let e = KBCLIError(arguments: ["tracker", "mine", "--json"], status: 1, stderr: "kb: no PAT set\n")
        #expect(e.errorDescription == "kb tracker mine failed (exit 1): kb: no PAT set")
        #expect(!KBCLIError.isConnectionProblem(e.errorDescription!))
        let crash = KBCLIError(arguments: ["tracker", "mine"], status: 1,
                               stderr: "Traceback (most recent call last):\n  File \"x.py\", line 1, in f\n    g()\nKeyError: 'id'\n")
        #expect(crash.errorDescription == "kb tracker mine failed (exit 1): KeyError: 'id'")
    }
}
