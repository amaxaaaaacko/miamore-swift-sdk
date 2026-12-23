import Foundation
import Testing
@testable import miamore_swift_sdk

private struct Echo: Codable, Sendable, Equatable {
  let name: String
  let count: Int
}

private struct Dated: Decodable, Sendable {
  let at: Date
}

extension BackendRequestTests {
  /// The single place that turns a `MiaMoreRequest` into an HTTP call.
  @Suite struct APIClient {
    private static let path = "/v1/sdk/test"

    private static func makeClient(_ backend: StubBackend) -> MiaMoreAPIClient {
      MiaMoreAPIClient(baseURL: StubBackend.baseURL, apiKey: StubBackend.apiKey, transport: backend.transport)
    }

    @Test func getSendsAuthAcceptQueryAndTimeout() async throws {
      let backend = StubBackend([Self.path: (200, "{}")])

      try await Self.makeClient(backend).send(.get(Self.path, query: [URLQueryItem(name: "a", value: "1")]))

      let request = try #require(backend.requests.last)
      #expect(request.method == "GET")
      #expect(request.headers["Authorization"] == "Bearer \(StubBackend.apiKey)")
      #expect(request.headers["Accept"] == "application/json")
      #expect(request.headers["Content-Type"] == nil)
      #expect(request.query == ["a": "1"])
      #expect(request.timeout == MiaMoreAPIClient.timeout)
      #expect(MiaMoreAPIClient.timeout == 30)
    }

    @Test func postEncodesTheJSONBody() async throws {
      let backend = StubBackend([Self.path: (200, "{}")])

      try await Self.makeClient(backend).send(try .post(Self.path, json: Echo(name: "x", count: 2)))

      let request = try #require(backend.requests.last)
      #expect(request.method == "POST")
      #expect(request.headers["Content-Type"] == "application/json")
      #expect(request.body["name"] as? String == "x")
      #expect(request.body["count"] as? Int == 2)
    }

    @Test func postSendsAJSONObjectAsIs() async throws {
      let backend = StubBackend([Self.path: (200, "{}")])

      try await Self.makeClient(backend).send(try .post(Self.path, jsonObject: ["nested": ["flag": true]]))

      let nested = try #require(backend.requests.last?.body["nested"] as? [String: Any])
      #expect(nested["flag"] as? Bool == true)
    }

    /// `JSONSerialization` raises an Objective-C exception (an app crash) for such objects instead of throwing.
    @Test func nonJSONObjectThrowsInsteadOfCrashing() {
      #expect(throws: EncodingError.self) {
        _ = try MiaMoreRequest.post(Self.path, jsonObject: ["at": Date()])
      }
    }

    @Test func attributionPayloadThatIsNotJSONThrows() async {
      let backend = StubBackend(["/v1/sdk/attribution": (200, "{}")])

      await #expect(throws: EncodingError.self) {
        try await sendAttribution(to: backend, payload: MiaMoreAttributionPayload(raw: ["install_time": Date()]))
      }
      #expect(backend.requests.isEmpty)
    }

    @Test func decodesTheResponse() async throws {
      let backend = StubBackend([Self.path: (200, #"{"name":"y","count":3}"#)])

      let echo = try await Self.makeClient(backend).send(.get(Self.path), decoding: Echo.self)

      #expect(echo == Echo(name: "y", count: 3))
    }

    @Test func decodesISODatesWithAndWithoutFractionalSeconds() async throws {
      let backend = StubBackend([Self.path: (200, #"{"at":"2026-01-02T03:04:05.5Z"}"#)])
      let fractional = try await Self.makeClient(backend).send(.get(Self.path), decoding: Dated.self)

      backend.respond(to: Self.path, with: (200, #"{"at":"2026-01-02T03:04:05Z"}"#))
      let whole = try await Self.makeClient(backend).send(.get(Self.path), decoding: Dated.self)

      #expect(abs(fractional.at.timeIntervalSince(whole.at) - 0.5) < 0.001)
    }

    @Test(arguments: [301, 400, 404, 500])
    func nonSuccessThrowsHTTPErrorWithStatusAndBody(status: Int) async throws {
      let backend = StubBackend([Self.path: (status, #"{"error":"nope"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        try await Self.makeClient(backend).send(.get(Self.path))
      }
      guard case .httpError(let gotStatus, let body) = error else {
        Issue.record("Expected httpError, got \(String(describing: error))")
        return
      }
      #expect(gotStatus == status)
      #expect(body == #"{"error":"nope"}"#)
    }

    @Test func responseReturnsNonSuccessWithoutThrowing() async throws {
      let backend = StubBackend([Self.path: (404, #"{"error":"not_linked"}"#)])

      let response = try await Self.makeClient(backend).response(for: .get(Self.path))

      #expect(response.status == 404)
      #expect(MiaMoreHTTP.backendErrorCode(in: response.data) == "not_linked")
    }

    @Test func transportFailureIsAURLError() async throws {
      let backend = StubBackend([Self.path: (StubBackend.offlineStatus, "")])

      await #expect(throws: URLError.self) {
        try await Self.makeClient(backend).send(.get(Self.path))
      }
    }
  }
}
