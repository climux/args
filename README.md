# args

Small Zig library for CLI argument parsing, inspired by [spf13/cobra](https://github.com/spf13/cobra).

## Status

Early/minimal core: command tree, flags, subcommand dispatch, and `-h/--help`.

## Requirements

- Zig `0.16.0`

## Usage

Add the module and import it as `args`.

```zig
const std = @import("std");
const args = @import("args");

fn run(ctx: *args.Context) !u8 {
    const name = ctx.flag("name") orelse "world";
    std.debug.print("hello {s}\n", .{name});
    return 0;
}

const hello = args.Command{
    .name = "hello",
    .about = "Say hello",
    .flags = &.{
        .{ .name = "name", .short = 'n', .kind = .string, .default_value = "world", .about = "Name to greet" },
    },
    .run = run,
};

pub const root = args.Command{
    .name = "app",
    .about = "Example app",
    .commands = &.{&hello},
};
```

Call it with args after the program name:

```zig
const code = try root.execute(allocator, argv); // argv: []const []const u8
```

## API (current)

- `Command`: `name`, `about`, `run`, `commands`, `flags`, `help`, `on_unknown_command`
  - `run: ?*const fn (*Context) anyerror!u8` returns an exit code.
  - `help: ?[]const u8` prints verbatim when set (overrides default format).
  - `on_unknown_command: ?*const fn (*const Command, []const u8) anyerror!u8` handles unknown subcommand on a command group (default: print help + return `error.UnknownCommand`).
- `Flag`: `name`, `short`, `about`, `kind` (`.bool` / `.string` / `.int` / `.float`), `default_value`, `persistent`, `required`
- `Context`: `flag(name)`, `flagBool(name)`, `flagInt(name)`, `flagFloat(name)`, `positionals`, `userdata`
- `Command.execute(allocator, argv)` / `executeWith(allocator, argv, userdata)` / `executeOpts(allocator, argv, opts)` parse args and dispatch subcommands; return `!u8` (`0` on help/handled).
- `RunOptions`: `userdata: ?*anyopaque`, `diag: ?*Diag`
- `Diag`: `arg`, `value` (set on parse/dispatch errors to identify the offending flag/arg/value/subcommand).
- `Command.writeHelp(writer)` writes help to any writer; `printHelp()` prints to stdout.

## Notes

- Flags marked `persistent: true` are accepted by the declaring command and its subcommands (before or after the subcommand name).
- `required: true` makes a flag mandatory (missing -> `error.MissingRequiredFlag`).
- A command with subcommands treats an unknown first positional as `UnknownCommand` (unless `on_unknown_command` is set); the name is reported in `Diag.arg`.
- Parse errors set `Diag.arg` (and `Diag.value` for invalid numeric values) when a `diag` is provided.
- Not yet: completions, man pages, positional validation, and richer flag types (lists, enums, duration, etc.).
