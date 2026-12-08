const std = @import("std");
const disassembler = @import("disassembler");
const rom = @import("rom");

const Options = struct {
    input: ?[]const u8 = null,
    output: ?[]const u8 = null,
    labels: bool = true,
    label_style: disassembler.LabelStyle = .semantic,
};

pub fn main(args: std.process.Init) !u8 {
    var opts = Options{};

    var it = try args.minimal.args.iterateAllocator(
        args.arena.allocator(),
    );

    _ = it.next();

    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            printUsage();

            return 0;
        } else if (std.mem.eql(u8, arg, "-l") or std.mem.eql(u8, arg, "--labels")) {
            opts.labels = true;
        } else if (std.mem.eql(u8, arg, "-L") or std.mem.eql(u8, arg, "--no-labels")) {
            opts.labels = false;
        } else if (std.mem.eql(u8, arg, "-s") or
            std.mem.eql(u8, arg, "--semantic-labels") or
            std.mem.eql(u8, arg, "--heuristic-labels"))
        {
            opts.label_style = .semantic;
        } else if (std.mem.eql(u8, arg, "-p") or
            std.mem.eql(u8, arg, "--positional-labels"))
        {
            opts.label_style = .positional;
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            opts.output = it.next() orelse {
                std.debug.print("error: missing argument for {s}\n", .{arg});

                return 1;
            };
        } else if (std.mem.startsWith(u8, arg, "-o") and arg.len > 2) {
            opts.output = arg[2..];
        } else if (std.mem.startsWith(u8, arg, "--output=")) {
            opts.output = arg["--output=".len..];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            std.debug.print("error: unknown option '{s}'\n", .{arg});

            return 1;
        } else if (opts.input != null) {
            std.debug.print("error: multiple input files\n", .{});

            return 1;
        } else {
            opts.input = arg;
        }
    }

    const input_path = opts.input orelse {
        std.debug.print("error: no input file\n\n", .{});
        printUsage();

        return 1;
    };

    const alloc = args.arena.allocator();
    const io = args.io;

    // One extra byte lets us distinguish an exact 384-byte image from a
    // longer file. 4b's loader requires exactly 384 bytes, so 4d does too.
    const src = std.Io.Dir.cwd().readFileAlloc(
        io,
        input_path,
        alloc,
        .limited(rom.IMAGE_BYTES + 1),
    ) catch |e| {
        if (e == error.StreamTooLong) {
            std.debug.print("error: {s}: expected {d} bytes, got more\n", .{
                input_path,
                rom.IMAGE_BYTES,
            });
        } else {
            std.debug.print("error: cannot read '{s}': {s}\n", .{
                input_path,
                @errorName(e),
            });
        }

        return 1;
    };

    if (src.len != rom.IMAGE_BYTES) {
        std.debug.print("error: {s}: expected {d} bytes, got {d}\n", .{
            input_path,
            rom.IMAGE_BYTES,
            src.len,
        });

        return 1;
    }

    var image: rom.Image = undefined;

    @memcpy(&image, src);

    const text = disassembler.disassemble(alloc, &image, .{
        .labels = opts.labels,
        .label_style = opts.label_style,
    }) catch {
        std.debug.print("error: out of memory\n", .{});

        return 1;
    };

    if (opts.output) |output_path| {
        writeOutput(io, output_path, text) catch |e| {
            std.debug.print("error: cannot write '{s}': {s}\n", .{
                output_path,
                @errorName(e),
            });

            return 1;
        };
    } else {
        const output_path = defaultOutput(alloc, input_path) catch {
            std.debug.print("error: out of memory\n", .{});

            return 1;
        };

        const wrote_file = writeIfAbsent(
            io,
            std.Io.Dir.cwd(),
            output_path,
            text,
        ) catch |e| {
            std.debug.print("error: cannot write '{s}': {s}\n", .{
                output_path,
                @errorName(e),
            });

            return 1;
        };

        if (!wrote_file) {
            writeOutput(io, "-", text) catch |e| {
                std.debug.print("error: cannot write assembly to stdout: {s}\n", .{
                    @errorName(e),
                });

                return 1;
            };
        }
    }

    return 0;
}

/// Write `data` only when `path` does not exist yet. The exclusive create is
/// atomic, so a file appearing between a separate existence check and the
/// write cannot be clobbered. Returns false when the path already existed.
fn writeIfAbsent(
    io: std.Io,
    dir: std.Io.Dir,
    path: []const u8,
    data: []const u8,
) !bool {
    var file = dir.createFile(io, path, .{ .exclusive = true }) catch |e| switch (e) {
        error.PathAlreadyExists => return false,
        else => return e,
    };

    defer file.close(io);

    try file.writeStreamingAll(io, data);

    return true;
}

fn writeOutput(io: std.Io, path: []const u8, data: []const u8) !void {
    if (std.mem.eql(u8, path, "-")) {
        try std.Io.File.stdout().writeStreamingAll(io, data);

        return;
    }

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = data,
    });
}

fn defaultOutput(alloc: std.mem.Allocator, input_path: []const u8) ![]const u8 {
    // Only treat a '.' after the last '/' as an extension separator.
    const base = if (std.mem.lastIndexOfScalar(u8, input_path, '/')) |s| s + 1 else 0;

    const stem_len = if (std.mem.lastIndexOfScalar(u8, input_path[base..], '.')) |dot|
        base + dot
    else
        input_path.len;

    return try std.fmt.allocPrint(alloc, "{s}.4a", .{
        input_path[0..stem_len],
    });
}

test "writeIfAbsent creates a missing file and preserves an existing one" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{
        .sub_path = "prog.4a",
        .data = "original\n",
    });

    const wrote_existing = try writeIfAbsent(io, tmp.dir, "prog.4a", "new\n");

    try std.testing.expect(!wrote_existing);

    const preserved = try tmp.dir.readFileAlloc(io, "prog.4a", alloc, .limited(64));
    defer alloc.free(preserved);

    try std.testing.expectEqualStrings("original\n", preserved);

    const wrote_new = try writeIfAbsent(io, tmp.dir, "other.4a", "new\n");

    try std.testing.expect(wrote_new);

    const created = try tmp.dir.readFileAlloc(io, "other.4a", alloc, .limited(64));
    defer alloc.free(created);

    try std.testing.expectEqualStrings("new\n", created);
}

test "defaultOutput keeps directories with dots" {
    const alloc = std.testing.allocator;

    const out = try defaultOutput(alloc, "my.dir/prog");
    defer alloc.free(out);

    try std.testing.expectEqualStrings("my.dir/prog.4a", out);

    const out2 = try defaultOutput(alloc, "prog.4b");
    defer alloc.free(out2);

    try std.testing.expectEqualStrings("prog.4a", out2);

    const out3 = try defaultOutput(alloc, "prog");
    defer alloc.free(out3);

    try std.testing.expectEqualStrings("prog.4a", out3);
}

fn printUsage() void {
    std.debug.print(
        \\Usage: 4d [options] <input.4b>
        \\
        \\Options:
        \\  -o, --output <file>   output assembly path (default: <input stem>.4a, or stdout if it exists)
        \\                        use '-' to write to stdout explicitly
        \\  -l, --labels          emit labels for branch targets (default: on)
        \\  -L, --no-labels       emit raw flag slots instead of labels
        \\  -s, --semantic-labels infer semantic names (default; alias: --heuristic-labels)
        \\  -p, --positional-labels emit @Lxx names instead of inferred names
        \\  -h, --help            print usage and exit
        \\
    , .{});
}
