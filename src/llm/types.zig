pub const Message = struct {
    role: []const u8,
    content: []const u8,
};

pub const Choice = struct {
    index: i64,
    finish_reason: []const u8,
    message: Message,
};

pub const Usage = struct {
    prompt_tokens: i64,
    completion_tokens: i64,
    total_tokens: i64,
};

pub const ChatCompletionsResponse = struct {
    id: []const u8,
    object: []const u8,
    created: i64,
    model: []const u8,
    system_fingerprint: []const u8,
    choices: []const Choice,
    usage: Usage,
};
