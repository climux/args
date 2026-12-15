const std = @import("std");

pub const Flag = struct {
    name: []const u8,
    short: ?u8 = null,
    about: []const u8 = "",
    kind: Kind = .string,
    default_value: ?[]const u8 = null,

    pub const Kind = enum { bool, string };
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    command: *const Command,
    positionals: []const []const u8,
    flags: std.StringHashMapUnmanaged([]const u8) = .empty,
    bools: std.StringHashMapUnmanaged(bool) = .empty,

    pub fn flag(self: *const Context, name: []const u8) ?[]const u8 {
        return self.flags.get(name);
    }

    pub fn flagBool(self: *const Context, name: []const u8) bool {
        return self.bools.get(name) orelse false;
    }

    pub fn deinit(self: *Context) void {
        self.flags.deinit(self.allocator);
        self.bools.deinit(self.allocator);
        self.allocator.free(self.positionals);
    }
};

pub const Error = error{
    UnknownFlag,
    MissingValue,
    UnknownCommand,
};

pub const Command = struct {
    name: []const u8,
    about: []const u8 = "",
    run: ?*const fn (*Context) anyerror!void = null,
    commands: []const *const Command = &.{},
    flags: []const Flag = &.{},

    pub fn execute(self: *const Command, allocator: std.mem.Allocator, argv: []const []const u8) anyerror!void {
        var parsed = try self.parse(allocator, argv);
        defer parsed.deinit();

        if (parsed.help_requested) {
            try parsed.help_target.printHelp();
            return;
        }
        if (parsed.subcommand) |sub| {
            // sub.argv holds args after the subcommand name
            return sub.cmd.execute(allocator, sub.argv);
        }
        if (self.run) |run_fn| {
            var ctx = parsed.context;
            // prevent double-free: transfer ownership to ctx used by run
            parsed.owned = false;
            defer ctx.deinit();
            return run_fn(&ctx);
        }
        if (self.commands.len > 0 and parsed.context.positionals.len > 0) {
            try self.printHelp();
            return Error.UnknownCommand;
        }
        try self.printHelp();
    }

    const SubDispatch = struct {
        cmd: *const Command,
        argv: []const []const u8,
    };

    const Parsed = struct {
        context: Context,
        help_requested: bool = false,
        help_target: *const Command = undefined,
        subcommand: ?SubDispatch = null,
        owned: bool = true,

        fn deinit(self: *Parsed) void {
            if (self.owned) self.context.deinit();
        }
    };

    fn parse(self: *const Command, allocator: std.mem.Allocator, argv: []const []const u8) anyerror!Parsed {
        var flags: std.StringHashMapUnmanaged([]const u8) = .empty;
        errdefer flags.deinit(allocator);
        var bools: std.StringHashMapUnmanaged(bool) = .empty;
        errdefer bools.deinit(allocator);

        for (self.flags) |f| {
            switch (f.kind) {
                .bool => try bools.put(allocator, f.name, false),
                .string => if (f.default_value) |dv| try flags.put(allocator, f.name, dv),
            }
        }
        try bools.put(allocator, "help", false);

        var positionals: std.ArrayList([]const u8) = .empty;
        errdefer positionals.deinit(allocator);

        var i: usize = 0;
        var stop_flags = false;
        while (i < argv.len) {
            const arg = argv[i];
            if (!stop_flags and std.mem.eql(u8, arg, "--")) {
                stop_flags = true;
                i += 1;
                continue;
            }
            if (!stop_flags and std.mem.startsWith(u8, arg, "--")) {
                const body = arg[2..];
                if (std.mem.indexOfScalar(u8, body, '=')) |eq| {
                    const name = body[0..eq];
                    const val = body[eq + 1 ..];
                    try self.applyLong(allocator, &flags, &bools, name, .{ .value = val });
                } else {
                    const name = body;
                    if (std.mem.eql(u8, name, "help")) {
                        try bools.put(allocator, "help", true);
                    } else if (self.findFlag(name)) |f| {
                        switch (f.kind) {
                            .bool => try bools.put(allocator, f.name, true),
                            .string => {
                                i += 1;
                                if (i >= argv.len) {
                                    return Error.MissingValue;
                                }
                                try flags.put(allocator, f.name, argv[i]);
                            },
                        }
                    } else {
                        return Error.UnknownFlag;
                    }
                }
                i += 1;
                continue;
            }
            if (!stop_flags and arg.len == 2 and arg[0] == '-' and arg[1] != '-') {
                const short = arg[1];
                if (short == 'h') {
                    try bools.put(allocator, "help", true);
                } else if (self.findShort(short)) |f| {
                    switch (f.kind) {
                        .bool => try bools.put(allocator, f.name, true),
                        .string => {
                            i += 1;
                            if (i >= argv.len) {
                                return Error.MissingValue;
                            }
                            try flags.put(allocator, f.name, argv[i]);
                        },
                    }
                } else {
                    return Error.UnknownFlag;
                }
                i += 1;
                continue;
            }

            if (positionals.items.len == 0) {
                if (std.mem.eql(u8, arg, "help")) {
                    const rest = argv[i + 1 ..];
                    const target: *const Command = if (rest.len > 0 and self.findCommand(rest[0]) != null)
                        self.findCommand(rest[0]).?
                    else
                        self;
                    return .{
                        .context = .{
                            .allocator = allocator,
                            .command = self,
                            .positionals = try positionals.toOwnedSlice(allocator),
                            .flags = flags,
                            .bools = bools,
                        },
                        .help_requested = true,
                        .help_target = target,
                    };
                }
                if (self.findCommand(arg)) |sub| {
                    return .{
                        .context = .{
                            .allocator = allocator,
                            .command = self,
                            .positionals = try positionals.toOwnedSlice(allocator),
                            .flags = flags,
                            .bools = bools,
                        },
                        .subcommand = .{ .cmd = sub, .argv = argv[i + 1 ..] },
                    };
                }
            }

            try positionals.append(allocator, arg);
            i += 1;
        }

        return .{
            .context = .{
                .allocator = allocator,
                .command = self,
                .positionals = try positionals.toOwnedSlice(allocator),
                .flags = flags,
                .bools = bools,
            },
        };
    }

    const LongVal = union(enum) { none, value: []const u8 };

    fn applyLong(
        self: *const Command,
        allocator: std.mem.Allocator,
        flags: *std.StringHashMapUnmanaged([]const u8),
        bools: *std.StringHashMapUnmanaged(bool),
        name: []const u8,
        val: LongVal,
    ) anyerror!void {
        if (std.mem.eql(u8, name, "help")) {
            try bools.put(allocator, "help", true);
            return;
        }
        const f = self.findFlag(name) orelse {
            return Error.UnknownFlag;
        };
        switch (f.kind) {
            .bool => {
                const b = switch (val) {
                    .value => |v| parseBool(v),
                    .none => true,
                };
                try bools.put(allocator, f.name, b);
            },
            .string => {
                const v = switch (val) {
                    .value => |x| x,
                    .none => {
                        return Error.MissingValue;
                    },
                };
                try flags.put(allocator, f.name, v);
            },
        }
    }

    pub fn printHelp(self: *const Command) !void {
        if (self.about.len > 0) {
            std.debug.print("{s}\n\n", .{self.about});
        }
        std.debug.print("Usage:\n  {s}", .{self.name});
        if (self.flags.len > 0) std.debug.print(" [flags]", .{});
        if (self.commands.len > 0) std.debug.print(" [command]", .{});
        std.debug.print("\n", .{});

        if (self.commands.len > 0) {
            std.debug.print("\nCommands:\n", .{});
            for (self.commands) |c| {
                std.debug.print("  {s:<16} {s}\n", .{ c.name, c.about });
            }
        }

        if (self.flags.len > 0 or true) {
            std.debug.print("\nFlags:\n", .{});
            for (self.flags) |f| {
                if (f.short) |s| {
                    std.debug.print("  -{c}, --{s:<16} {s}\n", .{ s, f.name, f.about });
                } else {
                    std.debug.print("      --{s:<16} {s}\n", .{ f.name, f.about });
                }
            }
            std.debug.print("  -h, --help{s:17} Show help\n", .{""});
        }
    }

    fn findFlag(self: *const Command, name: []const u8) ?Flag {
        for (self.flags) |f| if (std.mem.eql(u8, f.name, name)) return f;
        return null;
    }

    fn findShort(self: *const Command, short: u8) ?Flag {
        for (self.flags) |f| if (f.short) |s| {
            if (s == short) return f;
        };
        return null;
    }

    fn findCommand(self: *const Command, name: []const u8) ?*const Command {
        for (self.commands) |c| if (std.mem.eql(u8, c.name, name)) return c;
        return null;
    }
};

fn parseBool(val: []const u8) bool {
    return !(std.mem.eql(u8, val, "false") or std.mem.eql(u8, val, "0") or std.mem.eql(u8, val, "no"));
}

test "parse flags and positionals" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "greet",
        .about = "Greet someone",
        .flags = &.{
            .{ .name = "name", .short = 'n', .kind = .string, .about = "Name to greet" },
            .{ .name = "loud", .short = 'l', .kind = .bool, .about = "Uppercase" },
        },
        .run = struct {
            fn run(ctx: *Context) !void {
                try std.testing.expectEqualStrings("world", ctx.flag("name").?);
                try std.testing.expect(ctx.flagBool("loud"));
                try std.testing.expectEqual(@as(usize, 1), ctx.positionals.len);
                try std.testing.expectEqualStrings("extra", ctx.positionals[0]);
            }
        }.run,
    };
    try cmd.execute(alloc, &.{ "--name", "world", "-l", "extra" });
}

test "subcommand dispatch" {
    const alloc = std.testing.allocator;
    const sub = Command{
        .name = "hello",
        .about = "Say hello",
        .run = struct {
            fn run(ctx: *Context) !void {
                try std.testing.expectEqualStrings("zig", ctx.flag("who").?);
            }
        }.run,
        .flags = &.{
            .{ .name = "who", .kind = .string, .default_value = "world" },
        },
    };
    const root = Command{
        .name = "app",
        .about = "Test app",
        .commands = &.{&sub},
    };
    try root.execute(alloc, &.{ "hello", "--who", "zig" });
}

test "unknown flag errors" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "x" };
    try std.testing.expectError(Error.UnknownFlag, cmd.execute(alloc, &.{"--nope"}));
}
