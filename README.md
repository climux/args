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

fn run(ctx: *args.Context) !void {
    const name = ctx.flag("name") orelse "world";
    std.debug.print("hello {s}\n", .{name});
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
try root.execute(allocator, argv); // argv: []const []const u8
```

## API (current)

- `Command`: `name`, `about`, `run`, `commands`, `flags`
- `Flag`: `name`, `short`, `about`, `kind` (`.bool` / `.string` / `.int` / `.float`), `default_value`, `persistent`, `required`
- `Context`: `flag(name)`, `flagBool(name)`, `flagInt(name)`, `flagFloat(name)`, `positionals`
- `Command.execute(allocator, argv)` parses args, dispatches subcommands, prints help on `help`/`-h`/`--help`

## Notes

- Flags marked `persistent: true` are accepted by the declaring command and its subcommands (before or after the subcommand name).
- `required: true` makes a flag mandatory (missing -> `error.MissingRequiredFlag`).
- Not yet: completions, man pages, positional validation, and richer flag types (lists, enums, duration, etc.).
