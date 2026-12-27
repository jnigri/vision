import XCTest
@testable import Vision

final class RTSPMessagesTests: XCTestCase {
    func testDigestMatchesRFC2617Example() {
        let auth = Authenticator(challenges: [
            #"Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41""#
        ])
        let header = auth?.header(method: "GET", uri: "/dir/index.html", username: "Mufasa",
                                  password: "Circle Of Life", cnonce: "0a4f113b")
        XCTAssertEqual(header?.contains(#"response="6629fae49393a05397450978507c4ef1""#), true)
    }

    func testBasicAndUnknownChallenges() {
        XCTAssertEqual(Authenticator(challenges: ["Basic realm=\"x\""])?
            .header(method: "GET", uri: "/", username: "a", password: "b"), "Basic YTpi")
        XCTAssertNil(Authenticator(challenges: []))
    }

    func testVideoTrackSkipsAudio() {
        let track = VideoTrack(sdp: """
        v=0\r
        a=control:*\r
        m=audio 0 RTP/AVP 8\r
        a=control:trackID=1\r
        a=rtpmap:8 PCMA/8000\r
        m=video 0 RTP/AVP 98\r
        a=control:trackID=0\r
        a=rtpmap:98 H265/90000\r
        a=fmtp:98 profile-id=1;sprop-sps=QgE=;sprop-pps=RAE=;sprop-vps=QAE=\r
        m=application 0 RTP/AVP 107\r
        a=control:trackID=4\r
        """)
        XCTAssertEqual(track?.codec, .h265)
        XCTAssertEqual(track?.payloadType, 98)
        XCTAssertEqual(track?.parameterSets, [[0x42, 1], [0x44, 1], [0x40, 1]])
        XCTAssertEqual(track?.controlURL(base: "rtsp://h/x?a=1/"), "rtsp://h/x?a=1/trackID=0")
        XCTAssertNil(VideoTrack(sdp: "v=0\r\nm=audio 0 RTP/AVP 8\r\n"))
    }
}
