enum GrokSearchParameters {
    static func query(_ params: [String: JSONValue]) -> String? {
        guard params["name"] == "search", let args = params["arguments"]?.objectValue,
            args.count == 1, let query = args["q"]?.stringValue,
            (3...80).contains(query.utf8.count),
            query.wholeMatch(of: /[A-Za-z0-9]+( [A-Za-z0-9]+)*/) != nil
        else { return nil }
        if params.count == 2 { return query }
        guard params.count == 3, let trace = params["_meta"]?.objectValue, trace.count == 2,
            let conversation = trace["gen_ai.conversation.id"]?.stringValue,
            let call = trace["gen_ai.tool.call.id"]?.stringValue,
            conversation.utf8.count == 64, (1...128).contains(call.utf8.count),
            conversation.utf8.allSatisfy({ (33...126).contains($0) }),
            call.utf8.allSatisfy({ (33...126).contains($0) })
        else { return nil }
        return query
    }
}
