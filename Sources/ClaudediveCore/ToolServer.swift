import Foundation

/// The Mac's controls as an MCP server, for a model that runs outside this process. Every call goes
/// through the agent, so the same safety rules and approvals apply.
@MainActor
public final class ToolServer {
    private let agent: Agent

    public init(agent: Agent) { self.agent = agent }

    public func handle(_ message: JSON) async -> JSON? {
        // Notifications have no id and get no answer.
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? JSON ?? [:]
        func reply(_ result: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": result] }
        switch method {
        case "initialize":
            return reply(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                          "capabilities": ["tools": JSON()],
                          "serverInfo": ["name": "claudedive", "version": "0.1.0"]])
        case "ping": return reply([:])
        case "tools/list": return reply(["tools": Self.tools])
        case "tools/call":
            let outcome = await agent.execute(params["name"] as? String ?? "",
                                              params["arguments"] as? JSON ?? [:])
            let content: [JSON] = outcome.content.map { block in
                guard let source = block["source"] as? JSON else { return block }
                return ["type": "image", "data": source["data"] ?? "", "mimeType": source["media_type"] ?? ""]
            }
            return reply(["content": content, "isError": outcome.isError])
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method"]]
        }
    }

    static var tools: [JSON] {
        func tool(_ name: String, _ description: String, _ properties: JSON = [:],
                  required: [String] = []) -> JSON {
            ["name": name, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": required]]
        }
        let number: JSON = ["type": "number"]
        let point: JSON = ["type": "array", "items": number, "description": "[x, y] in screenshot pixels"]
        let keys: JSON = ["type": "string", "description": "Key or combination, e.g. Return or super+s"]
        let held: JSON = ["type": "string", "description": "Modifier keys to hold, e.g. super+shift"]
        let clicks = ["left_click", "right_click", "middle_click", "double_click", "triple_click"].map {
            tool($0, "\($0.replacingOccurrences(of: "_", with: " ")) at a point, or where the pointer is.",
                 ["coordinate": point, "text": held])
        }
        return [
            tool("screenshot", "Capture the display."),
            tool("zoom", "Look closely at a region.",
                 ["region": ["type": "array", "items": number, "description": "[x0, y0, x1, y1]"]],
                 required: ["region"]),
        ] + clicks + [
            tool("left_click_drag", "Drag between two points.",
                 ["start_coordinate": point, "coordinate": point, "text": held],
                 required: ["start_coordinate", "coordinate"]),
            tool("mouse_move", "Move the pointer.", ["coordinate": point], required: ["coordinate"]),
            tool("cursor_position", "Where the pointer is."),
            tool("scroll", "Scroll.",
                 ["coordinate": point, "scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                  "scroll_amount": number, "text": held], required: ["scroll_direction"]),
            tool("type", "Type text.", ["text": ["type": "string"]], required: ["text"]),
            tool("key", "Press a key.", ["text": keys, "repeat": number], required: ["text"]),
            tool("hold_key", "Hold a key.", ["text": keys, "duration": number], required: ["text", "duration"]),
            tool("wait", "Wait some seconds.", ["duration": number], required: ["duration"]),
        ] + Agent.customTools.map {
            ["name": $0["name"]!, "description": $0["description"]!, "inputSchema": $0["input_schema"]!]
        }
    }
}
