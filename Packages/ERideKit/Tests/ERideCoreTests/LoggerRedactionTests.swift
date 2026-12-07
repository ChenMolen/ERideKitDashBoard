import Foundation
import XCTest
@testable import ERideCore

final class LoggerRedactionTests: XCTestCase {
    func testCaseInsensitiveSecretRedactionAndRegexMasking() {
        let logger = AppLogger(maxCount: 600)
        logger.registerSecret("My_Super_Secret_Amap_Key_123456")

        // Case-insensitive secret replacement
        let out1 = logger.redact("GET https://restapi.amap.com/v3/test?key=my_super_secret_amap_key_123456&city=beijing")
        XCTAssertFalse(out1.lowercased().contains("my_super_secret_amap_key_123456"))
        XCTAssertTrue(out1.contains("[REDACTED_KEY]"))

        // Unregistered URL ?key= query masking
        let out2 = logger.redact("url?key=another_unregistered_key&foo=1")
        XCTAssertTrue(out2.contains("key=[REDACTED]"))
        XCTAssertFalse(out2.contains("another_unregistered_key"))

        // Assignment secret patterns: SN=, pwd=, authParam=, key1=, token=
        let registeredPwd = "AaBbCcDdEeFf00112233445566778899"
        logger.registerSecret(registeredPwd)
        let line = "SN=N9TESTSN000001 pwd=\(registeredPwd) authParam=2093fd09b70623581df77d074c9a2741 key1=secretKeyOne token=bearer_abc123"
        let out3 = logger.redact(line)
        XCTAssertFalse(out3.contains("N9TESTSN000001"))
        XCTAssertFalse(out3.lowercased().contains(registeredPwd.lowercased()))
        XCTAssertFalse(out3.contains("2093fd09b70623581df77d074c9a2741"))
        XCTAssertFalse(out3.contains("secretKeyOne"))
        XCTAssertFalse(out3.contains("bearer_abc123"))
        XCTAssertTrue(out3.contains("SN=[REDACTED]"))
        XCTAssertTrue(out3.contains("pwd=[REDACTED_KEY]"))
        XCTAssertTrue(out3.contains("authParam=[REDACTED]"))
        XCTAssertTrue(out3.contains("key1=[REDACTED]"))
        XCTAssertTrue(out3.contains("token=[REDACTED]"))
    }

    func testHex32And64RedactionPreservesUUIDs() {
        let logger = AppLogger()
        let uuid = "11111111-2222-3333-4444-555555555555"
        let hex32 = "00112233445566778899aabbccddeeff"
        let hex64 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

        let out = logger.redact("device=\(uuid) key32=\(hex32) raw64 \(hex64)")
        XCTAssertTrue(out.contains(uuid), "Hyphenated UUIDs must not be redacted")
        XCTAssertFalse(out.contains(hex32))
        XCTAssertFalse(out.contains(hex64))
        XCTAssertTrue(out.contains("[REDACTED_HEX]"))
    }

    func testRingBuffer600CapAndConcurrentLogging() async {
        let logger = AppLogger(maxCount: 600)
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<100 {
                        logger.log("w\(worker)-\(i) pwd=secret_\(worker)_\(i)", category: "TEST")
                    }
                }
            }
        }

        XCTAssertEqual(logger.allEntries.count, 600)
        XCTAssertEqual(logger.recentEntries.count, 120)
        let exported = logger.exportText()
        XCTAssertFalse(exported.contains("secret_"))
        XCTAssertTrue(exported.contains("pwd=[REDACTED]"))
    }

    func testQuotedValuesAndUnderscorePrefixedKeysRedaction() {
        let logger = AppLogger()
        logger.registerSecret("My_Registered_Secret_123")

        // Quoted values
        let quotedOut = logger.redact(#"auth payload: pwd="supersecret" token='myprivatetoken'"#)
        XCTAssertFalse(quotedOut.contains("supersecret"))
        XCTAssertFalse(quotedOut.contains("myprivatetoken"))
        XCTAssertTrue(quotedOut.contains(#"pwd="[REDACTED]""#))
        XCTAssertTrue(quotedOut.contains("token='[REDACTED]'"))

        // Underscore-prefixed & camelCase suffix keys
        let prefixedOut = logger.redact(#"header access_token=leak123456 auth_token="secret2" api_key1='secret3' deviceSN=SN998877"#)
        XCTAssertFalse(prefixedOut.contains("leak123456"))
        XCTAssertFalse(prefixedOut.contains("secret2"))
        XCTAssertFalse(prefixedOut.contains("secret3"))
        XCTAssertFalse(prefixedOut.contains("SN998877"))
        XCTAssertTrue(prefixedOut.contains("access_token=[REDACTED]"))
        XCTAssertTrue(prefixedOut.contains(#"auth_token="[REDACTED]""#))
        XCTAssertTrue(prefixedOut.contains("api_key1='[REDACTED]'"))
        XCTAssertTrue(prefixedOut.contains("deviceSN=[REDACTED]"))

        // Registered secret inside quotes preserves [REDACTED_KEY]
        let regQuoted = logger.redact(#"pwd="My_Registered_Secret_123""#)
        XCTAssertFalse(regQuoted.contains("My_Registered_Secret_123"))
        XCTAssertTrue(regQuoted.contains(#"pwd="[REDACTED_KEY]""#))

        // Unterminated quote still redacts secret (both single-token and multi-word to EOL)
        let unterminated = logger.redact(#"pwd="unterminated_secret"#)
        XCTAssertFalse(unterminated.contains("unterminated_secret"))
        XCTAssertTrue(unterminated.contains("[REDACTED]"))

        let unterminatedMultiWord = logger.redact(#"log: pwd="unterminated secret"#)
        XCTAssertFalse(unterminatedMultiWord.contains("unterminated"))
        XCTAssertFalse(unterminatedMultiWord.contains("secret"))
        XCTAssertTrue(unterminatedMultiWord.contains(#"pwd="[REDACTED]""#))

        // Escaped quotes inside double- and single-quoted secrets do not leak suffix
        let escapedQuoted = logger.redact(#"log: pwd="abc\"def" token='x\'y'"#)
        XCTAssertFalse(escapedQuoted.contains("abc"))
        XCTAssertFalse(escapedQuoted.contains("def"))
        XCTAssertFalse(escapedQuoted.contains("x\\'y"))
        XCTAssertFalse(escapedQuoted.contains("'y'"))
        XCTAssertTrue(escapedQuoted.contains(#"pwd="[REDACTED]""#))
        XCTAssertTrue(escapedQuoted.contains("token='[REDACTED]'"))

        // URL api_key= / _key= query parameters redact while preserving trailing query params
        let urlApiKey = logger.redact("GET https://example.com/nav?api_key=SECRET_API_KEY_99&foo=bar")
        XCTAssertFalse(urlApiKey.contains("SECRET_API_KEY_99"))
        XCTAssertTrue(urlApiKey.contains("api_key=[REDACTED]&foo=bar"))

        // Empty quotes followed by SN= still redact SN= cleanly, and UUIDs stay intact
        let uuid = "11111111-2222-3333-4444-555555555555"
        let emptyAndSN = logger.redact(#"pwd="" SN=SN_TRAILING_99 id=\#(uuid)"#)
        XCTAssertTrue(emptyAndSN.contains(#"pwd="""#))
        XCTAssertFalse(emptyAndSN.contains("SN_TRAILING_99"))
        XCTAssertTrue(emptyAndSN.contains("SN=[REDACTED]"))
        XCTAssertTrue(emptyAndSN.contains(uuid))
    }

    func testPartialPrefixRegisteredSecretDoesNotBypassFullFieldRedaction() {
        let logger = AppLogger()
        logger.registerSecret("Prefix123")

        // R3-LOG5a: Quoted secret whose prefix matches a registered secret
        let quotedDouble = logger.redact(#"pwd="Prefix123 more_secret""#)
        XCTAssertEqual(quotedDouble, #"pwd="[REDACTED]""#)
        XCTAssertFalse(quotedDouble.contains("more_secret"))
        XCTAssertFalse(quotedDouble.contains("Prefix123"))

        let quotedSingle = logger.redact("token='Prefix123 more_secret'")
        XCTAssertEqual(quotedSingle, "token='[REDACTED]'")
        XCTAssertFalse(quotedSingle.contains("more_secret"))
        XCTAssertFalse(quotedSingle.contains("Prefix123"))

        // Unterminated quoted secret whose prefix matches a registered secret
        let unterminatedDouble = logger.redact(#"pwd="Prefix123 more_secret"#)
        XCTAssertEqual(unterminatedDouble, #"pwd="[REDACTED]""#)
        XCTAssertFalse(unterminatedDouble.contains("more_secret"))

        let unterminatedSingle = logger.redact("token='Prefix123 more_secret")
        XCTAssertEqual(unterminatedSingle, "token='[REDACTED]'")
        XCTAssertFalse(unterminatedSingle.contains("more_secret"))

        // R3-LOG5b: Unquoted secret whose prefix/suffix matches a registered secret
        let unquoted = logger.redact("pwd=Prefix123_rest_of_secret")
        XCTAssertEqual(unquoted, "pwd=[REDACTED]")
        XCTAssertFalse(unquoted.contains("_rest_of_secret"))
        XCTAssertFalse(unquoted.contains("Prefix123"))

        let bracketedPartial = logger.redact("[pwd=Prefix123_rest_of_secret]")
        XCTAssertEqual(bracketedPartial, "[pwd=[REDACTED]]")
        XCTAssertFalse(bracketedPartial.contains("_rest_of_secret"))

        let suffixRegistered = logger.redact("pwd=secret_Prefix123")
        XCTAssertEqual(suffixRegistered, "pwd=[REDACTED]")
        XCTAssertFalse(suffixRegistered.contains("secret_"))

        // R3-LOG5c: URL query secret whose prefix matches a registered secret
        let urlOut = logger.redact("https://example.com/nav?api_key=Prefix123_rest_of_key&foo=bar")
        XCTAssertEqual(urlOut, "https://example.com/nav?api_key=[REDACTED]&foo=bar")
        XCTAssertFalse(urlOut.contains("_rest_of_key"))
        XCTAssertFalse(urlOut.contains("Prefix123"))

        // Exact standalone registered secret still preserves [REDACTED_KEY]
        XCTAssertEqual(logger.redact(#"pwd="Prefix123""#), #"pwd="[REDACTED_KEY]""#)
        XCTAssertEqual(logger.redact("token='Prefix123'"), "token='[REDACTED_KEY]'")
        XCTAssertEqual(logger.redact("pwd=Prefix123"), "pwd=[REDACTED_KEY]")
        XCTAssertEqual(logger.redact("[pwd=Prefix123]"), "[pwd=[REDACTED_KEY]]")
        XCTAssertEqual(
            logger.redact("https://example.com/nav?api_key=Prefix123&foo=bar"),
            "https://example.com/nav?api_key=[REDACTED_KEY]&foo=bar"
        )
        XCTAssertEqual(logger.redact(#"pwd="Prefix123"#), #"pwd="[REDACTED_KEY]"#)
    }

    func testJSONColonDelimitedSecretsSnakeCaseAuthParamAndShortSNHexRedacted() {
        let logger = AppLogger()

        // 1. Compact JSON with colon-delimited secrets including snake_case auth_param & short SN
        let jsonPayload = #"{"sn":"N2GSA2501A0001","pwd":"shortPwd1","auth_param":"rawAuthSecret","key1":"myKeyOne","token":"tokSecret123"}"#
        let out = logger.redact(jsonPayload)
        XCTAssertFalse(out.contains("N2GSA2501A0001"))
        XCTAssertFalse(out.contains("shortPwd1"))
        XCTAssertFalse(out.contains("rawAuthSecret"))
        XCTAssertFalse(out.contains("myKeyOne"))
        XCTAssertFalse(out.contains("tokSecret123"))
        XCTAssertEqual(
            out,
            #"{"sn":"[REDACTED]","pwd":"[REDACTED]","auth_param":"[REDACTED]","key1":"[REDACTED]","token":"[REDACTED]"}"#
        )
        XCTAssertEqual(logger.redact(out), out, "JSON redaction must be idempotent")

        // 2. Pretty-printed NinebotCredential exportJSON layout with 28-hex-char snHex & sn_hex/pwd_hex/auth_param_hex/api_secret
        let prettyExport = """
        {
          "adv_version" : 3,
          "auth_param" : "",
          "auth_param_hex" : "0102030405060708",
          "bt_name" : "ERideDemo",
          "pwd" : "aabbccddeeff00112233445566778899",
          "pwd_hex" : "shortPwdHex99",
          "sn" : "4e32475341323530314130303031",
          "sn_hex" : "4e32475341",
          "api_secret" : "topSecretApi88"
        }
        """
        let prettyOut = logger.redact(prettyExport)
        XCTAssertFalse(prettyOut.contains("0102030405060708"))
        XCTAssertFalse(prettyOut.contains("aabbccddeeff00112233445566778899"))
        XCTAssertFalse(prettyOut.contains("shortPwdHex99"))
        XCTAssertFalse(prettyOut.contains("4e32475341323530314130303031"))
        XCTAssertFalse(prettyOut.contains("4e32475341"))
        XCTAssertFalse(prettyOut.contains("topSecretApi88"))
        XCTAssertTrue(prettyOut.contains(#""auth_param" : """#))
        XCTAssertTrue(prettyOut.contains(#""sn" : "[REDACTED]""#))
        XCTAssertTrue(prettyOut.contains(#""pwd" : "[REDACTED]""#))
        XCTAssertTrue(prettyOut.contains(#""bt_name" : "ERideDemo""#))
        XCTAssertEqual(logger.redact(prettyOut), prettyOut)

        // 3. Snake_case auth_param= in URL queries and colon-delimited logs
        let queryOut = logger.redact("https://example.com?auth_param=rawAuthSecret&sn=N2GSA2501A0001")
        XCTAssertFalse(queryOut.contains("rawAuthSecret"))
        XCTAssertFalse(queryOut.contains("N2GSA2501A0001"))
        XCTAssertEqual(queryOut, "https://example.com?auth_param=[REDACTED]&sn=[REDACTED]")

        // 4. Empty JSON secret preserves empty string without bleeding into next field
        let emptyFieldJSON = #"{"sn":"","pwd":"realSecret1"}"#
        let emptyOut = logger.redact(emptyFieldJSON)
        XCTAssertEqual(emptyOut, #"{"sn":"","pwd":"[REDACTED]"}"#)
    }

    func testPasswordApiKeyAndBearerRedactionPreservesBenignFields() {
        let logger = AppLogger()

        let urlOut = logger.redact("https://example.com/auth?password=MyRawPassword99&user=bob")
        XCTAssertFalse(urlOut.contains("MyRawPassword99"))
        XCTAssertEqual(urlOut, "https://example.com/auth?password=[REDACTED]&user=bob")

        let jsonAPIKeyOut = logger.redact(#"{"apiKey":"MY_AMAP_KEY_XYZ","status":"1"}"#)
        XCTAssertFalse(jsonAPIKeyOut.contains("MY_AMAP_KEY_XYZ"))
        XCTAssertEqual(jsonAPIKeyOut, #"{"apiKey":"[REDACTED]","status":"1"}"#)

        let jsonPasswordOut = logger.redact(#"{"password":"SuperSecretPass88","bt_name":"ERideDemo"}"#)
        XCTAssertFalse(jsonPasswordOut.contains("SuperSecretPass88"))
        XCTAssertEqual(jsonPasswordOut, #"{"password":"[REDACTED]","bt_name":"ERideDemo"}"#)

        let kvPasswordOut = logger.redact("login failed password=MyPlainPassword77 retry=1")
        XCTAssertFalse(kvPasswordOut.contains("MyPlainPassword77"))
        XCTAssertEqual(kvPasswordOut, "login failed password=[REDACTED] retry=1")

        let ffc0Out = logger.redact("ffc0Password=LingboFFC0Pass99 reason=ok")
        XCTAssertFalse(ffc0Out.contains("LingboFFC0Pass99"))
        XCTAssertEqual(ffc0Out, "ffc0Password=[REDACTED] reason=ok")

        let bearerOut = logger.redact("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig")
        XCTAssertFalse(bearerOut.contains("eyJhbGciOiJIUzI1NiJ9.payload.sig"))
        XCTAssertEqual(bearerOut, "Authorization: Bearer [REDACTED]")
        XCTAssertEqual(logger.redact(bearerOut), bearerOut, "Bearer redaction must be idempotent")

        let jsonBearerOut = logger.redact(#"{"Authorization":"Bearer secret.jwt.token","status":"ok"}"#)
        XCTAssertFalse(jsonBearerOut.contains("secret.jwt.token"))
        XCTAssertEqual(jsonBearerOut, #"{"Authorization":"Bearer [REDACTED]","status":"ok"}"#)

        let passAndBenignOut = logger.redact("pass=SecretPass1 user_pass=SecretPass2 compass=north bypass=true passenger=2")
        XCTAssertFalse(passAndBenignOut.contains("SecretPass1"))
        XCTAssertFalse(passAndBenignOut.contains("SecretPass2"))
        XCTAssertEqual(passAndBenignOut, "pass=[REDACTED] user_pass=[REDACTED] compass=north bypass=true passenger=2")
    }
}
