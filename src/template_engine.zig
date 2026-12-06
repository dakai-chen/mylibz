const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn renderAlloc(allocator: Allocator, template: []const u8, context: *const Context) (Error || Allocator.Error)![]u8 {
    var w: Io.Writer.Allocating = .init(allocator);
    defer w.deinit();
    render(&w.writer, template, context) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        else => |e| return e,
    };
    return w.toOwnedSlice();
}

pub fn render(writer: *Io.Writer, template: []const u8, context: *const Context) (Error || Io.Writer.Error)!void {
    var cursor: usize = 0;
    while (cursor < template.len) switch (template[cursor]) {
        '{' => {
            if (cursor + 1 >= template.len) return error.InvalidTemplate;
            if (template[cursor + 1] == '{') {
                try writer.writeByte('{');
                cursor += 2;
                continue;
            }

            const open = cursor;
            const close = std.mem.findScalarPos(u8, template, open + 1, '}') orelse return error.InvalidTemplate;
            const key = template[open + 1 .. close];
            if (key.len == 0) return error.InvalidTemplate;
            if (std.mem.findScalar(u8, key, '{') != null) return error.InvalidTemplate;

            const value = context.map.get(key) orelse return error.MissingVariable;
            try value.format(writer);
            cursor = close + 1;
        },
        '}' => {
            if (cursor + 1 < template.len and template[cursor + 1] == '}') {
                try writer.writeByte('}');
                cursor += 2;
                continue;
            }
            return error.InvalidTemplate;
        },
        else => |c| {
            try writer.writeByte(c);
            cursor += 1;
        },
    };
}

pub const Value = union(enum) {
    string: []const u8,
    int: i64,
    uint: u64,
    float: f64,

    pub fn format(self: Value, writer: *Io.Writer) Io.Writer.Error!void {
        switch (self) {
            .string => |v| return writer.writeAll(v),
            .int => |v| return writer.print("{}", .{v}),
            .uint => |v| return writer.print("{}", .{v}),
            .float => |v| return writer.print("{}", .{v}),
        }
    }

    pub fn from(value: anytype) Value {
        const T = @TypeOf(value);
        if (T == Value) return value;

        return switch (@typeInfo(T)) {
            .float, .comptime_float => .{ .float = @floatCast(value) },
            .comptime_int => blk: {
                const i64_min = std.math.minInt(i64);
                const i64_max = std.math.maxInt(i64);
                const u64_min = std.math.minInt(u64);
                const u64_max = std.math.maxInt(u64);

                if (value >= i64_min and value <= i64_max) break :blk .{ .int = value };
                if (value >= u64_min and value <= u64_max) break :blk .{ .uint = value };

                @compileError("unsupported template argument: comptime_int literal out of range, must fit within i64 or u64");
            },
            .int => |i| blk: {
                if (i.bits > 64) {
                    @compileError("unsupported template argument type: " ++ @typeName(T) ++ " is wider than 64 bits");
                }
                break :blk if (i.signedness == .signed) .{ .int = value } else .{ .uint = value };
            },
            .pointer => |p| blk: {
                if (p.size == .slice and p.child == u8) break :blk .{ .string = value };
                if (p.size == .one) {
                    const child_info = @typeInfo(p.child);
                    if (child_info == .array and child_info.array.child == u8) {
                        break :blk .{ .string = value };
                    }
                }
                @compileError("unsupported template argument type: " ++ @typeName(T));
            },
            else => @compileError("unsupported template argument type: " ++ @typeName(T)),
        };
    }
};

pub const Context = struct {
    map: std.StringHashMapUnmanaged(Value),

    pub const empty: Context = .{ .map = .empty };

    pub fn fromStruct(allocator: std.mem.Allocator, args: anytype) Allocator.Error!Context {
        var map: std.StringHashMapUnmanaged(Value) = .empty;
        errdefer map.deinit(allocator);
        inline for (@typeInfo(@TypeOf(args)).@"struct".field_names) |field_name| {
            try map.put(allocator, field_name, Value.from(@field(args, field_name)));
        }
        return .{ .map = map };
    }

    pub fn deinit(self: *Context, allocator: std.mem.Allocator) void {
        self.map.deinit(allocator);
    }

    pub fn insert(self: *Context, allocator: std.mem.Allocator, key: []const u8, value: Value) Allocator.Error!void {
        return self.map.put(allocator, key, value);
    }

    pub fn remove(self: *Context, key: []const u8) bool {
        return self.map.remove(key);
    }
};

pub const Error = error{
    InvalidTemplate,
    MissingVariable,
};

test "render substitutes values and keeps surrounding text" {
    var context = try Context.fromStruct(std.testing.allocator, .{ .name = "Kimi", .age = @as(u32, 30) });
    defer context.deinit(std.testing.allocator);

    const out = try renderAlloc(std.testing.allocator, "Hello, {name}! You are {age}.", &context);
    defer std.testing.allocator.free(out);

    try std.testing.expectEqualStrings("Hello, Kimi! You are 30.", out);
}

test "render supports all Value variants" {
    var context = Context.empty;
    defer context.deinit(std.testing.allocator);

    try context.insert(std.testing.allocator, "s", .{ .string = "text" });
    try context.insert(std.testing.allocator, "i", .{ .int = -7 });
    try context.insert(std.testing.allocator, "u", .{ .uint = 42 });
    try context.insert(std.testing.allocator, "f", .{ .float = 1.5 });

    const out = try renderAlloc(std.testing.allocator, "{s}|{i}|{u}|{f}", &context);
    defer std.testing.allocator.free(out);

    try std.testing.expectEqualStrings("text|-7|42|1.5", out);
}

test "render handles empty templates and repeated placeholders" {
    var context: Context = .{ .map = .empty };
    defer context.deinit(std.testing.allocator);

    try context.insert(std.testing.allocator, "x", .{ .string = "ab" });

    const empty = try renderAlloc(std.testing.allocator, "", &context);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("", empty);

    const repeated = try renderAlloc(std.testing.allocator, "{x}{x}{x}", &context);
    defer std.testing.allocator.free(repeated);
    try std.testing.expectEqualStrings("ababab", repeated);
}

test "render treats doubled braces as literal braces" {
    var context: Context = .{ .map = .empty };
    defer context.deinit(std.testing.allocator);

    try context.insert(std.testing.allocator, "x", .{ .string = "v" });

    const out = try renderAlloc(std.testing.allocator, "{{{x}}} and {{x}}", &context);
    defer std.testing.allocator.free(out);

    try std.testing.expectEqualStrings("{v} and {x}", out);
}

test "render rejects malformed templates" {
    const malformed = [_][]const u8{
        "{",
        "{}",
        "{name",
        "a } b",
        "a }",
        "{a{b}",
        "{}}",
    };
    for (malformed) |template| {
        try std.testing.expectError(error.InvalidTemplate, renderAlloc(std.testing.allocator, template, &Context.empty));
    }
}

test "render reports missing variables" {
    try std.testing.expectError(error.MissingVariable, renderAlloc(std.testing.allocator, "{missing}", &Context.empty));

    var context = try Context.fromStruct(std.testing.allocator, .{ .present = "ok" });
    defer context.deinit(std.testing.allocator);

    try std.testing.expectError(error.MissingVariable, renderAlloc(std.testing.allocator, "{present}{absent}", &context));
}

test "Value.from converts supported Zig values" {
    try std.testing.expectEqualStrings("hi", Value.from("hi").string);
    try std.testing.expectEqualStrings("hi", Value.from(@as([]const u8, "hi")).string);

    const array = [_]u8{ 'h', 'i' };
    try std.testing.expectEqualStrings("hi", Value.from(&array).string);

    try std.testing.expectEqual(@as(i64, -3), Value.from(@as(i32, -3)).int);
    try std.testing.expectEqual(@as(u64, 7), Value.from(@as(u32, 7)).uint);
    try std.testing.expectEqual(@as(f64, 2.5), Value.from(@as(f32, 2.5)).float);

    const existing: Value = .{ .int = 5 };
    try std.testing.expect(std.meta.eql(existing, Value.from(existing)));
}

test "Context builds, mutates and removes entries" {
    var context = try Context.fromStruct(std.testing.allocator, .{
        .name = "Kimi",
        .age = @as(u32, 30),
        .ratio = 0.5,
    });
    defer context.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("Kimi", context.map.get("name").?.string);
    try std.testing.expectEqual(@as(u64, 30), context.map.get("age").?.uint);
    try std.testing.expectEqual(@as(f64, 0.5), context.map.get("ratio").?.float);
    try std.testing.expect(context.map.get("missing") == null);

    try context.insert(std.testing.allocator, "extra", .{ .string = "value" });
    try std.testing.expectEqualStrings("value", context.map.get("extra").?.string);

    try std.testing.expect(context.remove("extra"));
    try std.testing.expect(!context.remove("extra"));
    try std.testing.expect(context.map.get("extra") == null);
}

test "renderAlloc returns owned output and maps allocation failures" {
    var context = try Context.fromStruct(std.testing.allocator, .{ .name = "Kimi" });
    defer context.deinit(std.testing.allocator);

    const out = try renderAlloc(std.testing.allocator, "Hi {name}", &context);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("Hi Kimi", out);

    try std.testing.expectError(error.InvalidTemplate, renderAlloc(std.testing.allocator, "{", &context));
    try std.testing.expectError(error.MissingVariable, renderAlloc(std.testing.allocator, "{other}", &context));
    try std.testing.expectError(error.OutOfMemory, renderAlloc(.failing, "x", &context));
}
