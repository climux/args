const std = @import("std");

pub const Flag = struct {
    name: []const u8,
    short: ?u8 = null,
    about: []const u8 = "",
    kind: Kind = .string,
    default_value: ?[]const u8 = null,
    persistent: bool = false,
    required: bool = false,

    pub const Kind = enum { bool, string, int, float };
};

pub const Diag = struct {
    arg: []const u8 = "",
    value: []const u8 = "",
};

pub const RunOptions = struct {
    userdata: ?*anyopaque = null,
    diag: ?*Diag = null,
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    command: *const Command,
    positionals: []const []const u8,
    flags: std.StringHashMapUnmanaged([]const u8) = .empty,
    bools: std.StringHashMapUnmanaged(bool) = .empty,
    ints: std.StringHashMapUnmanaged(i64) = .empty,
    floats: std.StringHashMapUnmanaged(f64) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    userdata: ?*anyopaque = null,

    pub fn flag(self: *const Context, name: []const u8) ?[]const u8 {
        return self.flags.get(name);
    }

    pub fn flagBool(self: *const Context, name: []const u8) bool {
        return self.bools.get(name) orelse false;
    }

    pub fn flagInt(self: *const Context, name: []const u8) ?i64 {
        return self.ints.get(name);
    }

    pub fn flagFloat(self: *const Context, name: []const u8) ?f64 {
        return self.floats.get(name);
    }

    pub fn deinit(self: *Context) void {
        self.flags.deinit(self.allocator);
        self.bools.deinit(self.allocator);
        self.ints.deinit(self.allocator);
        self.floats.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.allocator.free(self.positionals);
    }
};

pub const Error = error{
    UnknownFlag,
    MissingValue,
    UnknownCommand,
    InvalidValue,
    MissingRequiredFlag,
};

pub const Command = struct {
    name: []const u8,
    about: []const u8 = "",
    run: ?*const fn (*Context) anyerror!u8 = null,
    commands: []const *const Command = &.{},
    flags: []const Flag = &.{},
    help: ?[]const u8 = null,
    on_unknown_command: ?*const fn (*const Command, []const u8) anyerror!u8 = null,

    pub fn execute(self: *const Command, allocator: std.mem.Allocator, argv: []const []const u8) anyerror!u8 {
        return self.executeOpts(allocator, argv, .{});
    }

    pub fn executeWith(self: *const Command, allocator: std.mem.Allocator, argv: []const []const u8, userdata: ?*anyopaque) anyerror!u8 {
        return self.executeOpts(allocator, argv, .{ .userdata = userdata });
    }

    pub fn executeOpts(self: *const Command, allocator: std.mem.Allocator, argv: []const []const u8, opts: RunOptions) anyerror!u8 {
        return self.exec(allocator, argv, &.{}, null, null, null, null, null, opts);
    }

    fn exec(
        self: *const Command,
        allocator: std.mem.Allocator,
        argv: []const []const u8,
        inherited: []const Flag,
        inherited_flags: ?*const std.StringHashMapUnmanaged([]const u8),
        inherited_bools: ?*const std.StringHashMapUnmanaged(bool),
        inherited_ints: ?*const std.StringHashMapUnmanaged(i64),
        inherited_floats: ?*const std.StringHashMapUnmanaged(f64),
        inherited_seen: ?*const std.StringHashMapUnmanaged(void),
        opts: RunOptions,
    ) anyerror!u8 {
        var parsed = self.parse(allocator, argv, inherited, inherited_flags, inherited_bools, inherited_ints, inherited_floats, inherited_seen, opts) catch |err| {
            return err;
        };
        defer parsed.deinit();

        if (parsed.help_requested) {
            try parsed.help_target.printHelp();
            return 0;
        }
        if (parsed.subcommand) |sub| {
            const next = try collectPersistent(allocator, self.flags, inherited);
            defer if (next.len > 0) allocator.free(next);
            return sub.cmd.exec(allocator, sub.argv, next, &parsed.context.flags, &parsed.context.bools, &parsed.context.ints, &parsed.context.floats, &parsed.context.seen, opts);
        }
        if (self.commands.len > 0 and parsed.context.positionals.len > 0) {
            const name = parsed.context.positionals[0];
            if (opts.diag) |d| d.* = .{ .arg = name };
            if (self.on_unknown_command) |hook| {
                parsed.owned = false;
                var ctx = parsed.context;
                defer ctx.deinit();
                return hook(self, name);
            }
            try self.printHelp();
            return Error.UnknownCommand;
        }
        if (self.run) |run_fn| {
            checkRequired(self.flags, inherited, &parsed.context.seen, opts.diag) catch |err| return err;
            var ctx = parsed.context;
            parsed.owned = false;
            defer ctx.deinit();
            return run_fn(&ctx);
        }
        try self.printHelp();
        return 0;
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

    fn parse(
        self: *const Command,
        allocator: std.mem.Allocator,
        argv: []const []const u8,
        inherited: []const Flag,
        inherited_flags: ?*const std.StringHashMapUnmanaged([]const u8),
        inherited_bools: ?*const std.StringHashMapUnmanaged(bool),
        inherited_ints: ?*const std.StringHashMapUnmanaged(i64),
        inherited_floats: ?*const std.StringHashMapUnmanaged(f64),
        inherited_seen: ?*const std.StringHashMapUnmanaged(void),
        opts: RunOptions,
    ) anyerror!Parsed {
        const userdata = opts.userdata;
        const diag = opts.diag;
        var flags: std.StringHashMapUnmanaged([]const u8) = .empty;
        errdefer flags.deinit(allocator);
        var bools: std.StringHashMapUnmanaged(bool) = .empty;
        errdefer bools.deinit(allocator);
        var ints: std.StringHashMapUnmanaged(i64) = .empty;
        errdefer ints.deinit(allocator);
        var floats: std.StringHashMapUnmanaged(f64) = .empty;
        errdefer floats.deinit(allocator);
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        errdefer seen.deinit(allocator);

        for (self.flags) |f| {
            try putDefault(allocator, &flags, &bools, &ints, &floats, f);
        }
        for (inherited) |f| {
            try putDefault(allocator, &flags, &bools, &ints, &floats, f);
        }
        for (inherited) |f| {
            switch (f.kind) {
                .string => if (inherited_flags) |m| {
                    if (m.get(f.name)) |v| try flags.put(allocator, f.name, v);
                },
                .bool => if (inherited_bools) |m| {
                    if (m.get(f.name)) |v| try bools.put(allocator, f.name, v);
                },
                .int => if (inherited_ints) |m| {
                    if (m.get(f.name)) |v| try ints.put(allocator, f.name, v);
                },
                .float => if (inherited_floats) |m| {
                    if (m.get(f.name)) |v| try floats.put(allocator, f.name, v);
                },
            }
            if (inherited_seen) |m| {
                if (m.contains(f.name)) try seen.put(allocator, f.name, {});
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
                    try self.applyLong(allocator, &flags, &bools, &ints, &floats, &seen, name, .{ .value = val }, inherited, diag);
                } else {
                    const name = body;
                    if (std.mem.eql(u8, name, "help")) {
                        try bools.put(allocator, "help", true);
                    } else if (self.findFlag(name, inherited)) |f| {
                        switch (f.kind) {
                            .bool => {
                                try bools.put(allocator, f.name, true);
                                try seen.put(allocator, f.name, {});
                            },
                            .string, .int, .float => {
                                i += 1;
                                if (i >= argv.len) {
                                    if (diag) |d| d.* = .{ .arg = f.name };
                                    return Error.MissingValue;
                                }
                                try self.applyLong(allocator, &flags, &bools, &ints, &floats, &seen, name, .{ .value = argv[i] }, inherited, diag);
                            },
                        }
                    } else {
                        if (diag) |d| d.* = .{ .arg = name };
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
                } else if (self.findShort(short, inherited)) |f| {
                    switch (f.kind) {
                        .bool => {
                            try bools.put(allocator, f.name, true);
                            try seen.put(allocator, f.name, {});
                        },
                        .string, .int, .float => {
                            i += 1;
                            if (i >= argv.len) {
                                if (diag) |d| d.* = .{ .arg = f.name };
                                return Error.MissingValue;
                            }
                            const name = f.name;
                            try self.applyLong(allocator, &flags, &bools, &ints, &floats, &seen, name, .{ .value = argv[i] }, inherited, diag);
                        },
                    }
                } else {
                    if (diag) |d| d.* = .{ .arg = arg };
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
                            .ints = ints,
                            .floats = floats,
                            .seen = seen,
                            .userdata = userdata,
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
                            .ints = ints,
                            .floats = floats,
                            .seen = seen,
                            .userdata = userdata,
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
                .ints = ints,
                .floats = floats,
                .seen = seen,
                .userdata = userdata,
            },
        };
    }

    const LongVal = union(enum) { none, value: []const u8 };

    fn applyLong(
        self: *const Command,
        allocator: std.mem.Allocator,
        flags: *std.StringHashMapUnmanaged([]const u8),
        bools: *std.StringHashMapUnmanaged(bool),
        ints: *std.StringHashMapUnmanaged(i64),
        floats: *std.StringHashMapUnmanaged(f64),
        seen: *std.StringHashMapUnmanaged(void),
        name: []const u8,
        val: LongVal,
        inherited: []const Flag,
        diag: ?*Diag,
    ) anyerror!void {
        if (std.mem.eql(u8, name, "help")) {
            try bools.put(allocator, "help", true);
            return;
        }
        const f = self.findFlag(name, inherited) orelse {
            if (diag) |d| d.* = .{ .arg = name };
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
                        if (diag) |d| d.* = .{ .arg = f.name };
                        return Error.MissingValue;
                    },
                };
                try flags.put(allocator, f.name, v);
            },
            .int => {
                const v = switch (val) {
                    .value => |x| x,
                    .none => {
                        if (diag) |d| d.* = .{ .arg = f.name };
                        return Error.MissingValue;
                    },
                };
                try ints.put(allocator, f.name, std.fmt.parseInt(i64, v, 10) catch {
                    if (diag) |d| d.* = .{ .arg = f.name, .value = v };
                    return Error.InvalidValue;
                });
            },
            .float => {
                const v = switch (val) {
                    .value => |x| x,
                    .none => {
                        if (diag) |d| d.* = .{ .arg = f.name };
                        return Error.MissingValue;
                    },
                };
                try floats.put(allocator, f.name, std.fmt.parseFloat(f64, v) catch {
                    if (diag) |d| d.* = .{ .arg = f.name, .value = v };
                    return Error.InvalidValue;
                });
            },
        }
        try seen.put(allocator, f.name, {});
    }

    pub fn printHelp(self: *const Command) !void {
        if (self.help) |h| return writeAllStdout(h);
        var buf: [8192]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        self.writeHelp(&w) catch return error.WriteFailed;
        return writeAllStdout(w.buffered());
    }

    fn writeAllStdout(bytes: []const u8) !void {
        const fd: i32 = @intCast(std.Io.File.stdout().handle);
        var i: usize = 0;
        while (i < bytes.len) {
            const rc = std.os.linux.write(fd, bytes[i..].ptr, bytes.len - i);
            const n: isize = @bitCast(rc);
            if (n <= 0) return error.WriteFailed;
            i += @intCast(n);
        }
    }

    pub fn writeHelp(self: *const Command, w: anytype) !void {
        if (self.help) |h| {
            try w.writeAll(h);
            return;
        }
        if (self.about.len > 0) try w.print("{s}\n\n", .{self.about});
        try w.print("Usage:\n  {s}", .{self.name});
        if (self.flags.len > 0) try w.print(" [flags]", .{});
        if (self.commands.len > 0) try w.print(" [command]", .{});
        try w.print("\n", .{});
        if (self.commands.len > 0) {
            try w.print("\nCommands:\n", .{});
            for (self.commands) |c| try w.print("  {s:<16} {s}\n", .{ c.name, c.about });
        }
        try w.print("\nFlags:\n", .{});
        for (self.flags) |f| {
            if (f.short) |s| {
                try w.print("  -{c}, --{s:<16} {s}\n", .{ s, f.name, f.about });
            } else {
                try w.print("      --{s:<16} {s}\n", .{ f.name, f.about });
            }
        }
        try w.print("  -h, --help{s:17} Show help\n", .{""});
    }

    fn findFlag(self: *const Command, name: []const u8, inherited: []const Flag) ?Flag {
        for (self.flags) |f| if (std.mem.eql(u8, f.name, name)) return f;
        for (inherited) |f| if (std.mem.eql(u8, f.name, name)) return f;
        return null;
    }

    fn findShort(self: *const Command, short: u8, inherited: []const Flag) ?Flag {
        for (self.flags) |f| if (f.short) |s| {
            if (s == short) return f;
        };
        for (inherited) |f| if (f.short) |s| {
            if (s == short) return f;
        };
        return null;
    }

    fn findCommand(self: *const Command, name: []const u8) ?*const Command {
        for (self.commands) |c| if (std.mem.eql(u8, c.name, name)) return c;
        return null;
    }
};

fn putDefault(
    allocator: std.mem.Allocator,
    flags: *std.StringHashMapUnmanaged([]const u8),
    bools: *std.StringHashMapUnmanaged(bool),
    ints: *std.StringHashMapUnmanaged(i64),
    floats: *std.StringHashMapUnmanaged(f64),
    f: Flag,
) !void {
    switch (f.kind) {
        .bool => try bools.put(allocator, f.name, false),
        .string => if (f.default_value) |dv| try flags.put(allocator, f.name, dv),
        .int => if (f.default_value) |dv| try ints.put(allocator, f.name, std.fmt.parseInt(i64, dv, 10) catch return Error.InvalidValue),
        .float => if (f.default_value) |dv| try floats.put(allocator, f.name, std.fmt.parseFloat(f64, dv) catch return Error.InvalidValue),
    }
}

fn checkRequired(local: []const Flag, inherited: []const Flag, seen: *const std.StringHashMapUnmanaged(void), diag: ?*Diag) Error!void {
    for (local) |f| if (f.required and !seen.contains(f.name)) {
        if (diag) |d| d.* = .{ .arg = f.name };
        return Error.MissingRequiredFlag;
    };
    for (inherited) |f| if (f.required and !seen.contains(f.name)) {
        if (diag) |d| d.* = .{ .arg = f.name };
        return Error.MissingRequiredFlag;
    };
}

fn collectPersistent(allocator: std.mem.Allocator, local: []const Flag, inherited: []const Flag) ![]const Flag {
    var n: usize = 0;
    for (local) |f| {
        if (f.persistent) n += 1;
    }
    n += inherited.len;
    if (n == 0) return &.{};
    const out = try allocator.alloc(Flag, n);
    var i: usize = 0;
    for (local) |f| {
        if (f.persistent) {
            out[i] = f;
            i += 1;
        }
    }
    for (inherited) |f| {
        out[i] = f;
        i += 1;
    }
    return out;
}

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
            fn run(ctx: *Context) !u8 {
                try std.testing.expectEqualStrings("world", ctx.flag("name").?);
                try std.testing.expect(ctx.flagBool("loud"));
                try std.testing.expectEqual(@as(usize, 1), ctx.positionals.len);
                try std.testing.expectEqualStrings("extra", ctx.positionals[0]);
                return 0;
            }
        }.run,
    };
    _ = try cmd.execute(alloc, &.{ "--name", "world", "-l", "extra" });
}

test "subcommand dispatch" {
    const alloc = std.testing.allocator;
    const sub = Command{
        .name = "hello",
        .about = "Say hello",
        .run = struct {
            fn run(ctx: *Context) !u8 {
                try std.testing.expectEqualStrings("zig", ctx.flag("who").?);
                return 0;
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
    _ = try root.execute(alloc, &.{ "hello", "--who", "zig" });
}

test "unknown flag errors" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "x" };
    try std.testing.expectError(Error.UnknownFlag, cmd.execute(alloc, &.{"--nope"}));
}

test "persistent flag inherited by subcommand" {
    const alloc = std.testing.allocator;
    const sub = Command{
        .name = "child",
        .run = struct {
            fn run(ctx: *Context) !u8 {
                try std.testing.expect(ctx.flagBool("verbose"));
                try std.testing.expectEqualStrings("json", ctx.flag("format").?);
                return 0;
            }
        }.run,
    };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .flags = &.{
            .{ .name = "verbose", .short = 'v', .kind = .bool, .persistent = true },
            .{ .name = "format", .kind = .string, .default_value = "text", .persistent = true },
        },
    };
    _ = try root.execute(alloc, &.{ "child", "--verbose", "--format", "json" });
}

test "persistent flag accepted before subcommand" {
    const alloc = std.testing.allocator;
    const sub = Command{
        .name = "child",
        .run = struct {
            fn run(ctx: *Context) !u8 {
                try std.testing.expect(ctx.flagBool("verbose"));
                return 0;
            }
        }.run,
    };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .flags = &.{
            .{ .name = "verbose", .kind = .bool, .persistent = true },
        },
    };
    _ = try root.execute(alloc, &.{ "--verbose", "child" });
}

test "non-persistent root flag not inherited" {
    const alloc = std.testing.allocator;
    const sub = Command{ .name = "child" };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .flags = &.{
            .{ .name = "local", .kind = .bool, .persistent = false },
        },
    };
    try std.testing.expectError(Error.UnknownFlag, root.execute(alloc, &.{ "child", "--local" }));
}

test "int and float flags" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "serve",
        .flags = &.{
            .{ .name = "port", .short = 'p', .kind = .int, .default_value = "8080" },
            .{ .name = "ratio", .kind = .float, .default_value = "0.5" },
        },
        .run = struct {
            fn run(ctx: *Context) !u8 {
                try std.testing.expectEqual(@as(i64, 3000), ctx.flagInt("port").?);
                try std.testing.expectEqual(@as(f64, 1.25), ctx.flagFloat("ratio").?);
                return 0;
            }
        }.run,
    };
    _ = try cmd.execute(alloc, &.{ "-p", "3000", "--ratio=1.25" });
}

test "invalid int flag errors" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "x",
        .flags = &.{.{ .name = "n", .kind = .int }},
    };
    try std.testing.expectError(Error.InvalidValue, cmd.execute(alloc, &.{ "--n", "nope" }));
}

test "required flag missing errors" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "greet",
        .flags = &.{.{ .name = "name", .kind = .string, .required = true }},
        .run = struct {
            fn run(_: *Context) !u8 {
                return 0;
            }
        }.run,
    };
    try std.testing.expectError(Error.MissingRequiredFlag, cmd.execute(alloc, &.{}));
}

test "required flag provided ok" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "greet",
        .flags = &.{.{ .name = "name", .kind = .string, .required = true }},
        .run = struct {
            fn run(ctx: *Context) !u8 {
                try std.testing.expectEqualStrings("zig", ctx.flag("name").?);
                return 0;
            }
        }.run,
    };
    _ = try cmd.execute(alloc, &.{ "--name", "zig" });
}

test "unknown subcommand errors even when run exists" {
    const alloc = std.testing.allocator;
    const sub = Command{ .name = "known" };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .run = struct {
            fn run(_: *Context) !u8 {
                return 0;
            }
        }.run,
    };
    try std.testing.expectError(Error.UnknownCommand, root.execute(alloc, &.{"bogus"}));
}

test "executeWith passes userdata" {
    const alloc = std.testing.allocator;
    var code: u8 = 0;
    const cmd = Command{
        .name = "app",
        .run = struct {
            fn run(ctx: *Context) !u8 {
                const p: *u8 = @ptrCast(@alignCast(ctx.userdata.?));
                p.* = 42;
                return 0;
            }
        }.run,
    };
    _ = try cmd.executeWith(alloc, &.{}, @ptrCast(&code));
    try std.testing.expectEqual(@as(u8, 42), code);
}

test "run returns exit code" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "app", .run = struct {
        fn run(_: *Context) !u8 {
            return 7;
        }
    }.run };
    const code = try cmd.execute(alloc, &.{});
    try std.testing.expectEqual(@as(u8, 7), code);
}

test "diag reports unknown flag" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "x" };
    var d: Diag = .{};
    try std.testing.expectError(Error.UnknownFlag, cmd.executeOpts(alloc, &.{"--nope"}, .{ .diag = &d }));
    try std.testing.expectEqualStrings("nope", d.arg);
}

test "diag reports missing value" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "x", .flags = &.{.{ .name = "dir", .short = 'd', .kind = .string }} };
    var d: Diag = .{};
    try std.testing.expectError(Error.MissingValue, cmd.executeOpts(alloc, &.{"-d"}, .{ .diag = &d }));
    try std.testing.expectEqualStrings("dir", d.arg);
}

test "diag reports invalid int value" {
    const alloc = std.testing.allocator;
    const cmd = Command{ .name = "x", .flags = &.{.{ .name = "n", .kind = .int }} };
    var d: Diag = .{};
    try std.testing.expectError(Error.InvalidValue, cmd.executeOpts(alloc, &.{ "--n", "nope" }, .{ .diag = &d }));
    try std.testing.expectEqualStrings("n", d.arg);
    try std.testing.expectEqualStrings("nope", d.value);
}

test "diag reports missing required flag" {
    const alloc = std.testing.allocator;
    const cmd = Command{
        .name = "greet",
        .flags = &.{.{ .name = "name", .kind = .string, .required = true }},
        .run = struct {
            fn run(_: *Context) !u8 {
                return 0;
            }
        }.run,
    };
    var d: Diag = .{};
    try std.testing.expectError(Error.MissingRequiredFlag, cmd.executeOpts(alloc, &.{}, .{ .diag = &d }));
    try std.testing.expectEqualStrings("name", d.arg);
}

test "diag reports unknown subcommand name" {
    const alloc = std.testing.allocator;
    const sub = Command{ .name = "known" };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .run = struct {
            fn run(_: *Context) !u8 {
                return 0;
            }
        }.run,
    };
    var d: Diag = .{};
    try std.testing.expectError(Error.UnknownCommand, root.executeOpts(alloc, &.{"bogus"}, .{ .diag = &d }));
    try std.testing.expectEqualStrings("bogus", d.arg);
}

test "on_unknown_command hook overrides default" {
    const alloc = std.testing.allocator;
    const sub = Command{ .name = "known" };
    const root = Command{
        .name = "app",
        .commands = &.{&sub},
        .on_unknown_command = struct {
            fn hook(_: *const Command, name: []const u8) !u8 {
                return if (std.mem.eql(u8, name, "bogus")) 99 else 1;
            }
        }.hook,
    };
    const code = try root.execute(alloc, &.{"bogus"});
    try std.testing.expectEqual(@as(u8, 99), code);
}

test "custom help text" {
    const cmd = Command{ .name = "app", .help = "my custom usage\n" };
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try cmd.writeHelp(&w);
    try std.testing.expectEqualStrings("my custom usage\n", w.buffered());
}

test "writeHelp default format" {
    const cmd = Command{ .name = "app", .about = "Hi", .flags = &.{.{ .name = "name", .short = 'n', .kind = .string, .about = "Name" }} };
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try cmd.writeHelp(&w);
    const out = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, out, "Hi") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "--name") != null);
}
