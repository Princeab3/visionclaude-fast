import Foundation

@main
struct GrokChecks {
    static func main() throws {
        let history = (0...5).map { GrokAPI.Turn(question: "question\($0)", answer: "reply") }
        for jpeg in [nil, Data([0xff,0xd8,0xff,0xd9])] {
            let req = try GrokAPI.request(key: "fake-test-key", question: "test", mode: "describe", image: jpeg, history: history)
            precondition(req.url?.absoluteString == "https://api.x.ai/v1/responses")
            precondition(req.httpMethod == "POST")
            precondition(req.value(forHTTPHeaderField: "Authorization") == "Bearer fake-test-key")
            let raw = String(decoding: req.httpBody!, as: UTF8.self)
            precondition(!raw.contains("fake-test-key") && !raw.contains("question1"))
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            precondition(body["store"] as? Bool == false)
            let input = body["input"] as! [[String: Any]]
            precondition(input.count == 9)
            let parts = input.last!["content"] as! [[String: String]]
            precondition(parts.first?["text"] == "test")
            if let jpeg {
                precondition(parts.count == 2 && parts.last?["image_url"] == "data:image/jpeg;base64," + jpeg.base64EncodedString())
            } else {
                precondition(parts.count == 1 && !raw.contains("input_image"))
            }
        }
        let data = Data(#"{"output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"Hello"}]}]}"#.utf8)
        let answer = try GrokAPI.answer(data: data, status: 200)
        precondition(answer == "Hello")
        for status in [401,402,403,429,500,200] {
            do {
                _ = try GrokAPI.answer(data: Data(#"{"output":[]}"#.utf8), status: status)
                fatalError("Unexpected success")
            } catch is GrokAPI.Failure {}
        }
        print("Passed: text, JPEG, auth, history, storage, output parsing and errors")
    }
}
