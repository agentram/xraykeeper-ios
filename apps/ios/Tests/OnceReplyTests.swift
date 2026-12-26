import XCTest
@testable import XrayKeeperTunnel

final class OnceReplyTests: XCTestCase {
    private func wait(_ once: OnceReply, then act: @escaping () -> Void) async -> Result<Data?, Error> {
        do {
            let value = try await withCheckedThrowingContinuation { continuation in
                once.arm(continuation)
                act()
            }
            return .success(value)
        } catch {
            return .failure(error)
        }
    }

    func testTheFirstAnswerWinsAndLaterOnesAreIgnored() async {
        let once = OnceReply()
        let result = await wait(once) {
            once.finish(.success(Data("reply".utf8)))
            once.finish(.failure(ConnectFailure(code: "connect_timeout")))
        }
        XCTAssertEqual(try? result.get(), Data("reply".utf8))
    }

    func testATimeoutBeforeTheReplyEndsTheWait() async {
        let once = OnceReply()
        let result = await wait(once) {
            once.finish(.failure(ConnectFailure(code: "connect_timeout")))
            once.finish(.success(Data("late".utf8)))
        }
        guard case let .failure(error) = result else { return XCTFail("expected the timeout") }
        XCTAssertEqual((error as? ConnectFailure)?.code, "connect_timeout")
    }

    func testACancelBeforeTheWaitStartsIsKept() async {
        let once = OnceReply()
        once.finish(.failure(CancellationError()))
        let result = await wait(once) {}
        guard case let .failure(error) = result else { return XCTFail("expected the cancel") }
        XCTAssertTrue(error is CancellationError)
    }
}
